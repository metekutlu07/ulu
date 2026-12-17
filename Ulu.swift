import SwiftUI
import AppKit
import AVFoundation
import AVKit
import Combine
import QuartzCore

struct Message: Codable, Identifiable {
    var id = UUID(); var role: String; var content: String
    init(role: String, content: String) { self.role = role; self.content = content }
}

// One persistent local Python process, accessed serially from a background queue.
final class VoiceWorker {
    private let queue = DispatchQueue(label: "net.thinkingrocks.ulu.voice")
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private func failure(_ message: String) -> NSError { NSError(domain: "Kokoro", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    private func start() throws {
        if process?.isRunning == true { return }
        let python = home.appendingPathComponent("ulu-voice/.venv/bin/python")
        guard FileManager.default.isExecutableFile(atPath: python.path), let script = Bundle.main.url(forResource: "voice_worker", withExtension: "py") else { throw failure("Kokoro installation missing") }
        let proc = Process(); let stdin = Pipe(); let stdout = Pipe()
        proc.executableURL = python; proc.arguments = ["-u", script.path]; proc.standardInput = stdin; proc.standardOutput = stdout; proc.standardError = FileHandle.nullDevice
        try proc.run(); process = proc; input = stdin.fileHandleForWriting; output = stdout.fileHandleForReading
    }
    private func request(_ fields: [String: String]) throws -> Bool {
        try start()
        guard let input = input, let output = output else { throw failure("Kokoro process unavailable") }
        var payload = try JSONSerialization.data(withJSONObject: fields); payload.append(10)
        try input.write(contentsOf: payload)
        var line = Data()
        while true {
            let byte = output.readData(ofLength: 1)
            if byte.isEmpty { throw failure("Kokoro process stopped") }
            if byte.first == 10 { break }; line.append(byte)
        }
        guard let result = try JSONSerialization.jsonObject(with: line) as? [String: Any] else { throw failure("Unexpected Kokoro response") }
        if let message = result["error"] as? String { throw failure(message) }
        guard result["ok"] as? Bool == true else { throw failure("Kokoro failed") }
        return result["cache_hit"] as? Bool ?? false
    }
    func warm(voice: String) { queue.async { _ = try? self.request(["warm": "1", "voice": voice]) } }
    func synthesize(_ text: String, voice: String, to url: URL) async throws -> Bool {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
            queue.async {
                do {
                    let hit = try self.request(["text": text, "path": url.path, "voice": voice])
                    continuation.resume(returning: hit)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}

struct TurnTimings {
    var transcription: Double?
    var modelFirstToken: Double?
    var firstText: Double?
    var textComplete: Double?
    var firstSpeech: Double?
    var speechComplete: Double?
    var firstChunkQueued: Double?
    var firstWavReady: Double?
    var longestAudioGap: Double?
    var firstChunkWords: Int?
    var audioChunks: Int?
    var words: Int?
    var contextLabel: String?
    var promptCharacters: Int?
    var firstVoiceCacheHit: Bool?
    var openingAudioDuration: Double?
    var startupBuffer: Double? {
        guard let ready = firstWavReady, let speech = firstSpeech else { return nil }
        return max(0, speech - ready)
    }
    var stopped = false

    var firstChunkDelay: Double? {
        guard let text = firstText, let chunk = firstChunkQueued else { return nil }
        return max(0, chunk - text)
    }

    var firstSynthesis: Double? {
        guard let queued = firstChunkQueued, let ready = firstWavReady else { return nil }
        return max(0, ready - queued)
    }
}

@MainActor final class Ulu: NSObject, ObservableObject {
    @Published var messages: [Message] = []
    @Published var draft = ""
    @Published var phase = "idle" {
        didSet {
            if oldValue != phase { idleVariation = nil; nextVariationAt = Date().addingTimeInterval(12) }
        }
    }
    @Published private var idleVariation: URL?
    @Published private var idleVariationID = UUID()
    private var nextVariationAt = Date().addingTimeInterval(12)
    private var variationIndex = 0
    private var cachedVideos: [URL] = []
    @Published var status = "Ready"
    // Restore saved animation preference; switch video off for isolated benchmarks.
    @Published var animationEnabled = false
    @Published var singleTurn = true
    @Published var concise = true
    @Published var fastVoiceStart = false
    @Published var voice = true {
        didSet { if voice && !oldValue { voiceWorker.warm(voice: voiceID) } }
    }
    @Published var timings = TurnTimings()
    private var turnStarted = ProcessInfo.processInfo.systemUptime
    private var modelStarted = ProcessInfo.processInfo.systemUptime
    private var lastAudioFinishedAt: Double?
    private var elapsed: Double { ProcessInfo.processInfo.systemUptime - turnStarted }
    // Voice selection is temporarily hidden. Keep the existing voice worker support.
    let voiceName = "Bella"
    private var voiceID: String { voiceName == "Bella" ? "af_bella" : "am_michael" }
    // Parse the small, editable research file into topic sections once per launch.
    private lazy var projectKnowledge: [String: String] = {
        guard let url = Bundle.main.url(forResource: "UluKnowledge", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var sections: [String: String] = [:]
        var key: String?
        for line in text.components(separatedBy: .newlines) {
            if line.hasPrefix("# ") {
                key = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            } else if let key = key, !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sections[key, default: ""] += line + "\n"
            }
        }
        return sections
    }()
    private func relevantResearch(to question: String, recent: [[String: String]]) -> (text: String, label: String) {
        let q = question.lowercased()
        let currentWords = Set(q.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        // In multi-turn mode, recover the topic for genuine short follow-ups.
        // Never inject unrelated conversation history into single-turn benchmarks.
        let followUp = currentWords.count <= 9 && ["it", "that", "this", "they", "them", "more", "why", "how", "there", "those"].contains(where: { currentWords.contains($0) })
        let prior = (!singleTurn && followUp) ? (recent.dropLast().last(where: { $0["role"] == "user" })?["content"] ?? "") : ""
        let source = q + " " + prior.lowercased()
        let words = Set(source.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let topics: [(String, [String], [String])] = [
            ("Materials", ["quartz", "silicon", "silica", "semiconductor", "semiconductors", "microchip", "microchips", "chip", "chips", "crucible", "crucibles", "minerals", "mineral", "geology", "geological", "mineralogy", "amethyst", "copper", "hardware", "photolithography", "wafer", "wafers", "transistor", "transistors"], ["spruce pine", "data center", "data centre", "mineral body"]),
            ("Cosmology", ["cosmology", "cosmological", "astronomy", "astronomical", "astrolabe", "astrolabes", "heavens", "calendar", "calendars"], ["celestial patterns", "history of computation", "origin of computation", "origins of computation", "computation begin", "computation began", "origins of computing", "ancient computation"]),
            ("Cherokee", ["cherokee", "ulunsuti", "appalachian", "appalachia", "indigenous"], ["native american", "crystal myth"]),
            ("Project", ["albertine", "residency", "atlanta", "asheville", "mete", "kutlu"], ["thinking rocks", "research project", "north carolina", "project about"]),
            ("Jade Atlas", ["hongshan", "jade", "dalian", "nephrite", "niuheliang"], ["jade atlas"])
        ]
        let selected = topics.compactMap { topic -> (String, String)? in
            guard topic.1.contains(where: { words.contains($0) }) || topic.2.contains(where: { source.contains($0) }),
                  let body = projectKnowledge[topic.0] else { return nil }
            return (topic.0, body.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (selected.map { $0.1 }.joined(separator: "\n"), selected.isEmpty ? "Core" : selected.map { $0.0 }.joined(separator: " + "))
    }
    @Published var folder: URL?
    @Published var active = false
    @Published var recording = false
    private var recorder: AVAudioRecorder?
    private var whisperModelPrefetchStarted = false
    private var prefetchTask: Task<Void, Never>?
    private var wav: URL?
    private var task: Task<Void, Never>?
    private let voiceWorker = VoiceWorker()
    private var speechTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?
    private var readyAudio: [(file: URL, player: AVAudioPlayer)] = []
    private var playbackGateTask: Task<Void, Never>?
    private var bufferingStartedAt: Double?
    private var renderStartedAt: Double?
    private var renderWordCount = 0
    private var generatedWords = 0
    private var queuedSentences = 0
    private var queuedSentenceWords = 0
    // Conservative initial estimate, refined from uncached synthesis measurements.
    private var synthesisSecondsPerWord = 0.23
    private var speechGapTask: Task<Void, Never>?
    private var speechBusy: Bool { speechTask != nil || renderTask != nil || !readyAudio.isEmpty || !pendingSpeech.isEmpty }
    private var audioPlayer: AVAudioPlayer?
    private var pendingSpeech: [String] = []
    private var voiceError: String?
    private var voiceSession = UUID()
    private var generationDone = true
    private var spokenBuffer = ""
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var dataDir: URL { home.appendingPathComponent("Library/Application Support/Ulu", isDirectory: true) }
    private var history: URL { dataDir.appendingPathComponent("benchmark-history.json") }
    override init() {
        super.init()
        voiceWorker.warm(voice: voiceID)
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: history), let saved = try? JSONDecoder().decode([Message].self, from: data) { messages = saved }
        if let path = UserDefaults.standard.string(forKey: "animationFolder") {
            folder = URL(fileURLWithPath: path)
            refreshVideos()
            animationEnabled = !cachedVideos.isEmpty && (UserDefaults.standard.object(forKey: "animationEnabled") as? Bool ?? true)
            if animationEnabled { greet() }
        }
    }
    func save() { if let data = try? JSONEncoder().encode(messages) { try? data.write(to: history, options: .atomic) } }
    func clear() { guard !active && !recording else { return }; messages = []; timings = TurnTimings(); save(); status = "New conversation" }
    func toggleAnimation() {
        guard !active && !recording else { return }
        animationEnabled.toggle()
        UserDefaults.standard.set(animationEnabled, forKey: "animationEnabled")
        if animationEnabled { refreshVideos(); greet() }
        else { idleVariation = nil }
    }
    func selectFolder() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false; panel.prompt = "Choose animation folder"
        if panel.runModal() == .OK, let url = panel.url { folder = url; UserDefaults.standard.set(url.path, forKey: "animationFolder"); variationIndex = 0; refreshVideos(); greet() }
    }
    private let animationAliases: [String: [String]] = [
        "speaking": ["speaking", "talking", "speak", "speech", "lip-sync", "lip_sync", "lipsync", "talk"],
        "listening": ["listening", "listen"], "thinking": ["thinking", "think"], "idle": ["idle", "resting"],
        "hello": ["hello", "greeting", "greet", "waving", "wave", "hi", "salute"],
        "bored": ["bored", "boredom", "bold", "lying", "laying", "lying-down"]
    ]
    private func refreshVideos() {
        guard let folder = folder else { cachedVideos = []; return }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        cachedVideos = files.filter { ["mp4", "mov", "m4v"].contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    private func videoFiles() -> [URL] { cachedVideos }
    private func matches(_ url: URL, state: String) -> Bool {
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        let aliases = animationAliases[state] ?? [state]
        return aliases.contains { alias in alias.count <= 2 ? name == alias : name.contains(alias) }
    }
    private func animation(for state: String) -> URL? {
        let videos = videoFiles()
        for name in animationAliases[state] ?? [state] {
            if let exact = videos.first(where: { $0.deletingPathExtension().lastPathComponent.lowercased() == name }) { return exact }
        }
        return videos.first { matches($0, state: state) }
    }
    private func greet() {
        guard phase == "idle" else { return }
        idleVariation = animation(for: "hello") ?? animation(for: "emergence")
        idleVariationID = UUID(); nextVariationAt = Date().addingTimeInterval(15)
    }
    func idleTick() {
        guard animationEnabled, phase == "idle", !active, !recording, Date() >= nextVariationAt else { return }
        let reserved = ["idle", "speaking", "listening", "thinking", "hello", "emergence"]
        let extras = videoFiles().filter { url in !reserved.contains { matches(url, state: $0) } }
        // Bored first, then rotate through every remaining expressive clip.
        let bored = animation(for: "bored")
        let choices = (bored.map { [$0] } ?? []) + extras.filter { $0 != bored }
        guard !choices.isEmpty else { nextVariationAt = Date().addingTimeInterval(25); return }
        idleVariation = choices[variationIndex % choices.count]; variationIndex += 1
        idleVariationID = UUID(); nextVariationAt = Date().addingTimeInterval(22)
    }
    func animationPlan() -> AnimationPlan? {
        guard animationEnabled else { return nil }
        let idle = animation(for: "idle") ?? videoFiles().first
        if phase == "idle", let variation = idleVariation, variation != idle {
            return AnimationPlan(url: variation, fallback: idle, oneShot: idleVariationID, phase: phase)
        }
        guard let url = animation(for: phase) ?? idle else { return nil }
        return AnimationPlan(url: url, fallback: idle, oneShot: nil, phase: phase)
    }
    var animationNotice: String? {
        if animationEnabled, phase == "speaking", folder != nil, animation(for: "speaking") == nil { return "Speaking animation not found. Use speaking.mp4 or talking.mp4." }
        return nil
    }
    func startRecording() {
        guard !active && !recording else { return }
        Task {
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard granted else { status = "Allow microphone access in System Settings."; return }
            do {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("ulu-\(UUID().uuidString).wav")
                let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
                let rec = try AVAudioRecorder(url: file, settings: settings)
                guard rec.record() else { status = "Could not start recording."; return }
                wav = file; recorder = rec; recording = true; phase = "listening"; status = "Listening…"
                prefetchWhisperModel()
            } catch { status = error.localizedDescription }
        }
    }
    // Warm the model's filesystem cache during the first recording, without
    // opening a network listener or retaining a second in-memory model.
    private func prefetchWhisperModel() {
        guard !whisperModelPrefetchStarted else { return }
        whisperModelPrefetchStarted = true
        let modelURL = home.appendingPathComponent("ulu-whisper/models/ggml-base.en.bin")
        prefetchTask = Task.detached(priority: .utility) {
            guard let stream = try? FileHandle(forReadingFrom: modelURL) else { return }
            defer { try? stream.close() }
            do {
                while !Task.isCancelled, let data = try stream.read(upToCount: 1024 * 1024), !data.isEmpty {}
            } catch {}
        }
    }
    func stopRecording() {
        guard recording, let file = wav else { return }
        prefetchTask?.cancel(); prefetchTask = nil
        let transcriptionStarted = ProcessInfo.processInfo.systemUptime
        turnStarted = transcriptionStarted
        timings = TurnTimings()
        recorder?.stop(); recorder = nil; recording = false; active = true; phase = "thinking"; status = "Transcribing locally…"
        let whisper = home.appendingPathComponent("ulu-whisper/build/bin/whisper-cli")
        let model = home.appendingPathComponent("ulu-whisper/models/ggml-base.en.bin")
        Task {
            do {
                let text = try await Task.detached(priority: .userInitiated) { () throws -> String in
                    defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: URL(fileURLWithPath: file.path + ".txt")) }
                    guard FileManager.default.isExecutableFile(atPath: whisper.path), FileManager.default.fileExists(atPath: model.path) else { throw NSError(domain: "Ulu", code: 1, userInfo: [NSLocalizedDescriptionKey: "Whisper isn't installed. Run install-whisper.command."]) }
                    let args = ["-m", model.path, "-f", file.path, "-l", "en", "-t", "4", "-otxt", "-of", file.path]
                    func transcribe(_ extra: [String]) throws -> Int32 {
                        let p = Process(); p.executableURL = whisper; p.arguments = args + extra
                        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                        try p.run(); p.waitUntilExit()
                        return p.terminationStatus
                    }
                    // We only need spoken text, not timestamp tokens. Retain the proven CLI
                    // invocation as one fallback if this build rejects the flag.
                    var result = try transcribe(["-nt"])
                    if result != 0 { result = try transcribe([]) }
                    guard result == 0 else { throw NSError(domain: "Ulu", code: 2, userInfo: [NSLocalizedDescriptionKey: "Whisper could not transcribe the recording."]) }
                    return try String(contentsOfFile: file.path + ".txt", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
                }.value
                let transcriptionTime = ProcessInfo.processInfo.systemUptime - transcriptionStarted
                NSLog("Ulu latency: transcription %.2fs", transcriptionTime)
                timings.transcription = transcriptionTime
                active = false; draft = text
                if text.isEmpty { phase = "idle"; status = "No speech detected" }
                else { send(turnStart: transcriptionStarted, transcriptionTime: transcriptionTime) }
            } catch { active = false; phase = "idle"; status = error.localizedDescription }
        }
    }
    func send(turnStart: Double? = nil, transcriptionTime: Double? = nil) {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !active, !recording else { return }
        turnStarted = turnStart ?? ProcessInfo.processInfo.systemUptime
        timings = TurnTimings()
        timings.transcription = transcriptionTime
        lastAudioFinishedAt = nil
        draft = ""; messages.append(Message(role: "user", content: prompt)); save()
        let recent: [[String: String]] = singleTurn ? [["role": "user", "content": prompt]] : Array(messages.suffix(10)).map { ["role": $0.role, "content": String($0.content.prefix(1800))] }
        messages.append(Message(role: "assistant", content: "")); let index = messages.count - 1
        active = true; generationDone = false; spokenBuffer = ""; voiceError = nil; phase = "thinking"; status = "Thinking…"
        bufferingStartedAt = nil; renderStartedAt = nil; renderWordCount = 0
        generatedWords = 0; queuedSentences = 0; queuedSentenceWords = 0
        let basePrompt = """
        You're Ulu, Mete's curious amethyst crystal companion in the Thinking Rocks digital laboratory. Be warm, clear, direct and conversational, not flowery or robotic. Stay in character, but answer honestly about consciousness and physical reality when asked. Answer the actual question; don't introduce yourself repeatedly. For research, distinguish evidence, interpretation and open questions. Explore competing explanations rather than dismissing complex hypotheses. Never invent facts or experiences.
        """
        let concisePrompt = " Usually 12–30 words; allow more for nuanced questions. Simple greetings can be shorter. No filler."
        let naturalSpeechPrompt = " Start with a substantive complete sentence, ideally 6–10 words. Avoid standalone acknowledgments, fragments, and long openings. Then use natural complete sentences."
        let research = relevantResearch(to: prompt, recent: recent)
        let context = research.text.isEmpty ? "" : "\nRelevant research context:\n" + research.text
        let systemText = basePrompt + (concise ? concisePrompt : "") + (voice ? naturalSpeechPrompt : "") + context
        timings.contextLabel = research.label
        timings.promptCharacters = systemText.count
        let system = ["role": "system", "content": systemText]
        let maxTokens = concise ? 100 : 220
        task = Task {
            do {
                var req = URLRequest(url: URL(string: "http://127.0.0.1:8091/v1/chat/completions")!)
                req.httpMethod = "POST"; req.timeoutInterval = 180; req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: ["model": "Qwen3-VL-4B-Instruct", "messages": [system] + recent, "stream": true, "temperature": 0.35, "max_tokens": maxTokens] as [String: Any])
                modelStarted = ProcessInfo.processInfo.systemUptime
                let (bytes, response) = try await URLSession.shared.bytes(for: req)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw NSError(domain: "Ulu", code: 3, userInfo: [NSLocalizedDescriptionKey: "Local model returned an error. Check llama-server."]) }
                var receivedFirstToken = false
                var displayedReply = ""
                var lastUIUpdate = Date.distantPast
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    guard line.hasPrefix("data:") else { continue }
                    let value = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if value == "[DONE]" { break }
                    guard let obj = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any], let choices = obj["choices"] as? [[String: Any]], let delta = choices.first?["delta"] as? [String: Any], let token = delta["content"] as? String else { continue }
                    guard !token.isEmpty else { continue }
                    displayedReply += token
                    if !receivedFirstToken && !displayedReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        receivedFirstToken = true
                        timings.modelFirstToken = ProcessInfo.processInfo.systemUptime - modelStarted
                        NSLog("Ulu latency: first model token %.2fs", timings.modelFirstToken ?? 0)
                    }
                    // Limit SwiftUI layout work without delaying the speech pipeline.
                    if (receivedFirstToken && timings.firstText == nil) || Date().timeIntervalSince(lastUIUpdate) >= 0.04 {
                        messages[index].content = displayedReply; lastUIUpdate = Date()
                        if receivedFirstToken && timings.firstText == nil { timings.firstText = elapsed }
                    }
                    if voice {
                        generatedWords = wordCount(displayedReply)
                        spokenBuffer += token; flushSpeech(final: false)
                        if !readyAudio.isEmpty && speechTask == nil { startPlayback() }
                    }
                    if voiceError == nil && audioPlayer?.isPlaying != true && phase != "speaking" {
                        let nextStatus = playbackGateTask != nil ? "Buffering voice…" : (speechBusy ? "Preparing voice…" : "Responding…")
                        if status != nextStatus { status = nextStatus }
                    }
                }
                messages[index].content = displayedReply
                timings.textComplete = elapsed
                timings.words = displayedReply.split(whereSeparator: { $0.isWhitespace }).count
                if voice { flushSpeech(final: true) }; generationDone = true; save()
                if voice && !readyAudio.isEmpty { startPlayback() }
                if !speechBusy { finish() }
            } catch {
                stopVoice(); generationDone = true; active = false; phase = "idle"
                status = Task.isCancelled ? "Stopped" : "Connection error: start llama-server on port 8091."
                if messages[index].content.isEmpty { messages.remove(at: index) }; save()
            }
        }
    }
    private func wordCount(_ text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }

    // Identify complete spoken sentences, including punctuation before a
    // closing quote. Avoid decimal points, common abbreviations and ellipses.
    private func naturalSentenceEnds(_ text: String, final: Bool) -> [String.Index] {
        let abbreviations: Set<String> = ["mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "etc", "e.g", "i.e", "u.s", "u.k", "fig", "no"]
        return text.indices.compactMap { idx in
            let mark = text[idx]
            guard ".!?".contains(mark) else { return nil }
            var end = text.index(after: idx)
            if mark == "." {
                if idx != text.startIndex, text[text.index(before: idx)] == "." { return nil }
                if end < text.endIndex, text[end] == "." { return nil }
                let previousWord = text[..<idx].split(whereSeparator: { $0.isWhitespace }).last.map(String.init) ?? ""
                if abbreviations.contains(previousWord.lowercased()) { return nil }
                if previousWord.count == 1, previousWord.first?.isLetter == true { return nil }
            }
            // Only the last mark of a punctuation cluster ends the sentence.
            if end < text.endIndex, ".!?".contains(text[end]) { return nil }
            while end < text.endIndex, "”’\"')]}".contains(text[end]) { end = text.index(after: end) }
            if end == text.endIndex { return final ? end : nil }
            return text[end].isWhitespace ? end : nil
        }
    }

    private func flushSpeech(final: Bool) {
        while !spokenBuffer.isEmpty {
            let buffer = spokenBuffer
            // Wait for a true sentence boundary, including the closing quote.
            // At stream completion, speak any remaining unpunctuated final thought.
            guard let end = naturalSentenceEnds(buffer, final: final).first ?? (final ? buffer.endIndex : nil) else { return }
            let sentence = String(buffer[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            spokenBuffer = String(buffer[end...])
            if !sentence.isEmpty { speak(sentence) }
        }
    }

    private func speak(_ text: String) {
        let clean = text.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, voiceError == nil else { return }
        if timings.firstChunkQueued == nil { timings.firstChunkQueued = elapsed }
        queuedSentences += 1; queuedSentenceWords += wordCount(clean)
        pendingSpeech.append(clean)
        startRendering()
    }
    // Rendering and playback are independent: synthesize upcoming sentences while Ulu speaks.
    private func startRendering() {
        guard renderTask == nil, !pendingSpeech.isEmpty else { return }
        let session = voiceSession
        renderTask = Task {
            while !pendingSpeech.isEmpty && !Task.isCancelled && session == voiceSession {
                let sentence = pendingSpeech.removeFirst()
                let words = max(1, wordCount(sentence))
                if timings.firstChunkWords == nil { timings.firstChunkWords = words }
                renderWordCount = words; renderStartedAt = elapsed
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("ulu-voice-\(UUID().uuidString).wav")
                do {
                    if audioPlayer?.isPlaying != true && phase != "speaking" {
                        status = playbackGateTask == nil ? "Preparing voice…" : "Buffering voice…"
                    }
                    let cacheHit = try await voiceWorker.synthesize(sentence, voice: voiceID, to: file)
                    guard session == voiceSession, !Task.isCancelled else { try? FileManager.default.removeItem(at: file); return }
                    let renderElapsed = max(0, elapsed - (renderStartedAt ?? elapsed))
                    if !cacheHit {
                        // Cached audio does not make future uncached sentences faster.
                        let sample = min(0.65, max(0.10, renderElapsed / Double(words)))
                        synthesisSecondsPerWord = 0.7 * synthesisSecondsPerWord + 0.3 * sample
                    }
                    renderStartedAt = nil; renderWordCount = 0
                    if timings.firstWavReady == nil { timings.firstWavReady = elapsed; timings.firstVoiceCacheHit = cacheHit }
                    timings.audioChunks = (timings.audioChunks ?? 0) + 1
                    // Prepare the next audio player while the previous clip is still playing.
                    let preparedPlayer = try AVAudioPlayer(contentsOf: file)
                    preparedPlayer.prepareToPlay()
                    if timings.openingAudioDuration == nil { timings.openingAudioDuration = preparedPlayer.duration }
                    readyAudio.append((file: file, player: preparedPlayer))
                    startPlayback()
                } catch {
                    try? FileManager.default.removeItem(at: file)
                    guard session == voiceSession, !Task.isCancelled else { return }
                    renderStartedAt = nil; renderWordCount = 0
                    voiceError = voiceName + ": " + error.localizedDescription; pendingSpeech.removeAll(); status = voiceError!; break
                }
            }
            guard session == voiceSession else { return }
            renderTask = nil
            if !readyAudio.isEmpty { startPlayback() }
            settleSpeech()
        }
    }
    private func estimateSynthesis(words: Int) -> Double {
        max(0.7, 0.30 + Double(max(1, words)) * synthesisSecondsPerWord)
    }

    // Predict the next decoded audio from an in-flight render, a queued sentence,
    // or the incomplete streaming text. Estimates deliberately exclude cache hits.
    private func estimatedNextAudioTime() -> Double? {
        guard voiceError == nil else { return nil }
        if let began = renderStartedAt {
            return max(0.40, estimateSynthesis(words: renderWordCount) - max(0, elapsed - began))
        }
        if let next = pendingSpeech.first { return estimateSynthesis(words: wordCount(next)) }
        if generationDone { return nil }
        let partial = wordCount(spokenBuffer)
        let average = queuedSentences == 0 ? 9 : Double(queuedSentenceWords) / Double(queuedSentences)
        let expected = max(partial + 2, max(9, Int(average.rounded(.up))))
        let observed = max(0.5, elapsed - (timings.firstText ?? elapsed))
        let wordsPerSecond = min(6.0, max(1.5, Double(generatedWords) / observed))
        let textRemaining = max(0.35, Double(expected - partial) / wordsPerSecond)
        return textRemaining + estimateSynthesis(words: expected)
    }

    private func startPlayback() {
        guard speechTask == nil, !readyAudio.isEmpty else { return }
        let session = voiceSession
        // Immediate mode is an A/B comparison, not a return to fragment synthesis.
        // After an actual underrun, resume at the next complete sentence promptly.
        if !fastVoiceStart && timings.firstSpeech == nil, let next = estimatedNextAudioTime() {
            let coverage = readyAudio.reduce(0.0) { $0 + $1.player.duration }
            let now = elapsed
            if bufferingStartedAt == nil { bufferingStartedAt = now }
            let waiting = max(0, now - (bufferingStartedAt ?? now))
            // Add a small safety margin. Limit initial extra wait to four seconds
            // so an unexpectedly stalled model cannot indefinitely hide ready speech.
            if coverage < next + 0.45 && waiting < 4.0 {
                status = "Buffering voice…"
                if playbackGateTask == nil {
                    playbackGateTask = Task {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        guard !Task.isCancelled, session == voiceSession else { return }
                        playbackGateTask = nil
                        startPlayback()
                    }
                }
                return
            }
        }
        playbackGateTask?.cancel(); playbackGateTask = nil
        bufferingStartedAt = nil
        speechTask = Task {
            while !readyAudio.isEmpty && !Task.isCancelled && session == voiceSession {
                let clip = readyAudio.removeFirst()
                defer { try? FileManager.default.removeItem(at: clip.file) }
                do {
                    let player = clip.player
                    audioPlayer = player
                    guard player.play() else { throw NSError(domain: "Ulu voice", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not play audio"]) }
                    speechGapTask?.cancel(); speechGapTask = nil
                    if let ended = lastAudioFinishedAt {
                        let gap = max(0, elapsed - ended)
                        timings.longestAudioGap = max(timings.longestAudioGap ?? 0, gap)
                        if gap > 0.25 { NSLog("Ulu latency: audio underrun %.2fs", gap) }
                    } else {
                        timings.firstSpeech = elapsed
                        timings.longestAudioGap = 0
                        NSLog("Ulu latency: first audio %.2fs", elapsed)
                    }
                    phase = "speaking"; status = "Speaking · \(voiceName)"
                    while player.isPlaying { try await Task.sleep(nanoseconds: 10_000_000) }
                    audioPlayer = nil; lastAudioFinishedAt = elapsed
                } catch {
                    guard session == voiceSession, !Task.isCancelled else { return }
                    audioPlayer = nil
                    voiceError = voiceName + ": " + error.localizedDescription; status = voiceError!
                    stopVoice(); settleSpeech(); return
                }
            }
            guard session == voiceSession else { return }
            speechTask = nil
            if !readyAudio.isEmpty { startPlayback() }
            settleSpeech()
        }
    }
    private func settleSpeech() {
        if !speechBusy && generationDone { finish() }
        else if audioPlayer?.isPlaying != true {
            // Do not flip the animation during normal gaps between audio files.
            guard phase == "speaking", speechGapTask == nil else { return }
            let session = voiceSession
            speechGapTask = Task {
                try? await Task.sleep(nanoseconds: 850_000_000)
                guard !Task.isCancelled, session == voiceSession else { return }
                speechGapTask = nil
                guard audioPlayer?.isPlaying != true, active else { return }
                phase = "thinking"
                if voiceError == nil { status = speechBusy ? "Preparing voice…" : "Responding…" }
            }
        }
    }
    private func stopVoice() {
        voiceSession = UUID(); playbackGateTask?.cancel(); playbackGateTask = nil; bufferingStartedAt = nil
        renderStartedAt = nil; renderWordCount = 0
        speechGapTask?.cancel(); speechGapTask = nil; speechTask?.cancel(); speechTask = nil; renderTask?.cancel(); renderTask = nil
        audioPlayer?.stop(); audioPlayer = nil
        for clip in readyAudio { clip.player.stop(); try? FileManager.default.removeItem(at: clip.file) }
        readyAudio.removeAll(); pendingSpeech.removeAll(); spokenBuffer = ""
    }
    private func finish() {
        if voice, voiceError == nil, !timings.stopped { timings.speechComplete = lastAudioFinishedAt }
        playbackGateTask?.cancel(); playbackGateTask = nil; bufferingStartedAt = nil
        speechGapTask?.cancel(); speechGapTask = nil; active = false; phase = "idle"
        status = voiceError ?? (timings.stopped ? "Stopped" : "Ready")
    }
    func stop() {
        guard status != "Transcribing locally…" else { return }
        timings.stopped = true
        if generationDone { stopVoice(); finish(); return }
        task?.cancel(); stopVoice(); status = "Stopping…"
    }
}

struct AnimationPlan: Equatable {
    let url: URL
    let fallback: URL?
    let oneShot: UUID?
    let phase: String
}

// Two persistent video surfaces. The visible player is never cleared to load
// another clip; the next player is prepared underneath it and promoted only
// after its video layer can display a decoded frame.
final class AnimationView: NSView {
    let surfaces = [AVPlayerLayer(), AVPlayerLayer()]
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        for surface in surfaces {
            surface.backgroundColor = NSColor.black.cgColor
            surface.videoGravity = .resizeAspect
            layer?.addSublayer(surface)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for surface in surfaces { surface.frame = bounds }
        CATransaction.commit()
    }
    func reveal(_ index: Int) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for i in surfaces.indices { surfaces[i].zPosition = i == index ? 1 : 0 }
        CATransaction.commit()
    }
}

@MainActor struct LoopVideo: NSViewRepresentable {
    let plan: AnimationPlan
    @MainActor final class Coordinator {
        private let players = [AVPlayer(), AVPlayer()]
        private weak var view: AnimationView?
        private var front: Int?
        private var desired: AnimationPlan?
        private var consumed: UUID?
        private var currentEnded = false
        private var urgent = false
        private var closed = false
        private var loaded: [URL?] = [nil, nil]
        private var prepared = [false, false]
        private var loadIDs = [UUID(), UUID()]
        private var observations: [NSKeyValueObservation] = []
        private var itemObservations: [NSKeyValueObservation?] = [nil, nil]
        private var endObservers: [NSObjectProtocol?] = [nil, nil]
        private var failedURLs = Set<URL>()

        func attach(_ view: AnimationView) {
            self.view = view
            for i in players.indices {
                players[i].isMuted = true
                players[i].actionAtItemEnd = .pause
                players[i].automaticallyWaitsToMinimizeStalling = false
                view.surfaces[i].player = players[i]
                observations.append(view.surfaces[i].observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in
                    guard let coordinator = self else { return }
                    DispatchQueue.main.async { coordinator.advanceIfReady() }
                })
            }
        }

        func setPlan(_ plan: AnimationPlan) {
            guard !closed, desired != plan else { return }
            // Interactive state changes should not wait out a long idle/bored clip.
            // Idle variations and same-state loops still finish naturally.
            if let previous = desired, previous.phase != plan.phase { urgent = true }
            if desired?.oneShot != plan.oneShot { consumed = nil }
            desired = plan
            failedURLs.removeAll()
            prepareNext()
        }

        private func targetURL() -> URL? {
            guard let plan = desired else { return nil }
            let target = (plan.oneShot != nil && consumed == plan.oneShot) ? (plan.fallback ?? plan.url) : plan.url
            if !failedURLs.contains(target) { return target }
            if let fallback = plan.fallback, !failedURLs.contains(fallback) { return fallback }
            return nil
        }

        private func standbyIndex() -> Int { front == 0 ? 1 : 0 }

        private func prepareNext() {
            guard !closed, let url = targetURL() else { return }
            let i = standbyIndex()
            // If we returned to the already visible state, let that clip finish.
            if let front = front, loaded[front] == url, !currentEnded { urgent = false }
            if loaded[i] != url || players[i].currentItem == nil {
                load(url, into: i)
            }
            advanceIfReady()
        }

        private func load(_ url: URL, into i: Int) {
            let player = players[i]
            player.pause()
            prepared[i] = false
            itemObservations[i]?.invalidate(); itemObservations[i] = nil
            if let observer = endObservers[i] { NotificationCenter.default.removeObserver(observer) }
            endObservers[i] = nil
            player.replaceCurrentItem(with: nil)
            loaded[i] = url
            let loadID = UUID()
            loadIDs[i] = loadID
            let item = AVPlayerItem(url: url)
            player.replaceCurrentItem(with: item)
            endObservers[i] = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                guard let coordinator = self else { return }
                DispatchQueue.main.async {
                    guard !coordinator.closed, coordinator.loadIDs[i] == loadID, coordinator.front == i else { return }
                    coordinator.currentEnded = true
                    coordinator.advanceIfReady()
                }
            }
            itemObservations[i] = item.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
                guard let coordinator = self else { return }
                DispatchQueue.main.async {
                    // Only inspect AVPlayerItem on the main actor. Immutable loadID
                    // rejects callbacks from retired clips without sharing weak captures.
                    guard !coordinator.closed, coordinator.loadIDs[i] == loadID,
                          let currentItem = coordinator.players[i].currentItem else { return }
                    if currentItem.status == .failed {
                        coordinator.failedURLs.insert(url)
                        if coordinator.front == i { coordinator.currentEnded = true }
                        NSLog("Ulu animation failed: %@", url.lastPathComponent)
                        coordinator.prepareNext()
                        return
                    }
                    guard currentItem.status == .readyToPlay, coordinator.front != i else { return }
                    coordinator.players[i].seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak coordinator] finished in
                        guard finished, let owner = coordinator else { return }
                        DispatchQueue.main.async {
                            guard !owner.closed, owner.loadIDs[i] == loadID, owner.front != i else { return }
                            owner.prepared[i] = true
                            if owner.view?.surfaces[i].isReadyForDisplay != true, owner.players[i].status == .readyToPlay {
                                owner.players[i].preroll(atRate: 1) { [weak owner] _ in
                                    guard let readyOwner = owner else { return }
                                    DispatchQueue.main.async {
                                        guard !readyOwner.closed, readyOwner.loadIDs[i] == loadID else { return }
                                        readyOwner.advanceIfReady()
                                    }
                                }
                            }
                            owner.advanceIfReady()
                        }
                    }
                }
            }
        }

        private func advanceIfReady() {
            guard !closed, let view = view, let url = targetURL() else { return }
            let i = standbyIndex()
            guard loaded[i] == url, prepared[i], players[i].currentItem?.status == .readyToPlay,
                  view.surfaces[i].isReadyForDisplay else { return }
            guard front == nil || currentEnded || urgent else { return }
            if let old = front { players[old].pause() }
            // Atomic z-order change, without clearing or fading the visible frame.
            view.reveal(i)
            front = i; currentEnded = false; urgent = false
            if let plan = desired, url == plan.url, let once = plan.oneShot { consumed = once }
            players[i].play()
            // The old surface is now behind the new one and safe to reload.
            let previous = standbyIndex()
            loaded[previous] = nil
            prepareNext()
        }

        func close() {
            closed = true
            observations.forEach { $0.invalidate() }; observations.removeAll()
            itemObservations.forEach { $0?.invalidate() }
            for observer in endObservers { if let observer = observer { NotificationCenter.default.removeObserver(observer) } }
            for player in players { player.pause(); player.replaceCurrentItem(with: nil) }
            view = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> AnimationView {
        let v = AnimationView(frame: .zero)
        context.coordinator.attach(v)
        context.coordinator.setPlan(plan)
        return v
    }
    func updateNSView(_ v: AnimationView, context: Context) { context.coordinator.setPlan(plan) }
    static func dismantleNSView(_ v: AnimationView, coordinator: Coordinator) { coordinator.close() }
}

struct LatencyPanel: View {
    let timing: TurnTimings
    let withVoice: Bool

    private func metric(_ label: String, _ seconds: Double?, emphasis: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 13)).foregroundColor(.secondary)
            Text(seconds.map { String(format: "%.2f s", $0) } ?? "—")
                .font(.system(size: emphasis ? 24 : 17, weight: .medium, design: .monospaced))
                .foregroundColor(emphasis ? Color(red: 0.78, green: 0.67, blue: 0.96) : .primary)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Response timing").font(.system(size: 16, weight: .semibold))
                Spacer()
                if let count = timing.audioChunks { Text("\(count) audio segments").font(.caption).foregroundColor(.secondary) }
                if let words = timing.firstChunkWords { Text("First audio: \(words) words").font(.caption).foregroundColor(.secondary) }
                if let words = timing.words { Text("\(words) words").font(.caption).foregroundColor(.secondary) }
                if timing.stopped { Text("Stopped").font(.caption).foregroundColor(.secondary) }
            }
            HStack(spacing: 12) {
                metric("Transcription", timing.transcription)
                metric("First text", timing.firstText, emphasis: true)
                metric("Text finished", timing.textComplete)
                metric("First speech", timing.firstSpeech, emphasis: true)
            }
            HStack(spacing: 12) {
                metric("Model first token", timing.modelFirstToken)
                metric("Text to voice chunk", timing.firstChunkDelay)
                metric("First voice synthesis", timing.firstSynthesis)
                metric("Speech finished", timing.speechComplete)
                metric("Longest audio gap", timing.longestAudioGap)
            }
            Text("First text, text finished, first speech and speech finished are measured from Send or Finish speaking. Model and synthesis times isolate their own stages; text to voice chunk measures how long the speech buffer waits after the first text.")
                .font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let duration = timing.openingAudioDuration {
                Text(String(format: "Opening sentence: %.2f s of audio", duration) + (timing.startupBuffer.map { String(format: " · Startup buffer: %.2f s", $0) } ?? "")).font(.caption).foregroundColor(.secondary)
            }
            if let context = timing.contextLabel, let characters = timing.promptCharacters {
                Text("Context: \(context) · \(characters) system characters" + (timing.firstVoiceCacheHit.map { $0 ? " · First voice: cached" : " · First voice: generated" } ?? "")).font(.caption).foregroundColor(.secondary)
            }
            if !withVoice { Text("Text-only test: voice synthesis is disabled.").font(.caption).foregroundColor(.secondary) }
        }
        .padding(18)
        .background(Color.white.opacity(0.055))
    }
}

