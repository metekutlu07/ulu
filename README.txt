Ulu 0.5 — expressive animation cycle and early speech

Quit Ulu (Cmd+Q). In Terminal type bash followed by a space and drag install-ulu.command into the window, then press Enter. No new dependencies. Keep your local llama-server running.

Animation: a single persistent AVQueuePlayer queues the next video instead of removing/recreating the player during each state change. Current clips are allowed to finish before the next starts. A hello/greeting (or emergence) video plays once when Ulu opens or when its animation folder is selected. If idle, the next variation starts after roughly 15 seconds, with bored/bold/lying first, then other non-core clips in the selected folder about every 22 seconds. Core idle/listening/thinking/speaking clips are reserved for their corresponding states. The controller recognizes common clip names. This is clip sequencing, not lip sync; transitions can be delayed by the remaining length of a clip, and a mismatch between first/last video frames or decoding delay may still be visible.

Speech: the first chunk is submitted after four completed words or an earlier full stop. Later chunks are rendered concurrently with playback. Shorter openings can slightly change phrasing/intonation, and perceived startup speed still depends on CPU synthesis time. Previous voice choices, name pronunciation, large figure and locally stored conversations remain.

Source and scripts validated structurally here; macOS compilation and actual visual/audio behavior still need testing on your Mac.
