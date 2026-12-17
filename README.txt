Ulu 0.6.10 - meaningful openings and research context

Preserves the complete-sentence synthesizer, voice cache, and adaptive playback scheduler from 0.6.9 unchanged. The system prompt now requests a direct, substantive opening sentence of roughly 6–10 words when voice is enabled, while allowing shorter greetings and more nuance for research. This is guidance, not a hard word limit. Cosmology, astronomical instruments and historical computation have a separate research context; generic computation no longer triggers Materials by itself. Photolithography and related terms select Materials. The animation panel is slightly shorter to reserve more space for the transcript.

Compare with 0.6.9 using Immediate OFF and the same questions (identity, location, astrolabe, photolithography, cosmology). Record first speech, first voice synthesis, startup buffer, opening words and longest audio gap. The goal is lower startup latency without sacrificing continuity. Whisper and Kokoro model/inference settings are unchanged; this isolates the effect of improved opening sentences and topic grounding. Native compilation and actual timing must be checked on the Mac.

Ulu 0.6.9 - sentence synthesis and adaptive playback buffering

One completed sentence is sent to Kokoro at a time; no arbitrary fragments, no comma cuts, no merging. A final unpunctuated thought is synthesized when generation ends. Both modes use the sentence pipeline. Immediate ON begins playback as soon as the first WAV is ready for an A/B baseline. Immediate OFF (Adaptive buffer, default) estimates remaining text and render time, using actual buffered audio duration, observed generation speed and uncached Kokoro timing. Playback starts when ready audio should cover the next sentence plus a 0.45 s margin, when no more speech is expected, or after at most four seconds of extra startup hold. If an underrun still occurs, resume at the next complete sentence without adding another startup hold. The animation engine and underlying models are unchanged.

The panel adds Startup buffer (first WAV ready to first playback), the opening sentence audio duration, and a visible 0.6.9 version label. Repeat the same prompts with Immediate OFF and then ON, including one cached opening and one new question. Compare First speech, Startup buffer and Longest audio gap. The predictive hold is an estimate, not a guarantee of zero audio underruns. Native macOS compilation and real-world timing and prosody need to be tested.

Ulu 0.6.8 - compact character, selective research context, latency experiments

Ulu has a short stable character prompt, with topic-specific sections from UluKnowledge.txt selected only for relevant questions. Multi-turn short follow-ups can retrieve the last user topic, while Single turn isolates current questions. The latency panel displays selected context and system prompt character count. Concise and Fast start behavior are unchanged. The local Whisper CLI avoids timestamp decoding with -nt and retries the original command if needed; the model file is prefetched once during recording to target cold I/O without starting another service. Kokoro retains up to 32 exact short utterances per running worker, keyed by voice and text, and avoids repeated warm inference. First-time synthesis still requires the model. The context line identifies whether the first voice clip was cached or generated. Audio chunking, prepared playback, animation and model identities are unchanged.

Test: quit Ulu, git pull and bash install-ulu.command on the existing test branch. With video enabled and Natural phrasing, repeat the same questions twice; check Core for greetings and Materials for semiconductor questions, and compare first text, transcription, synthesis, first speech and gap. Try a new question too, so cache hits are not mistaken for general improvement. Verify transcription spelling and accuracy. No new dependencies. Actual native compilation, timing and character response remain to be tested on Mac.

Ulu 0.6.7 - character, responsive natural speech and restored animation

This test release adds Ulu's project-specific identity and a bundled, editable UluKnowledge.txt. Responses should acknowledge the mineral infrastructure of AI and distinguish scientific facts from the artistic character and speculative research. Natural phrasing now allows complete short openings and punctuation-bounded opening clauses without forcing arbitrary word cuts. Fast start ON remains available as an A/B comparison. Kokoro warms the selected Bella voice instead of Michael. Future audio files are prepared before playback, and the brief animation gap grace period is extended to avoid flicker. Video restores a valid saved animation folder and persists the Video toggle; switch it off for comparable timing tests. The model, transcription CLI, voice and local server are unchanged.

Test: quit Ulu, git pull on fix/ulu-0.6-fluid-conversation, and bash install-ulu.command. Compare Video OFF, Sound ON, Single turn ON, Concise ON, Fast start OFF. Repeat the same four questions twice. Record First speech and Longest audio gap. Then switch Video ON and repeat, checking the character during recording, synthesis, speech, the final idle transition and Stop. Test identity and mineral-body questions. No new dependencies are required; native compilation and actual timing/prosody/animation must be confirmed on the target Mac.

Ulu 0.6.6 - natural phrasing

Fast start is OFF by default, activating natural sentence-based synthesis. The app waits for real sentence punctuation rather than splitting at arbitrary word counts; closing quotes, common abbreviations, decimals and ellipses are considered. A very short opening sentence can be combined with the next complete one. The spoken prompt also encourages short self-contained sentences. Synthesis remains pipelined as soon as a complete sentence is available; successive complete sentences may be coalesced when already queued. Fast start ON preserves 0.6.5 word-limited buffering for A/B comparison. Natural phrasing may increase first speech latency, particularly for long initial sentences, but should reduce artificial sentence-ending pitch and mid-thought stops. Native compilation and actual prosody remain to be tested.

Ulu 0.6.5 - continuous fast speech

Fast start now uses a first fragment of up to six complete words, a first follow-up of up to eight, then up to twelve words for subsequent chunks. Sentence/clause boundaries still take priority. Rendering does not merge queued fragments into oversized requests in fast mode. This targets playback starvation after the initial short chunk (observed up to 2.56 seconds of inter-clip silence). Fast start OFF preserves the original 0.6.2 thresholds. The panel counts synthesized audio chunks. Compare first speech, longest audio gap and natural phrasing on the same 20-30 word response with video off. Shorter fragments may affect prosody or change synthesis overhead; native timing verification is pending.

