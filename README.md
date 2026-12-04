# StemForge

A native macOS (SwiftUI + `AVAudioEngine`) audio source separation and multi-track stem remixing application built for **Apple Silicon**.

Load any **MP3, FLAC, WAV, M4A, AIFF, AAC, or OGG** file, isolate stems using state-of-the-art open-source models (or a **Best-of-3 Ensemble**), preview individual stems in real time, and export a custom mix containing only the instruments you want (e.g. *Vocals + Piano*, *Piano + Guitar*, *A Cappella*, or *Karaoke*).

---

## Features

- **Multi-Model & Ensemble Separation (Apple Silicon MPS / CoreML)**
  Switch between individual models or ensembles directly from the sidebar:
  1. **Best-of-3 Ensemble (6 Stems)** — Combines **BS-RoFormer**, **UVR-MDX-NET-Inst_HQ_3**, and **Meta HTDemucs 6s**, using STFT bleed masking to clean vocal bleed from `Drums`, `Bass`, `Guitar`, `Piano`, and `Other`.
  2. **Fast Ensemble (HTDemucs 6s + MDX-Net)** — Fast 6-stem separation with MDX-Net vocal/instrumental bleed reduction.
  3. **HTDemucs 6-Stem Only** — Meta's 6-stem model (`Vocals`, `Drums`, `Bass`, `Guitar`, `Piano`, `Other`).
  4. **BS-RoFormer Only (2 Stems)** — SOTA `model_bs_roformer_ep_317_sdr_12.9755.ckpt` (`Vocals` + `Instrumental`).
  5. **MDX-Net Inst HQ 3 Only (2 Stems)** — Fast UVR ONNX separation (`Vocals` + `Instrumental`).
  6. **Vocals + Inst Pro (2 Stems)** — BS-RoFormer + MDX-Net ensemble.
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
- **Meta HTDemucs (`htdemucs_6s`)** — MIT License
- **audio-separator** — MIT License
- **Ultimate Vocal Remover (`UVR-MDX-NET-Inst_HQ_3`)** — MIT-compatible attribution to UVR / Anjok07
- **BS-RoFormer (`model_bs_roformer_ep_317_sdr_12.9755.ckpt`)** — Architecture MIT; community checkpoint downloaded on demand
