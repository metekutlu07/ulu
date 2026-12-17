# Ulu: Voice & intelligence experiment

**Thinking Rocks / Ulu Lab — 17 December 2026**  
Working reference: Ulu 0.6.10. This closes the latency optimization phase before testing a different language model.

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

## Next model experiment

Freeze 0.6.10 as the working reference, not a fully validated production release. Compare candidate language models using the same Whisper, Kokoro, voice, adaptive scheduler, video settings, prompt template, hardware and recording method. Repeat greetings, identity, location, astrolabe, photolithography, cosmology, ambiguous questions, follow-ups and long answers. Capture cold and warm runs separately; log model version, quantization and context length. Report median and p90 latency, underruns, repetition and transcription errors, and separately score factual accuracy, relevance, nuance, persona consistency and audible naturalness. Change one component at a time.

## Provenance

- User-provided timing screenshots dated 17 December 2026, 35 distinct panels across the six screenshot batches, in submission order. Duplicates excluded. Missing values are blank; the four earlier batch build numbers are not verified.
- 0.6.9: [d5ee324](https://github.com/metekutlu07/ulu/commit/d5ee324c8e972928b8720b9a84537e05955820b1)
- 0.6.10: [0943195](https://github.com/metekutlu07/ulu/commit/0943195f6bddd15181abf765773009a5ea9f2f64)
- Source branch: `fix/ulu-0.6-fluid-conversation`. No application changes were made for this report.
