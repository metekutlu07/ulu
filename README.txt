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
