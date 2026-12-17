# Ulu: Voice & intelligence experiment

**Thinking Rocks / Ulu Lab — 17 December 2026**  
Working reference: Ulu 0.6.10. This closes the latency optimization phase before testing a different language model.

## Experiment 01: Overview

### Purpose
- Native Swift macOS companion for Thinking Rocks, integrating local dialogue, voice and animated character states.
- Test response speed, sentence scheduling, audio continuity and the quality of research dialogue.

### Hardware and models

| Component | Technology |
|---|---|
| Computer | MacBook Pro, Intel i9 (8-core), 64 GB RAM, AMD GPU |
| App | Native macOS / Swift, pre-rendered animation states |
| Final dialogue model | Qwen3-VL-4B-Instruct, local llama.cpp / llama-server |
| Earlier compute tests | Qwen2.5-7B and other Qwen variants, CPU / Vulkan |
| Speech recognition | Whisper base.en |
| Voice synthesis | Kokoro ONNX, Michael and Bella (Bella in final tests) |
| Animation generation | Alibaba / ModelScope, reported; exact model unverified |

### Character
- Ulu is a curious, playful amethyst companion in the Thinking Rocks lab, exploring geology, computation, cosmology and mythology.
- Intended voice: analytical, accessible, scientifically grounded and concise; avoid repetitive disclaimers. This summarizes design intent, not the verbatim system prompt.

### Problems and applied interventions

| Problem | Applied solution |
|---|---|
| Slow inference | GPU acceleration and smaller models tested |
| Delay before speech / long replies | Streaming text, concise mode, overlapping TTS |
| Mid-answer gaps / awkward phrasing | Complete sentences, adaptive audio queue |
| Repeated voice synthesis | Short-phrase audio cache |
| Generic / rigid dialogue | Character prompt, shorter thematic contexts |
| Cosmology misrouted to materials | Separate cosmology context (not yet retested) |

### Unresolved flaws
- Repeated identity statements, defensive consciousness disclaimers, generic answers, rigid philosophical judgments and one runaway repetition loop.
- Variable startup delay, speech recognition errors and unverified animation / lip-sync quality.

### Results and next steps
- 35 observed turns; final mean onset 5.78 s; average longest gap 0.01 s (98.9% lower than batch D).
- Earlier reported compute: 8.14 CPU vs approximately 39 real-chat Vulkan tok/s; not controlled.
- Freeze 0.6.10; compare language models, rewrite rigid persona guidance, improve research grounding and optimize ASR/TTS while preserving sentence-based speech.

## Results

35 distinct screenshot observations, manually transcribed; [raw measurements (CSV)](measurements.csv). The first four batches (A–D) are ordered by screenshot submission, not verified software versions. Only the final two (E–F) display their build labels.

| Batch | n | Mean first speech | Median | Range | Mean longest gap | Gap >0.3 s |
|---|---:|---:|---:|---:|---:|---:|
| A: Video off, voice on | 4 | 4.89 s | 5.04 s | 3.69–5.80 s | 0.44 s | 1/4 |
| B: Video on | 5 | 7.02 s | 5.64 s | 4.86–13.41 s | 0.01 s | 0/5 |
| C: Early voice | 6 | 4.78 s | 4.27 s | 2.93–9.58 s | 1.16 s | 3/6 |
| D: Late pre-0.6.9 | 7 | 5.02 s | 4.79 s | 3.50–8.75 s | 0.95 s | 4/7 |
| E: 0.6.9 | 6 | 5.74 s | 5.62 s | 3.64–8.81 s | 0.01 s | 0/6 |
| F: 0.6.10 | 7 | 5.78 s | 5.85 s | 3.81–8.35 s | 0.01 s* | 0/7* |

### Median per-stage latency

| Batch | Transcription | Model first token | First voice synthesis |
|---|---:|---:|---:|
| A | 1.45 s | 0.31 s | 1.75 s |
| B | 1.58 s | 0.59 s | 1.85 s |
| C | 1.48 s | 0.34 s | 1.43 s |
| D | 1.49 s | 0.33 s | 1.86 s |
| E | 1.46 s | 0.26 s | 1.70 s |
| F | 1.51 s | 0.41 s | 1.58 s |

*One F turn was still playing; its gap is provisional. One C observation shows a transitional status despite displaying speech completion. All 12 completed adaptive-build turns had a measured 0.01 s longest gap. This is a playback metric, not a measure of every acoustic pause or naturalness. Differences in prompts, video state, cache, warm-up, and response lengths preclude causal comparison.*

