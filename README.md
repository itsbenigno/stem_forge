# StemForge

A native macOS (SwiftUI + `AVAudioEngine`) audio source separation and multi-track stem remixing application built for **Apple Silicon**.

Load any **MP3, FLAC, WAV, M4A, AIFF, AAC, or OGG** file, isolate stems using state-of-the-art open-source models (**BS-RoFormer-SW**, **BS-RoFormer 1297**, **Meta HTDemucs 6s**, and **UVR-MDX-NET Inst HQ 3**), preview individual stems in real time, and export a custom mix containing only the instruments you want (e.g. *Vocals + Piano*, *Piano + Guitar*, *A Cappella*, or *Karaoke*).

---

## Features

- **State-of-the-Art Open-Source Separation (Apple Silicon MPS / ONNX)**
  Choose from clear `Fast`, `Best Quality`, and `Studio (A/B Compare)` modes directly in the sidebar, with **live per-model progress bars** during download and chunk-by-chunk inference:
  - **6 Stems (`Vocals`, `Drums`, `Bass`, `Guitar`, `Piano`, `Other`)**
    1. **6 Stems — Fast** — Powered by **Meta HTDemucs 6s** (`htdemucs_6s`) for quick previews on Apple Silicon.
    2. **6 Stems — Best Quality** *(Default)* — Powered by **BS-RoFormer-SW** (`BS-Roformer-SW.ckpt`), the open-source SOTA 6-stem Band-Split RoPE Transformer with crisp `Guitar` and `Piano` separation.
    3. **6 Stems — Studio (A/B Compare)** — Runs **BS-RoFormer-SW**, **BS-RoFormer 1297**, and **Meta HTDemucs 6s** as pure, unblended outputs so you can live-switch and pick the cleanest model per stem during playback.
  - **2 Stems (`Vocals` + `Instrumental`)**
    4. **2 Stems — Fast** — Powered by **UVR-MDX-NET Inst HQ 3** (`UVR-MDX-NET-Inst_HQ_3.onnx`) for the fastest 2-stem split.
    5. **2 Stems — Best Quality** — Powered by **BS-RoFormer 1297** (`model_bs_roformer_ep_317_sdr_12.9755.ckpt`, SDR 12.98 dB) for studio-grade A Cappella and Karaoke splits.
    6. **2 Stems — Studio (A/B Compare)** — Runs **BS-RoFormer 1297** and **UVR-MDX-NET Inst HQ 3** side-by-side as pure outputs for live A/B comparison.
- **Native macOS Multi-Track Mixer**
  - Sample-accurate synchronized playback via `AVAudioEngine`.
  - Per-stem **Include/Exclude** checkboxes, **Mute (`M`)**, **Solo (`S`)**, **Volume** (with dB readout), **Pan (`L`/`R`)**, live VU peak meters, and interactive click-and-drag waveforms.
  - **Live Per-Stem Model Switching & A/B Comparison** — In ensemble modes, hot-swap the AI model source per stem (or across all stems at once) during playback without stopping or losing sync.
  - One-click **Quick Mix Presets** (*All Stems*, *Vocals + Piano*, *Piano + Guitar*, *A Cappella*, *Karaoke*, *Rhythm Section*).
  - **Session History** in the sidebar with track duration, model info, and right-click context actions (*Reveal in Finder*, *Delete Session*).
- **Offline Mix & Stem Export**
  - Recreate and export your custom stem selection (preserving volume and pan) to **FLAC (Lossless)**, **WAV (24-bit PCM)**, **MP3 (320 kbps)**, or **M4A (AAC 256 kbps)**.
  - Export all isolated stems individually as **24-bit WAV** files to a folder.

---

## Requirements

- **macOS 14.0+** on **Apple Silicon** (M1 / M2 / M3 / M4)
- **Python 3.10–3.13** (`brew install python@3.13` or from [python.org](https://www.python.org/downloads/))
- **Swift 6 / Xcode Command Line Tools** *(only required when building from source)*

---

## Installation (DMG)

1. Open `StemForge-1.0.0-arm64.dmg` and drag **StemForge.app** into **Applications**.
2. Launch **StemForge**. On first launch, the app automatically creates an isolated Python virtual environment in `~/Library/Application Support/StemForge/.venv` and installs all required dependencies (`PyTorch`, `Demucs`, `audio-separator`, `onnxruntime`, and a bundled `FFmpeg` binary via `imageio-ffmpeg` — no Homebrew needed).

> **Note:** Model weights are not bundled in the app or repository. On first separation run, the selected models are downloaded automatically and cached in `~/Library/Application Support/StemForge/Models`.

---

## Build from Source

1. **Build the macOS `.app` bundle** (bundles the separation engine and `requirements.txt` inside `StemForge.app`):

```bash
chmod +x build_app.sh
./build_app.sh
```

2. **Launch the app:**

```bash
open StemForge.app
```

3. **(Optional) Create the distributable `.dmg` installer:**

```bash
chmod +x build_dmg.sh
./build_dmg.sh
```

> **Developer Tip:** If you prefer to use a local `.venv` inside the repository folder (`python3 -m venv .venv && .venv/bin/pip install -r requirements.txt`), StemForge will detect and use it automatically. Otherwise, it manages its own `.venv` under `~/Library/Application Support/StemForge/.venv`.

---

## License & Third-Party Credits

This project is licensed under the **MIT License** — Copyright (c) 2026 **Benigno Ansanelli**. See [LICENSE](LICENSE) for details.

### Open-Source Models & Libraries Used
- **BS-RoFormer-SW (`BS-Roformer-SW.ckpt`)** — Architecture MIT; community 6-stem checkpoint downloaded on demand
- **BS-RoFormer 1297 (`model_bs_roformer_ep_317_sdr_12.9755.ckpt`)** — Architecture MIT; community 2-stem vocal checkpoint downloaded on demand
- **Meta HTDemucs (`htdemucs_6s`)** — MIT License
- **Ultimate Vocal Remover (`UVR-MDX-NET-Inst_HQ_3`)** — MIT-compatible attribution to UVR / Anjok07
- **audio-separator** — MIT License