@MainActor struct ContentView: View {
    @StateObject private var ulu = Ulu()
    let lavender = Color(red: 0.78, green: 0.67, blue: 0.96)
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Ulu").font(.system(size: 24, weight: .semibold))
                Text("0.6.10 · Latency test").foregroundColor(.secondary)
                Spacer()
                Button(ulu.animationEnabled ? "Video: On" : "Video: Off") { ulu.toggleAnimation() }
                    .disabled(ulu.active || ulu.recording)
                if ulu.animationEnabled {
                    Button("Animations") { ulu.selectFolder() }.disabled(ulu.active || ulu.recording)
                }
                Toggle("Single turn", isOn: $ulu.singleTurn).toggleStyle(.switch).disabled(ulu.active || ulu.recording)
                Toggle("Concise", isOn: $ulu.concise).toggleStyle(.switch).disabled(ulu.active || ulu.recording)
                Button("New chat") { ulu.clear() }.disabled(ulu.active || ulu.recording)
            }.padding(20)
            Divider().opacity(0.35)
            if ulu.animationEnabled {
                ZStack {
                    Color.black
                    if let plan = ulu.animationPlan() { LoopVideo(plan: plan) }
                    else { Button("Choose Ulu's animations") { ulu.selectFolder() }.buttonStyle(.plain).foregroundColor(lavender) }
                }.frame(height: 340)
                if let notice = ulu.animationNotice { Text(notice).font(.caption).foregroundColor(.secondary) }
            }
            LatencyPanel(timing: ulu.timings, withVoice: ulu.voice)
            Text(ulu.status).font(.system(size: 12, design: .monospaced)).foregroundColor(lavender).padding(.vertical, 8)
            Divider().opacity(0.35)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        ForEach(ulu.messages) { message in
                            VStack(alignment: .leading, spacing: 7) {
                                Text(message.role == "user" ? "Mete" : "Ulu")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(message.role == "user" ? .secondary : lavender)
                                Text(message.content.isEmpty ? "…" : message.content)
                                    .font(.system(size: 19, weight: .regular))
                                    .lineSpacing(5)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.id(message.id)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }.padding(24)
                }
                .onChange(of: ulu.messages.last?.content ?? "") { _ in
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }.frame(minHeight: 140)
            Divider().opacity(0.35)
            VStack(alignment: .leading, spacing: 10) { TextField("Talk to Ulu…", text: $ulu.draft).font(.system(size: 18)).controlSize(.large).textFieldStyle(.roundedBorder).onSubmit { ulu.send() }; HStack { Button { if ulu.recording { ulu.stopRecording() } else { ulu.startRecording() } } label: { Label(ulu.recording ? "Finish speaking" : "Speak", systemImage: ulu.recording ? "stop.fill" : "mic") }.disabled(ulu.active); Toggle("Sound", isOn: $ulu.voice).toggleStyle(.switch).disabled(ulu.active || ulu.recording); Toggle("Immediate", isOn: $ulu.fastVoiceStart).toggleStyle(.switch).disabled(!ulu.voice || ulu.active || ulu.recording); if ulu.voice && !ulu.fastVoiceStart { Text("Adaptive buffer").font(.caption).foregroundColor(.secondary) }; Spacer(); if ulu.active { Button("Stop") { ulu.stop() }.disabled(ulu.status == "Transcribing locally…" || ulu.status == "Stopping…") } else { Button("Send") { ulu.send() }.keyboardShortcut(.return, modifiers: [.command]).disabled(ulu.recording || ulu.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) } } }.padding(20)
        }.frame(minWidth: 740, idealWidth: 900, minHeight: ulu.animationEnabled ? 840 : 520, idealHeight: ulu.animationEnabled ? 940 : 650).background(Color.black).preferredColorScheme(.dark)
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in if ulu.animationEnabled { ulu.idleTick() } }
    }
}

@main struct UluApp: App { var body: some Scene { WindowGroup { ContentView() }.windowStyle(.titleBar) } }