The fastest early reply began at 2.93 s but had a 2.31 s interruption. The worst gap in C was 3.33 s. Batch B already had smooth measured gaps, but its 13.41 s onset outlier included 8.82 s model delay. This does not establish a video penalty. Mean onset was 4.89 s initially and 5.78 s in the final group, with no demonstrated improvement in overall startup. Relative to D, the verified adaptive builds consistently maintained smooth audio. Mean onset increased by 0.04 s between E and F (rounded); no meaningful improvement is established.

```mermaid
flowchart LR
    A["Whisper: transcription"] --> B["Qwen3-VL-4B-Instruct: streaming text"]
    B --> C["Completed sentence"]
    C --> D["Kokoro: synthesize WAV"]
    D --> E["Adaptive audio queue"]
    E --> F["Playback + Ulu animation"]
    B --> G["Live transcript"]
```

## Sentence logic and timing

0.6.9 introduced complete-sentence segmentation, exact short-phrase voice caching (up to 32 entries), and adaptive playback buffering. The predictor uses estimated time until the next clip, decoded audio duration, a 0.45 s safety margin, and a nominal four-second cap on initial extra hold. Immediate ON bypasses the initial hold. Rendering future sentences is independent of playback; the next sentence can be synthesized while the current one is spoken.

0.6.10 preserved that scheduler, requested meaningful opening sentences of about 6–10 words (soft guidance), improved prompt grounding, added separate cosmology routing, and made more room for transcript display.

Example: in 0.6.9, a cached identity opening began at 3.64 s (0.06 s synthesis, 0.91 s buffer). An opening of “Not quite.” on a cosmology question produced only 0.84 s of audio, requiring a 4.07 s measured initial buffer and 8.81 s total onset. The lesson: sentence duration and downstream generation rate jointly determine startup delay.

## Intelligence and observed failures

This experiment tested an integrated architecture rather than distinct language models head-to-head.

| Subsystem | Role | Observation |
|---|---|---|
| Whisper local base.en | Perception / ASR | Mean 1.48–1.50 s transcription in adaptive cohorts. Errors include Ulu/Lulu and “Men were you born?” |
| Qwen3-VL-4B-Instruct (local llama-server) | Reasoning and language | Median first token 0.26 s in 0.6.9, 0.41 s in 0.6.10; spikes to 2.66 s. |
| Kokoro ONNX, Bella | Spoken expression | Uncached 0.6.9 first synthesis ranged 0.88–3.02 s; a cached clip took 0.06 s. |
| Swift queue and video | Embodiment and coordination | Very low measured inter-clip gaps; no independent lip-sync or prosody evaluation. |

- A birth-question response in 0.6.10 degenerated into repeated “Not a thing”: 73 words, 25 audio segments, 3.81 s onset and 27.24 s completion. This is a model-generation failure, potentially compounded by erroneous transcription; fast first speech is not equivalent to good dialogue.
- The cosmology response dismissed a historical hypothesis too categorically and incorrectly triggered Materials context. 0.6.10 introduces separate cosmology context; its effect on intellectual nuance was not retested in the screenshots.
- Character identity and scientific grounding remain important, but the voice architecture should not be repeatedly modified to compensate for language-model defects.

## Diagnostic: where the remaining latency comes from

For 0.6.10 (n=7), mean onset is **5.78 s**, median 5.85 s, p90 7.65 s (small-sample interpolation); three of seven turns exceed 6 s. The following mean stage costs nearly sum to observed onset.

| Stage | Current mean | Proposed engineering budget |
|---|---:|---:|
| Whisper transcription | 1.50 s | 0.90 s |
| Qwen first token | 1.06 s | 0.50 s |
| First sentence generation | 1.22 s | 0.75 s |
| Kokoro first synthesis | 1.73 s | 1.00 s |
| Adaptive startup buffer | 0.23 s | 0.30 s |
| Sum | 5.74 s | 3.45 s |

The difference between stage sum and observed total reflects rounding and other overhead. These targets are planning budgets, not measured gains. ASR and synthesis account for roughly 56% of current onset; the buffer is only 4%. Do not remove the buffer to optimize latency. The model's first-token median is 0.41 s but its mean is 1.06 s and its max is 2.66 s; investigate warm-up, context, routing, and device contention rather than assuming a cause. The longer opening sentence can preserve continuity but also delays synthesis.

### Continuity, explicit pass rate

| Batch | Turns with longest gap <=0.30 s |
|---|---:|
| A | 3/4 (75%) |
| B | 5/5 (100%) |
| C | 3/6 (50%) |
| D | 3/7 (43%) |
| E | 6/6 (100%) |
| F | 6/6 (100%, excludes unfinished F6) |

