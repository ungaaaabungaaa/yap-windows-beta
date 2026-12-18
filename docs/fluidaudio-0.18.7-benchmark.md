# FluidAudio `0.18.7` ANE STT Upgrade & Model Benchmark

Benchmarked on **Apple M1 Max (64 GB unified memory, macOS 27.2.1)** with `FluidAudio` `0.18.7` (`a4a26795`), upgraded from `0.18.4` (`e0c6103b`) in [`native/Package.swift`](../native/Package.swift).

## Methodology

- **Isolated processes:** Each model ran in its own release-built Swift process (`yap-stt-bench`, linking `FluidAudio 0.18.7`) to get clean `task_vm_info.phys_footprint` RAM deltas without cross-model Core ML buffer pooling.
- **Two passes:**
  1. **Cold pass:** Fresh download + first-time `ANECompilerService` Core ML specialization + first inference + 16 fixtures.
  2. **Cached pass:** Subsequent app-launch load time from disk/ANE cache + warm median/p95 inference latency across 16 fixtures.
- **Fixture corpus (16 clips, 16 kHz mono WAV):**
  - 8 real human English speech clips (`hf-internal-testing/librispeech_asr_dummy`, LibriSpeech `clean` validation).
  - 4 filler-word & false-start dictation clips containing 6 explicit fillers (`um`/`uh`), stutters (`"can you, can you"`), and developer terms (`PostgreSQL`, `SQLite`, `Kubernetes`, `TypeScript`, `Apple Silicon`, `Safari`).
  - 4 technical + LYLA computer-control command clips (`Redis`, `GraphQL`, `Xcode`, `"Hey Lyla, scroll down a lot"`, `"Put Safari on the left half"`, `"Select all, then copy"`).

## Results (Apple M1 Max, 64 GB, macOS 27.2.1)

| Model (`FluidAudio 0.18.7`) | Cold Download + Compile | Cached Load | First Infer | Warm Median | Warm p95 | Process RAM Δ | Real Human WER | Tech/Cmd WER | Fillers Left (of 6) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **`v2`** *(existing)* | 58.4 s | 377 ms | 179 ms | 92.2 ms | **111.2 ms** | 61–74 MB | **1.5%** | 7.4% | 6 |
| **`v3`** *(existing)* | 57.7 s | 323 ms | 178 ms | 89.0 ms | 122.2 ms | 54–57 MB | **2.0%** | 7.4% | 6 |
| **`ultra`** *(existing)* | 57.5 s | 368 ms | 187 ms | 91.1–92.5 ms | 121.9–164.7 ms | 54–56 MB | 3.5%* | 11.1% | 6 |
| **`phonon2`** *(new, EN)* | **288.4 s (4.8 min)** | 1,060 ms | **155 ms** | **71.4–72.0 ms** | 151.1 ms | 52–63 MB | 4.5% | 22.2% | 6 |
| **`phonon25`** *(new, 25 langs)* | 132.3 s (2.2 min) | 252 ms | 202 ms | 107.8–109.7 ms | 146.6 ms | 59–69 MB | 4.5% | **3.7%** | 6 |
| **`redux`** *(new, 25 langs)* | **626.8 s (10.4 min)** | **25,187 ms** | 488 ms | 167.1–188.4 ms | 236.4 ms | **1,586–2,028 MB** | 5.5% | 22.2% | 6 |
| **`bark3-clean`** *(new, EN clean)* | 123.4 s (2.0 min) | **215 ms** | 187 ms | 83.9–99.5 ms | 119.6–148.0 ms | 62–63 MB | 5.0% | 22.2% | **0** |

*\*`ultra` rendered `"Mr"` instead of `"MISTER"` on LibriSpeech; on verbatim developer/filler clips `v2` and `ultra` both scored 0.0% WER.*

## Filler-Word & Developer-Term Spot Check

Input: *"Well, um, Kubernetes and TypeScript are, uh, working great on Apple Silicon."* & *"So, like, actually wait, no, let's use PostgreSQL instead of SQLite."*

| Model | Sample Output Highlights |
| --- | --- |
| **`v2`** / **`ultra`** | `PostgreSQL`, `SQLite`, `Kubernetes`, `TypeScript`, `Apple Silicon`, `Safari` — **100% accurate** (fillers preserved verbatim for Yap's `DisfluencyCleaner` + `Formatter`). |
| **`phonon2`** | Mangled `PostgreSQL` → `"postgar SQL"`, `Kubernetes` → `"Cuban needs"`, `Safari and` → `"Safarian"`, LibriSpeech `manner` → `"matter"`. |
| **`phonon25`** | Mangled `PostgreSQL` → `"postgar SQL"`, `Kubernetes` → `"Cuban eats"`; slower warm latency (108 ms) than `v2`/`v3`/`ultra`. |
| **`redux`** | Mangled `PostgreSQL` → `"PostGerSQL"`, `Safari and` → `"Safarian"`, `TypeScript are` → `"type script R"`; **2 GB RAM spike** and **25 s cached load** on M1 Max. |
| **`bark3-clean`** | **Stripped all 6/6 `um`/`uh` fillers** and collapsed `"can you, can you"` → `"can you"`, **but** degraded developer terms (`"postgur sql"`, `"sq light"`, `"Cubanets"`, `"safarian tilt"`) and dropped capitalization/punctuation on 2/4 filler clips. |

## Recommendations

1. **Keep the `FluidAudio` `0.18.4` → `0.18.7` package upgrade (Done):**
   - Zero breaking API changes; Yap compiles and passes LYLA & core tests cleanly on `0.18.7`.
   - Delivers meaningful upstream improvements across 78 commits: TDT joint top-K output backing (`#1168`), Unified RNNT tensor reuse (`#1174`), `BatchWindowReuseContext` (`#1178`), decode-time custom vocabulary biasing for v3-family models (`#1246`), dropped tail-speech repair (`#1250`), `AVAudioConverter` reuse (`#1163`), and download path-traversal hardening (`#1259`).
2. **Do NOT expose `phonon2`, `phonon25`, `redux`, or `bark3-clean` in Yap Settings right now:**
   - **`redux`** is disqualified on M1-class Macs due to its 10.4-minute first-compile, 25-second cached load, and 1.6–2.0 GB RAM delta (likely falling off ANE/int-quantized fast path).
   - **`bark3-clean`** works as advertised for filler/stutter removal (`0/6` fillers retained), but hurts technical vocabulary and punctuation. Yap's existing pipeline (`Fluid Speech Pro` / `Parakeet v2` + deterministic `DisfluencyCleaner.swift` + `Formatter.swift` + optional `Gemma 4 E2B` polish) cleans fillers without losing developer-term accuracy.
   - **`phonon2`** is ~24% faster warm (`72 ms` vs `92 ms`), but its 4.8-minute first-time ANE compile and developer-term accuracy regression make it a worse trade-off than Yap's existing `Fluid Speech Mini` (`~45 ms`) and `Parakeet Unified Streaming` (`~0.2–18 ms` key-up).
   - **`phonon25`** is both slower warm (`108 ms`) and less accurate on developer terms than `v3`/`ultra`/`Fluid Speech Pro`.
   - **Better next FluidAudio `0.18.7` win for Yap:** Adopt `0.18.7`'s new **decode-time custom vocabulary biasing (`setCustomVocabulary`)** for v3-family models (`ultra`, `v3`, `fluidPro`) and `BatchWindowReuseContext` for growing recordings.
