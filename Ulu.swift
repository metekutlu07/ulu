import SwiftUI
import AppKit
import AVFoundation
import AVKit
import Combine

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
    private func request(_ fields: [String: String]) throws {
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
    }
    func warm() { queue.async { try? self.request(["warm": "1"]) } }
    func synthesize(_ text: String, voice: String, to url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { do { try self.request(["text": text, "path": url.path, "voice": voice]); continuation.resume() } catch { continuation.resume(throwing: error) } }
        }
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
    @Published var status = "Ready"
    @Published var voice = true
    @Published var voiceName = "Michael" { didSet { UserDefaults.standard.set(voiceName, forKey: "uluVoiceName") } }
    @Published var folder: URL?
    @Published var active = false
    @Published var recording = false
    private var recorder: AVAudioRecorder?
    private var wav: URL?
    private var task: Task<Void, Never>?
    private let voiceWorker = VoiceWorker()
    private var speechTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?
    private var readyAudio: [URL] = []
    private var firstChunkSent = false
    private var speechBusy: Bool { speechTask != nil || renderTask != nil || !readyAudio.isEmpty || !pendingSpeech.isEmpty }
    private var audioPlayer: AVAudioPlayer?
    private var pendingSpeech: [String] = []
    private var voiceError: String?
    private var voiceSession = UUID()
    private var generationDone = true
    private var spokenBuffer = ""
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var dataDir: URL { home.appendingPathComponent("Library/Application Support/Ulu", isDirectory: true) }
    private var history: URL { dataDir.appendingPathComponent("history.json") }
    override init() {
        super.init(); voiceWorker.warm()
        if let name = UserDefaults.standard.string(forKey: "uluVoiceName"), ["Michael", "Bella"].contains(name) { voiceName = name }
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: history), let saved = try? JSONDecoder().decode([Message].self, from: data) { messages = saved }
        if let path = UserDefaults.standard.string(forKey: "animationFolder") { folder = URL(fileURLWithPath: path); greet() }
    }
    func save() { if let data = try? JSONEncoder().encode(messages) { try? data.write(to: history, options: .atomic) } }
    func clear() { guard !active && !recording else { return }; messages = []; save(); status = "New conversation" }
    func selectFolder() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false; panel.prompt = "Choose animation folder"
        if panel.runModal() == .OK, let url = panel.url { folder = url; UserDefaults.standard.set(url.path, forKey: "animationFolder"); variationIndex = 0; greet() }
    }
    private let animationAliases: [String: [String]] = [
        "speaking": ["speaking", "talking", "speak", "speech", "lip-sync", "lip_sync", "lipsync", "talk"],
        "listening": ["listening", "listen"], "thinking": ["thinking", "think"], "idle": ["idle", "resting"],
        "hello": ["hello", "greeting", "greet", "waving", "wave", "hi", "salute"],
        "bored": ["bored", "boredom", "bold", "lying", "laying", "lying-down"]
    ]
    private func videoFiles() -> [URL] {
        guard let folder = folder else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { ["mp4", "mov", "m4v"].contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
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
        guard phase == "idle", !active, !recording, Date() >= nextVariationAt else { return }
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
        let idle = animation(for: "idle") ?? videoFiles().first
        if phase == "idle", let variation = idleVariation, variation != idle {
            return AnimationPlan(url: variation, fallback: idle, oneShot: idleVariationID)
        }
        guard let url = animation(for: phase) ?? idle else { return nil }
        return AnimationPlan(url: url, fallback: idle, oneShot: nil)
    }
    var animationNotice: String? {
        if phase == "speaking", folder != nil, animation(for: "speaking") == nil { return "Speaking animation not found. Use speaking.mp4 or talking.mp4." }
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
            } catch { status = error.localizedDescription }
        }
    }
    func stopRecording() {
        guard recording, let file = wav else { return }
        recorder?.stop(); recorder = nil; recording = false; active = true; phase = "thinking"; status = "Transcribing locally…"
        let whisper = home.appendingPathComponent("ulu-whisper/build/bin/whisper-cli")
        let model = home.appendingPathComponent("ulu-whisper/models/ggml-base.en.bin")
        Task {
            do {
                let text = try await Task.detached(priority: .userInitiated) { () throws -> String in
                    defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: URL(fileURLWithPath: file.path + ".txt")) }
                    guard FileManager.default.isExecutableFile(atPath: whisper.path), FileManager.default.fileExists(atPath: model.path) else { throw NSError(domain: "Ulu", code: 1, userInfo: [NSLocalizedDescriptionKey: "Whisper isn't installed. Run install-whisper.command."]) }
                    let p = Process(); p.executableURL = whisper; p.arguments = ["-m", model.path, "-f", file.path, "-l", "en", "-t", "4", "-otxt", "-of", file.path]; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                    try p.run(); p.waitUntilExit()
                    guard p.terminationStatus == 0 else { throw NSError(domain: "Ulu", code: 2, userInfo: [NSLocalizedDescriptionKey: "Whisper could not transcribe the recording."]) }
                    return try String(contentsOfFile: file.path + ".txt", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
                }.value
                active = false; draft = text
                if text.isEmpty { phase = "idle"; status = "No speech detected" } else { send() }
            } catch { active = false; phase = "idle"; status = error.localizedDescription }
        }
    }
    func send() {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !active, !recording else { return }
        draft = ""; messages.append(Message(role: "user", content: prompt)); save()
        let recent = Array(messages.suffix(10)).map { ["role": $0.role, "content": String($0.content.prefix(1800))] }
        messages.append(Message(role: "assistant", content: "")); let index = messages.count - 1
        active = true; generationDone = false; spokenBuffer = ""; firstChunkSent = false; voiceError = nil; phase = "thinking"; status = "Thinking…"
        let system = ["role": "system", "content": "You are Ulu, an AI research companion for Mete Kutlu's Thinking Rocks artistic research project. Speak naturally in concise conversational English, usually two or three sentences. Be curious and thoughtful. Separate observations from speculation and acknowledge uncertainty. Do not claim access to files or tools you have not been given."]
        task = Task {
            do {
                var req = URLRequest(url: URL(string: "http://127.0.0.1:8091/v1/chat/completions")!)
                req.httpMethod = "POST"; req.timeoutInterval = 180; req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: ["model": "Qwen3-VL-4B-Instruct", "messages": [system] + recent, "stream": true, "temperature": 0.65, "max_tokens": 350])
                let (bytes, response) = try await URLSession.shared.bytes(for: req)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw NSError(domain: "Ulu", code: 3, userInfo: [NSLocalizedDescriptionKey: "Local model returned an error. Check llama-server."]) }
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    guard line.hasPrefix("data:") else { continue }
                    let value = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if value == "[DONE]" { break }
                    guard let obj = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any], let choices = obj["choices"] as? [[String: Any]], let delta = choices.first?["delta"] as? [String: Any], let token = delta["content"] as? String else { continue }
                    messages[index].content += token; if voice { spokenBuffer += token; flushSpeech(final: false) }; if voiceError == nil { status = audioPlayer?.isPlaying == true ? "Speaking · \(voiceName)" : (speechBusy ? "Preparing voice…" : "Responding…") }
                }
                if voice { flushSpeech(final: true) }; generationDone = true; save()
                if !speechBusy { finish() }
            } catch {
                stopVoice(); generationDone = true; active = false; phase = "idle"
                status = Task.isCancelled ? "Stopped" : "Connection error: start llama-server on port 8091."
                if messages[index].content.isEmpty { messages.remove(at: index) }; save()
            }
        }
    }
    // Start the first sentence quickly; group later sentences to preserve phrasing.
    private func flushSpeech(final: Bool) {
        while !spokenBuffer.isEmpty {
            let ends = spokenBuffer.indices.filter { ".!?\n;:,".contains(spokenBuffer[$0]) }
            // A complete word needs a following separator; don't split an unfinished streamed token.
            let boundaries = spokenBuffer.indices.filter { idx in
                spokenBuffer[idx].isWhitespace && idx != spokenBuffer.startIndex && !spokenBuffer[spokenBuffer.index(before: idx)].isWhitespace
            }
            var cut: String.Index? = nil
            let wordLimit = firstChunkSent ? 15 : 4
            if boundaries.count >= wordLimit {
                let wordCut = spokenBuffer.index(after: boundaries[wordLimit - 1])
                // Prefer a nearby punctuation boundary where possible, otherwise start after four words.
                if let p = ends.last(where: { $0 < wordCut && spokenBuffer[..<$0].split(whereSeparator: { $0.isWhitespace }).count >= (firstChunkSent ? 5 : 2) }) { cut = spokenBuffer.index(after: p) }
                else { cut = wordCut }
            } else if let p = ends.first(where: { ".!?\n".contains(spokenBuffer[$0]) }) {
                cut = spokenBuffer.index(after: p)
            } else if final { cut = spokenBuffer.endIndex }
            guard let cut = cut else { break }
            let part = String(spokenBuffer[..<cut]); spokenBuffer = String(spokenBuffer[cut...])
            if !part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { speak(part); firstChunkSent = true }
        }
    }
    private func speak(_ text: String) {
        let clean = text.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, voiceError == nil else { return }
        pendingSpeech.append(clean)
        startRendering()
    }
    // Rendering and playback are independent: synthesize upcoming audio while Michael speaks.
    private func startRendering() {
        guard renderTask == nil, !pendingSpeech.isEmpty else { return }
        let session = voiceSession
        renderTask = Task {
            while !pendingSpeech.isEmpty && !Task.isCancelled && session == voiceSession {
                let sentence = pendingSpeech.removeFirst()
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("ulu-voice-\(UUID().uuidString).wav")
                do {
                    if audioPlayer?.isPlaying != true { status = "Preparing voice…" }
                    try await voiceWorker.synthesize(sentence, voice: voiceName == "Bella" ? "af_bella" : "am_michael", to: file)
                    guard session == voiceSession, !Task.isCancelled else { try? FileManager.default.removeItem(at: file); return }
                    readyAudio.append(file)
                    startPlayback()
                } catch {
                    try? FileManager.default.removeItem(at: file)
                    guard session == voiceSession, !Task.isCancelled else { return }
                    voiceError = voiceName + ": " + error.localizedDescription; pendingSpeech.removeAll(); status = voiceError!; break
                }
            }
            guard session == voiceSession else { return }
            renderTask = nil
            settleSpeech()
        }
    }
    private func startPlayback() {
        guard speechTask == nil, !readyAudio.isEmpty else { return }
        let session = voiceSession
        speechTask = Task {
            while !readyAudio.isEmpty && !Task.isCancelled && session == voiceSession {
                let file = readyAudio.removeFirst()
                defer { try? FileManager.default.removeItem(at: file) }
                do {
                    let player = try AVAudioPlayer(contentsOf: file)
                    audioPlayer = player; player.prepareToPlay()
                    guard player.play() else { throw NSError(domain: "Michael", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not play audio"]) }
                    phase = "speaking"; status = "Speaking · \(voiceName)"
                    while player.isPlaying { try await Task.sleep(nanoseconds: 20_000_000) }
                    audioPlayer = nil
                } catch {
                    guard session == voiceSession, !Task.isCancelled else { return }
                    audioPlayer = nil
                    voiceError = voiceName + ": " + error.localizedDescription; status = voiceError!; break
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
        else if audioPlayer?.isPlaying != true { phase = "thinking"; if voiceError == nil { status = speechBusy ? "Preparing voice…" : "Responding…" } }
    }
    private func stopVoice() {
        voiceSession = UUID(); speechTask?.cancel(); speechTask = nil; renderTask?.cancel(); renderTask = nil
        audioPlayer?.stop(); audioPlayer = nil
        for file in readyAudio { try? FileManager.default.removeItem(at: file) }
        readyAudio.removeAll(); pendingSpeech.removeAll(); spokenBuffer = ""
    }
    private func finish() { active = false; phase = "idle"; status = voiceError ?? "Ready · \(voiceName)" }
    func stop() {
        guard status != "Transcribing locally…" else { return }
        if generationDone { stopVoice(); finish(); return }
        task?.cancel(); stopVoice(); status = "Stopping…"
    }
}

struct AnimationPlan: Equatable {
    let url: URL
    let fallback: URL?
    let oneShot: UUID?
}

// Keep one player and one view throughout all animation changes. AVQueuePlayer
// advances across pre-enqueued items, never replacing the current clip mid-play.
struct LoopVideo: NSViewRepresentable {
    let plan: AnimationPlan
    final class Coordinator {
        let player = AVQueuePlayer()
        private var desired: AnimationPlan?
        private var consumed: UUID?
        private var observation: NSKeyValueObservation?
        private var closed = false
        init() {
            player.isMuted = true; player.actionAtItemEnd = .advance
            observation = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.refill() }
            }
        }
        private func url(_ item: AVPlayerItem?) -> URL? { (item?.asset as? AVURLAsset)?.url }
        func setPlan(_ plan: AnimationPlan) {
            guard desired != plan else { return }
            desired = plan; consumed = nil; refill()
        }
        private func refill() {
            guard !closed, let desired = desired else { return }
            let current = player.currentItem
            if let once = desired.oneShot, url(current) == desired.url { consumed = once }
            let nextURL = (desired.oneShot != nil && consumed == desired.oneShot) ? (desired.fallback ?? desired.url) : desired.url
            if current == nil {
                let item = AVPlayerItem(url: nextURL)
                if player.canInsert(item, after: nil) { player.insert(item, after: nil) }
                player.play()
                return
            }
            let rest = player.items().filter { $0 !== current }
            if rest.count == 1, url(rest[0]) == nextURL { return }
            // Only amend the preloaded next item, not the item currently playing.
            for item in rest { player.remove(item) }
            let next = AVPlayerItem(url: nextURL)
            if player.canInsert(next, after: current) { player.insert(next, after: current) }
        }
        func close() { closed = true; observation?.invalidate(); observation = nil; player.pause(); player.removeAllItems() }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView(); v.controlsStyle = .none; v.videoGravity = .resizeAspect; v.showsFullScreenToggleButton = false
        v.player = context.coordinator.player; context.coordinator.setPlan(plan); return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) { context.coordinator.setPlan(plan) }
    static func dismantleNSView(_ v: AVPlayerView, coordinator: Coordinator) { coordinator.close() }
}

@MainActor struct ContentView: View {
    @StateObject private var ulu = Ulu()
    let lavender = Color(red: 0.78, green: 0.67, blue: 0.96)
    var body: some View {
        VStack(spacing: 0) {
            HStack { Text("Ulu").font(.system(size: 24, weight: .semibold)); Text("Thinking Rocks").foregroundColor(.secondary); Spacer(); Button("Animations") { ulu.selectFolder() }; Button("New chat") { ulu.clear() }.disabled(ulu.active || ulu.recording) }.padding(20)
            Divider().opacity(0.35)
            ZStack { Color.black; if let plan = ulu.animationPlan() { LoopVideo(plan: plan) } else { VStack(spacing: 12) { Image(systemName: "diamond").font(.system(size: 64, weight: .ultraLight)).foregroundColor(lavender); Button("Choose Ulu's animations") { ulu.selectFolder() }.buttonStyle(.plain).foregroundColor(lavender) } } }.frame(height: 500)
            Text(ulu.status).font(.system(size: 12, design: .monospaced)).foregroundColor(lavender).padding(.bottom, 6)
            if let notice = ulu.animationNotice { Text(notice).font(.caption).foregroundColor(.secondary).padding(.bottom, 6) }
            ScrollViewReader { proxy in ScrollView { VStack(alignment: .leading, spacing: 18) { ForEach(ulu.messages) { message in VStack(alignment: .leading, spacing: 6) { Text(message.role == "user" ? "Mete" : "Ulu").font(.caption).foregroundColor(message.role == "user" ? .secondary : lavender); Text(message.content.isEmpty ? "…" : message.content).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.id(message.id) }; Color.clear.frame(height: 1).id("bottom") }.padding(22) }.onChange(of: ulu.messages.last?.content ?? "") { _ in proxy.scrollTo("bottom", anchor: .bottom) } }
            Divider().opacity(0.35)
            VStack(alignment: .leading, spacing: 10) { TextField("Talk to Ulu…", text: $ulu.draft).textFieldStyle(.roundedBorder).onSubmit { ulu.send() }; HStack { Button { if ulu.recording { ulu.stopRecording() } else { ulu.startRecording() } } label: { Label(ulu.recording ? "Finish speaking" : "Speak", systemImage: ulu.recording ? "stop.fill" : "mic") }.disabled(ulu.active); Toggle("Voice", isOn: $ulu.voice).toggleStyle(.switch).disabled(ulu.active); Picker("Voice", selection: $ulu.voiceName) { Text("Michael").tag("Michael"); Text("Bella").tag("Bella") }.labelsHidden().frame(width: 105).disabled(ulu.active || ulu.recording); Spacer(); if ulu.active { Button("Stop") { ulu.stop() }.disabled(ulu.status == "Transcribing locally…" || ulu.status == "Stopping…") } else { Button("Send") { ulu.send() }.keyboardShortcut(.return, modifiers: [.command]).disabled(ulu.recording || ulu.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) } } }.padding(20)
        }.frame(minWidth: 880, idealWidth: 940, minHeight: 780, idealHeight: 860).background(Color.black).preferredColorScheme(.dark)
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in ulu.idleTick() }
    }
}

@main struct UluApp: App { var body: some Scene { WindowGroup { ContentView() }.windowStyle(.titleBar) } }