Mean longest gap decreased from 0.95 s in D to 0.01 s in E/F (about 99% lower, observationally). Batch B also had smooth measured gaps. This is not average gap length across all clips or a true continuity percentage; only the maximum gap per turn is known. Log every underrun start/end, total underrun duration, count per minute and playback-window duration. Compute interruption burden as total unintended gap time divided by playback window; distinguish natural punctuation pauses from queue starvation. Record audio real-time factor (synthesis duration / rendered audio duration) and model decode tokens/s.

### Separate historical computation benchmark

Earlier project notes report 8.14 tokens/s on the 7B CPU baseline, 40–55 tokens/s in Vulkan synthetic benchmarks, and around 39 tokens/s in real chat on the Intel/AMD Mac. These reported figures do not originate from the 35 timing panels, and configurations and raw logs are incomplete. They cannot establish a controlled speedup or the throughput of the final 4B model. Measure throughput independently from end-to-end voice latency.

## Prioritized development roadmap

| Priority | What to change | Acceptance target (proposed) |
|---|---|---|
| P0 Repetition | Replay the correctly typed birth question to isolate ASR, then add a conservative repeated-sentence / n-gram detector, separate short and research token limits, stop upstream generation and cancel pending duplicate clips safely. Log triggers and test legitimate repetition. | Zero runaway loops in stress set, no truncated valid answers. |
| P1 Model | Freeze voice stack and persona. Compare previously tested Qwen2.5-7B-Instruct (verify exact build/quantization) and a different compatible model family vs Qwen3-VL-4B-Instruct. Use identical typed prompts; log TTFT, decode rate, context, accuracy and repetition. Vision tests separate. | Median TTFT <=0.5 s, p90 <=1.0 s; no quality regression. |
| P2 ASR | Test endpointing, warm recognizer, optimized execution or faster model. Use recorded quiet and noisy inputs; vocabulary bias or reviewed corrections if supported. | Median <=1.0 s, p90 <=1.5 s, >=95% correct Ulu mentions. |
| P3 TTS | Separate cache hits and misses; warm worker/profile phonemization, inference and file overhead; compare alternate inference configurations or TTS model on identical sentences; preserve prosody. | Median uncached first synth <=1.0 s, p90 <=1.5 s; no audible regression. |
| P4 Scheduler | Keep whole sentences; vary opening length and safety margin only after other improvements; evaluate audible prosody and underruns. | Median first speech <=3.5 s, p90 <=5.0 s; >=95% of completed turns with max gap <=0.30 s. |

P0 can be added as a safety layer before the model benchmark; preserve a baseline with and without it. Targets are proposed, not guarantees. No application changes were made.

## Next experiment: four controlled blocks

1. **Intelligence and compute.** Compare at least two candidates vs current Qwen model. Use 12 fixed typed prompts covering greetings, identity, geology, quartz/chips, astrolabe, cosmology, ambiguous language, follow-up, and longer reasoning, with three repeats per question/model (36 turns), separate cold/warm runs. Vision separately if supported.
2. **Voice integration.** Same prompt set with saved audio recordings, voice, video and hardware; compare typed vs spoken input. Change ASR or TTS one at a time; control cache state and background workload.
3. **Continuity and embodiment.** Use winning models and settings to vary startup safety margin and opening-sentence policy. Record every underrun, deliberate punctuation pause and audio duration; add video-on/off A/B runs with identical prompts. Evaluate lip-sync/animation transitions separately.
4. **Character and research intelligence.** Build a small sourced research corpus (Cherokee cosmology, quartz and chip fabrication). Test topic routing with and without context (in particular cosmology vs materials). Score accuracy, evidence/uncertainty, nuance, relevance, persona and naturalness 1–5, blind the rater where practical; separately count hallucinations, ASR errors and repetition.

Release gate: median onset <=3.5 s, p90 <=5.0 s, >=95% of completed turns with max gap <=0.30 s, median first token <=0.5 s, zero runaway repetition in the stress set, human-rated accuracy/persona >=4/5. These are provisional. Freeze 0.6.10 as the reference; do not promote a candidate merely because it speaks sooner if continuity or answer quality fails.

## Provenance

- User-provided timing screenshots dated 17 December 2026, 35 distinct panels across the six screenshot batches, in submission order. Duplicates excluded. Missing values are blank; the four earlier batch build numbers are not verified.
- 0.6.9: [d5ee324](https://github.com/metekutlu07/ulu/commit/d5ee324c8e972928b8720b9a84537e05955820b1)
- 0.6.10: [0943195](https://github.com/metekutlu07/ulu/commit/0943195f6bddd15181abf765773009a5ea9f2f64)
- Source branch: `fix/ulu-0.6-fluid-conversation`. No application changes were made for this report.
