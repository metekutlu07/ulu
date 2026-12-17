# Ulu: Voice & intelligence experiment

**Thinking Rocks / Ulu Lab — 17 December 2026**  
Working reference: Ulu 0.6.10. This closes the latency optimization phase before testing a different language model.

## Results

20 distinct screenshot observations, manually transcribed; [raw measurements (CSV)](measurements.csv). The earlier UI is not version-labelled, so it is a separate observational cohort, not a confirmed release.

| Cohort | n | Mean first speech | Median | Range | Mean longest gap | Gap >0.3 s |
|---|---:|---:|---:|---:|---:|---:|
| Earlier UI | 7 | 5.02 s | 4.79 s | 3.50–8.75 s | 0.95 s | 4/7 |
| 0.6.9 | 6 | 5.74 s | 5.62 s | 3.64–8.81 s | 0.01 s | 0/6 |
| 0.6.10 | 7 | 5.78 s | 5.85 s | 3.81–8.35 s | 0.01 s* | 0/7* |

*One 0.6.10 turn was still playing; its gap is provisional. All 12 completed adaptive-build turns had a measured 0.01 s longest gap. This is a playback metric, not a measurement of every acoustic pause or naturalness. The prompts, cache state, warm-up, and response lengths vary, and the sample is small and not randomized. The results are descriptive rather than a causal or statistically significant comparison.*

Mean startup increased by 0.04 s from 0.6.9 to 0.6.10 (rounded); no meaningful improvement is established. Playback continuity improved strongly relative to the earlier UI screenshots.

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

## Next model experiment

Freeze 0.6.10 as the working reference, not a fully validated production release. Compare candidate language models using the same Whisper, Kokoro, voice, adaptive scheduler, video settings, prompt template, hardware and recording method. Repeat greetings, identity, location, astrolabe, photolithography, cosmology, ambiguous questions, follow-ups and long answers. Capture cold and warm runs separately; log model version, quantization and context length. Report median and p90 latency, underruns, repetition and transcription errors, and separately score factual accuracy, relevance, nuance, persona consistency and audible naturalness. Change one component at a time.

## Provenance

- User-provided timing screenshots dated 17 December 2026, 20 distinct panels selected from the last three screenshot cohorts. Duplicates excluded. Missing values are blank; earlier UI version is not verified. Prior unversioned exploratory screenshots were not included.
- 0.6.9: [d5ee324](https://github.com/metekutlu07/ulu/commit/d5ee324c8e972928b8720b9a84537e05955820b1)
- 0.6.10: [0943195](https://github.com/metekutlu07/ulu/commit/0943195f6bddd15181abf765773009a5ea9f2f64)
- Source branch: `fix/ulu-0.6-fluid-conversation`. No application changes were made for this report.