Ulu 0.6.4 - readability and safer fast start

Conversation text is now 19 point with relaxed line spacing; speaker labels and input are larger. Voice selection is temporarily hidden and Bella is fixed for this benchmark. Sound starts ON and the Sound toggle remains available for text-only comparisons. Fast start requires at least four words in a non-final sentence fragment (unless the entire reply has already finished), instead of allowing an initial three-word sentence. The six-word upper threshold and subsequent chunking are unchanged. Compare first speech and longest gap; the new threshold may help but does not guarantee no underruns. Models and prompts remain unchanged.

Ulu 0.6.3 - fast first audio test

Fast start is ON by default. It submits the first completed short phrase or up to six completed words to Kokoro instead of waiting for up to twelve. Subsequent speech chunks use the same buffering as 0.6.2. Turn Fast start OFF to restore the prior thresholds. The timing panel shows the number of words in the first synthesized audio chunk. Compare identical prompts, voice, Concise and Single turn settings with video OFF. Watch First speech, First voice synthesis, Text to voice chunk and Longest audio gap. Earlier short chunks may hurt prosody or reintroduce underruns; do not assume speed improves before testing. No model or prompt changes from 0.6.2.

Ulu 0.6.2 - concise response A/B test

Concise is ON by default: 12-30 words for most replies, 3-10 for greetings, maximum 100 generated tokens. Turn Concise OFF to restore the previous prompt and 220-token limit. The models, voice and speech chunking/pipeline are unchanged. Video starts off. Compare the same spoken question and voice with Concise ON and OFF, keeping Single turn enabled. New metric "Text to voice chunk" measures time from first text to first chunk submitted to the speech queue (first voice synthesis measures queue/worker preparation until first WAV is ready). A lower total response time does not necessarily mean lower first-speech latency. Previous benchmark notes below.

Ulu 0.6.1 - latency test

The app starts with video OFF, voice OFF and Single turn ON. In this mode no AVPlayer is instantiated and the Kokoro process does not start until voice is enabled. Single turn sends only the current question and the existing system prompt (same 220-token maximum), to make repeated tests comparable. Benchmark conversations are saved separately in benchmark-history.json, leaving the previous history.json intact.

Test procedure (use the same prompt and similar length microphone recordings):
1. Keep Video OFF / Voice OFF. Type a question and note First text, Text finished, and Model first token. Repeat with the microphone to measure transcription.
2. Keep Video OFF, enable Voice and wait a few seconds for the local voice worker to warm. Repeat the same question. Note First speech, First voice synthesis and Longest audio gap. Repeat twice, because cold starts may be slower.
3. Enable Video and repeat the same question and voice setting. Compare the timings. Video is not instantiated when switched OFF.
4. Send a screenshot of the timing panel. First text and speech are end-to-end from Send or Finish speaking; first model token is from the HTTP request, and synthesis includes first chunk scheduling/worker processing. First speech marks AVAudioPlayer.play(), not measured speaker output. Audio gap excludes silence encoded within each WAV.

No model settings, prompt length limit, voice identity, or local server setup have changed from 0.6. Single turn can be disabled to include recent benchmark dialogue. The earlier saved conversation and animation folder remain intact.

Ulu 0.6 - fluid local conversation (test build)

Quit Ulu (Cmd+Q). In Terminal type bash followed by a space and drag install-ulu.command into the window, then press Enter. No new dependencies. Keep your local llama-server running on port 8091. The installer targets Intel macOS 13 or later and replaces the existing app only after successful compilation. Your saved conversation, animation folder, and voice preference are retained.

Models: Qwen3-VL-4B-Instruct (requested from local llama-server), Whisper Base English (ggml-base.en.bin), and Kokoro v1.0 ONNX (Michael / Bella). The actual loaded language-model weights depend on your llama-server configuration.

Changes:
- Direct, clear research-assistant responses; lower sampling temperature, concise answers, and no unsolicited poetic framing. Existing chat history is retained.
- Streamed text updates are batched to reduce SwiftUI work. Speech prioritizes complete sentences or clauses, avoiding the previous four-word opening. Synthesis remains concurrent with playback. Tiny pending fragments can be merged, and very short gaps no longer trigger a different animation.
- Two persistent player layers prepare the next clip underneath the visible clip. The layer swap waits for the next clip to be ready and sought to its first frame. Idle variations play through; interactive states can switch sooner. If a clip cannot load, the controller attempts the idle fallback without deliberately blanking the visible layer.
- Animation folder contents are cached until the folder is selected again.
- Timing logs include transcription, first model token, first audible playback and audio gaps over 250 ms. Use Console.app (filter "Ulu latency") or Terminal: log stream --predicate 'process == "Ulu"' --level info

Mac test checklist:
1. Start llama-server, launch Ulu, select animations and wait for bored to idle. Confirm no black flashes or disappearing figure.
2. Ask several short and long questions by typing and speaking. Confirm natural speech, analytical content, and no repeated animation changes in brief gaps.
3. Stop during speech, then send another message. Check the character remains visible and the old reply does not continue.
4. Compare the latency logs on first and subsequent requests. If Kokoro is slower than real-time, further model or hardware tuning may be required.
5. Check the clips' first/last frames if there are still visible pose or framing jumps. This is clip sequencing, not lip sync.

This build has not yet been compiled or run on macOS. Actual latency, video continuity and model behavior require testing on the target Mac.
