#!/usr/bin/env python3
"""
StemForge — Apple Silicon Multi-Model Audio Source Separation Engine
Supports:
  - ensemble: BS-RoFormer + MDX-Net + HTDemucs 6s (Best-of-3, 6 stems)
  - fast_ensemble: MDX-Net + HTDemucs 6s (Fast 6 stems with bleed cleanup)
  - htdemucs: Meta HTDemucs 6s only (6 stems)
  - bs_roformer: BS-RoFormer only (2 stems: vocals + instrumental)
  - mdx_net: UVR-MDX-NET-Inst_HQ_3 only (2 stems: vocals + instrumental)
  - vocals_pro: BS-RoFormer + MDX-Net ensemble (2 stems: vocals + instrumental)
"""

from __future__ import annotations

import argparse
import contextlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

# Ensure MPS fallback is enabled for any PyTorch ops not yet native on Metal
os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")

import numpy as np
import soundfile as sf
import torch


def emit(event_type: str, **kwargs) -> None:
    """Emit a structured JSON line to stdout for the macOS app."""
    payload = {"type": event_type, **kwargs}
    print(json.dumps(payload, ensure_ascii=False), flush=True)


def detect_device() -> str:
    if torch.backends.mps.is_available():
        return "mps"
    return "cpu"


@contextlib.contextmanager
def tqdm_progress_bridge(stage_name: str, label: str, start_pct: float, end_pct: float):
    """
    Hook tqdm so chunk-by-chunk inference progress from demucs / audio-separator
    is streamed live as JSON progress events to the macOS UI.
    """
    import tqdm as tqdm_pkg
    import tqdm.std as tqdm_std

    orig_tqdm = tqdm_pkg.tqdm
    orig_std_tqdm = tqdm_std.tqdm

    class BridgeTqdm(orig_std_tqdm):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, **kwargs)
            self._last_emit = 0.0

        def update(self, n=1):
            res = super().update(n)
            now = time.monotonic()
            if self.total and self.total > 0 and (now - self._last_emit >= 0.4 or self.n >= self.total):
                self._last_emit = now
                frac = min(1.0, max(0.0, self.n / self.total))
                pct = start_pct + (end_pct - start_pct) * frac
                emit(
                    "progress",
                    stage=stage_name,
                    percent=round(pct, 4),
                    message=f"{label}: step {self.n}/{self.total}",
                )
            return res

    tqdm_pkg.tqdm = BridgeTqdm
    tqdm_std.tqdm = BridgeTqdm
    try:
        yield
    finally:
        tqdm_pkg.tqdm = orig_tqdm
        tqdm_std.tqdm = orig_std_tqdm


def resolve_ffmpeg() -> str:
    """Return a working ffmpeg binary, falling back to imageio-ffmpeg bundled binary."""
    system_ffmpeg = shutil.which("ffmpeg")
    if system_ffmpeg:
        return system_ffmpeg
    try:
        import imageio_ffmpeg
        return imageio_ffmpeg.get_ffmpeg_exe()
    except Exception:
        return "ffmpeg"


def convert_to_wav_44k(input_path: Path, output_wav: Path) -> Tuple[int, int]:
    """Decode any MP3/FLAC/M4A/WAV to 44.1kHz stereo float32 WAV using ffmpeg."""
    cmd = [
        resolve_ffmpeg(),
        "-y",
        "-i",
        str(input_path),
        "-ar",
        "44100",
        "-ac",
        "2",
        "-c:a",
        "pcm_f32le",
        str(output_wav),
    ]
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if proc.returncode != 0:
        raise RuntimeError(f"ffmpeg failed: {proc.stderr[-500:]}")
    info = sf.info(str(output_wav))
    return info.samplerate, info.frames


def load_audio_stereo(path: Path, target_len: Optional[int] = None) -> np.ndarray:
    """Load audio as float32 numpy array of shape (samples, 2)."""
    data, _ = sf.read(str(path), dtype="float32", always_2d=True)
    if data.shape[1] == 1:
        data = np.repeat(data, 2, axis=1)
    elif data.shape[1] > 2:
        data = data[:, :2]
    if target_len is not None:
        if data.shape[0] > target_len:
            data = data[:target_len, :]
        elif data.shape[0] < target_len:
            pad = np.zeros((target_len - data.shape[0], 2), dtype=np.float32)
            data = np.vstack([data, pad])
    return data


def compute_waveform_peaks(audio: np.ndarray, num_bins: int = 240) -> List[float]:
    """Compute normalized peak envelope (0..1) for fast SwiftUI waveform rendering."""
    mono = np.mean(np.abs(audio), axis=1)
    n = len(mono)
    if n == 0:
        return [0.0] * num_bins
    bin_size = max(1, n // num_bins)
    trimmed = mono[: bin_size * num_bins]
    if len(trimmed) < bin_size * num_bins:
        return [float(np.max(mono))] * num_bins
    peaks = trimmed.reshape(num_bins, bin_size).max(axis=1)
    max_val = float(np.max(peaks))
    if max_val > 1e-6:
        peaks = peaks / max_val
    return [round(float(x), 4) for x in peaks]


def soft_bleed_mask(
    stem: np.ndarray,
    inst_ref: np.ndarray,
    vocals_ref: np.ndarray,
    n_fft: int = 2048,
    hop_length: int = 512,
    strength: float = 0.85,
) -> np.ndarray:
    """
    Use STFT ratio masking against the cleaner instrumental/vocal reference
    to suppress residual vocal bleed in HTDemucs instrumental stems.
    """
    from scipy.signal import istft, stft

    out = np.zeros_like(stem, dtype=np.float32)
    eps = 1e-8
    for ch in range(stem.shape[1]):
        _, _, Z_stem = stft(stem[:, ch], nperseg=n_fft, noverlap=n_fft - hop_length)
        _, _, Z_inst = stft(inst_ref[:, ch], nperseg=n_fft, noverlap=n_fft - hop_length)
        _, _, Z_vox = stft(vocals_ref[:, ch], nperseg=n_fft, noverlap=n_fft - hop_length)

        mag_inst = np.abs(Z_inst)
        mag_vox = np.abs(Z_vox)
        inst_ratio = (mag_inst ** 2) / (mag_inst ** 2 + (mag_vox ** 2) * strength + eps)
        mask = np.clip(inst_ratio, 0.05, 1.0)
        Z_clean = Z_stem * mask
        _, rec = istft(Z_clean, nperseg=n_fft, noverlap=n_fft - hop_length)
        if len(rec) >= stem.shape[0]:
            out[:, ch] = rec[: stem.shape[0]]
        else:
            out[: len(rec), ch] = rec
    return out


def align_audio(a: np.ndarray, target_len: int) -> np.ndarray:
    if a.shape[0] > target_len:
        return a[:target_len, :]
    if a.shape[0] < target_len:
        return np.vstack([a, np.zeros((target_len - a.shape[0], 2), dtype=np.float32)])
    return a


def run_htdemucs_6s(
    orig_audio: np.ndarray,
    sr: int,
    device: str,
    start_pct: float,
    end_pct: float,
) -> Dict[str, np.ndarray]:
    """Run Meta HTDemucs 6-stem (vocals, drums, bass, guitar, piano, other)."""
    emit("progress", stage="htdemucs", percent=start_pct, message="Running HTDemucs 6-Stem on Apple Silicon…")
    import demucs.api

    separator = demucs.api.Separator(
        model="htdemucs_6s",
        device=device,
        shifts=1,
        overlap=0.25,
        progress=True,
    )
    wav_tensor = torch.from_numpy(orig_audio.T.copy())
    with tqdm_progress_bridge("htdemucs", "HTDemucs 6s", start_pct, end_pct):
        _, separated = separator.separate_tensor(wav_tensor, sr=sr)

    stems: Dict[str, np.ndarray] = {}
    for name, tensor in separated.items():
        arr = tensor.detach().cpu().numpy().T.astype(np.float32)
        stems[name] = arr
    emit("progress", stage="htdemucs", percent=end_pct, message="HTDemucs 6-Stem completed.")
    return stems


def run_audio_separator_model(
    wav_path: Path,
    model_filename: str,
    model_dir: Path,
    out_dir: Path,
    stage_name: str,
    start_pct: float,
    end_pct: float,
    label: str,
    use_autocast: bool = True,
) -> Tuple[np.ndarray, np.ndarray]:
    """Run a 2-stem model (Vocals + Instrumental) via audio-separator."""
    from audio_separator.separator import Separator

    emit("progress", stage=stage_name, percent=start_pct, message=f"Loading {label}…")
    out_dir.mkdir(parents=True, exist_ok=True)
    model_dir.mkdir(parents=True, exist_ok=True)

    separator = Separator(
        log_level=30,
        model_file_dir=str(model_dir),
        output_dir=str(out_dir),
        output_format="WAV",
        normalization_threshold=0.95,
        use_autocast=use_autocast,
        mdxc_params={
            "segment_size": 256,
            "overlap": 2,
            "batch_size": 2,
            "override_model_segment_size": False,
        },
        mdx_params={
            "hop_length": 1024,
            "segment_size": 256,
            "overlap": 0.25,
            "batch_size": 2,
            "enable_denoise": False,
        },
    )
    separator.load_model(model_filename=model_filename)
    emit("progress", stage=stage_name, percent=start_pct + 0.02, message=f"Running {label}…")

    with tqdm_progress_bridge(stage_name, label, start_pct + 0.02, end_pct):
        output_files = separator.separate(str(wav_path))

    vocals_path: Optional[Path] = None
    inst_path: Optional[Path] = None
    for f in output_files:
        p = Path(f)
        if not p.is_absolute():
            p = out_dir / p
        lower = p.name.lower()
        if "vocal" in lower:
            vocals_path = p
        elif "instrumental" in lower or "no_vocals" in lower or "inst" in lower:
            inst_path = p

    if vocals_path is None or inst_path is None:
        raise RuntimeError(f"{label} did not produce Vocals/Instrumental: {output_files}")

    vocals = load_audio_stereo(vocals_path)
    inst = load_audio_stereo(inst_path, target_len=vocals.shape[0])
    emit("progress", stage=stage_name, percent=end_pct, message=f"{label} completed.")
    return vocals, inst


def main() -> int:
    parser = argparse.ArgumentParser(description="StemForge Apple Silicon Audio Separator")
    parser.add_argument("--input", required=True, help="Input audio file (mp3, flac, wav, m4a)")
    parser.add_argument("--output-dir", required=True, help="Directory for output stems")
    parser.add_argument(
        "--mode",
        choices=["ensemble", "fast_ensemble", "htdemucs", "bs_roformer", "mdx_net", "vocals_pro"],
        default="ensemble",
        help="Separation mode / model selection",
    )
    parser.add_argument(
        "--model-cache",
        default=str(Path.home() / "Library" / "Application Support" / "StemForge" / "Models"),
        help="Directory to cache downloaded model weights",
    )
    args = parser.parse_args()

    input_path = Path(args.input).expanduser().resolve()
    output_dir = Path(args.output_dir).expanduser().resolve()
    model_cache = Path(args.model_cache).expanduser().resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    model_cache.mkdir(parents=True, exist_ok=True)

    device = detect_device()
    emit("info", device=device, mode=args.mode, input=str(input_path))

    with tempfile.TemporaryDirectory(prefix="stemforge_") as tmp:
        tmp_dir = Path(tmp)
        wav_44k = tmp_dir / "input_44k.wav"

        emit("progress", stage="decode", percent=0.02, message="Decoding audio to 44.1 kHz stereo…")
        sr, _ = convert_to_wav_44k(input_path, wav_44k)
        orig_audio = load_audio_stereo(wav_44k)
        target_len = orig_audio.shape[0]

        sf.write(str(output_dir / "original.wav"), orig_audio, sr, subtype="PCM_24")

        final_stems: Dict[str, np.ndarray] = {}
        models_used: List[str] = []

        if args.mode == "htdemucs":
            demucs_stems = run_htdemucs_6s(orig_audio, sr, device, 0.05, 0.94)
            models_used = ["HTDemucs 6s (Meta)"]
            for k, v in demucs_stems.items():
                final_stems[k] = align_audio(v, target_len)

        elif args.mode == "bs_roformer":
            bs_vox, bs_inst = run_audio_separator_model(
                wav_44k,
                "model_bs_roformer_ep_317_sdr_12.9755.ckpt",
                model_cache,
                tmp_dir / "bs_roformer",
                "bs_roformer",
                0.05,
                0.94,
                "BS-RoFormer (SDR 12.97)",
                use_autocast=True,
            )
            models_used = ["BS-RoFormer (SDR 12.97)"]
            final_stems["vocals"] = align_audio(bs_vox, target_len)
            final_stems["instrumental"] = align_audio(bs_inst, target_len)

        elif args.mode == "mdx_net":
            mdx_vox, mdx_inst = run_audio_separator_model(
                wav_44k,
                "UVR-MDX-NET-Inst_HQ_3.onnx",
                model_cache,
                tmp_dir / "mdx",
                "mdx",
                0.05,
                0.94,
                "UVR-MDX-NET Inst HQ 3",
                use_autocast=False,
            )
            models_used = ["UVR-MDX-NET-Inst_HQ_3"]
            final_stems["vocals"] = align_audio(mdx_vox, target_len)
            final_stems["instrumental"] = align_audio(mdx_inst, target_len)

        elif args.mode == "vocals_pro":
            bs_vox, bs_inst = run_audio_separator_model(
                wav_44k,
                "model_bs_roformer_ep_317_sdr_12.9755.ckpt",
                model_cache,
                tmp_dir / "bs_roformer",
                "bs_roformer",
                0.05,
                0.70,
                "BS-RoFormer (SDR 12.97)",
                use_autocast=True,
            )
            mdx_vox, mdx_inst = run_audio_separator_model(
                wav_44k,
                "UVR-MDX-NET-Inst_HQ_3.onnx",
                model_cache,
                tmp_dir / "mdx",
                "mdx",
                0.70,
                0.92,
                "UVR-MDX-NET Inst HQ 3",
                use_autocast=False,
            )
            models_used = ["BS-RoFormer (SDR 12.97)", "UVR-MDX-NET-Inst_HQ_3"]
            final_stems["vocals"] = 0.65 * align_audio(bs_vox, target_len) + 0.35 * align_audio(mdx_vox, target_len)
            final_stems["instrumental"] = 0.60 * align_audio(bs_inst, target_len) + 0.40 * align_audio(mdx_inst, target_len)

        elif args.mode == "fast_ensemble":
            demucs_stems = run_htdemucs_6s(orig_audio, sr, device, 0.05, 0.50)
            mdx_vox, mdx_inst = run_audio_separator_model(
                wav_44k,
                "UVR-MDX-NET-Inst_HQ_3.onnx",
                model_cache,
                tmp_dir / "mdx",
                "mdx",
                0.50,
                0.88,
                "UVR-MDX-NET Inst HQ 3",
                use_autocast=False,
            )
            models_used = ["HTDemucs 6s (Meta)", "UVR-MDX-NET-Inst_HQ_3"]
            emit("progress", stage="fusion", percent=0.90, message="Fusing ensemble & reducing vocal bleed…")
            d_vox = align_audio(demucs_stems["vocals"], target_len)
            m_vox = align_audio(mdx_vox, target_len)
            m_inst = align_audio(mdx_inst, target_len)
            ensemble_vocals = 0.70 * m_vox + 0.30 * d_vox
            final_stems["vocals"] = ensemble_vocals
            for inst_name in ["drums", "bass", "guitar", "piano", "other"]:
                raw_stem = align_audio(demucs_stems[inst_name], target_len)
                final_stems[inst_name] = soft_bleed_mask(raw_stem, m_inst, ensemble_vocals, strength=0.75)

        else:  # "ensemble" — Best of all 3 models!
            demucs_stems = run_htdemucs_6s(orig_audio, sr, device, 0.05, 0.25)
            bs_vox, bs_inst = run_audio_separator_model(
                wav_44k,
                "model_bs_roformer_ep_317_sdr_12.9755.ckpt",
                model_cache,
                tmp_dir / "bs_roformer",
                "bs_roformer",
                0.25,
                0.78,
                "BS-RoFormer (SDR 12.97)",
                use_autocast=True,
            )
            mdx_vox, mdx_inst = run_audio_separator_model(
                wav_44k,
                "UVR-MDX-NET-Inst_HQ_3.onnx",
                model_cache,
                tmp_dir / "mdx",
                "mdx",
                0.78,
                0.91,
                "UVR-MDX-NET Inst HQ 3",
                use_autocast=False,
            )
            models_used = [
                "BS-RoFormer (SDR 12.97)",
                "UVR-MDX-NET-Inst_HQ_3",
                "HTDemucs 6s (Meta)",
            ]
            emit("progress", stage="fusion", percent=0.92, message="Fusing Best-of-3 ensemble & reducing bleed…")

            d_vox = align_audio(demucs_stems["vocals"], target_len)
            bs_v = align_audio(bs_vox, target_len)
            mdx_v = align_audio(mdx_vox, target_len)
            bs_i = align_audio(bs_inst, target_len)
            mdx_i = align_audio(mdx_inst, target_len)

            ensemble_vocals = 0.55 * bs_v + 0.30 * mdx_v + 0.15 * d_vox
            ensemble_inst = 0.60 * bs_i + 0.40 * mdx_i
            final_stems["vocals"] = ensemble_vocals

            for inst_name in ["drums", "bass", "guitar", "piano", "other"]:
                raw_stem = align_audio(demucs_stems[inst_name], target_len)
                final_stems[inst_name] = soft_bleed_mask(raw_stem, ensemble_inst, ensemble_vocals, strength=0.80)

        emit("progress", stage="export", percent=0.96, message="Saving 24-bit WAV stems, model variants & waveforms…")

        # Optional per-model raw candidate variants so the user can pick any model per stem seamlessly
        candidate_variants: Dict[str, List[Tuple[str, str, np.ndarray]]] = {}
        if args.mode == "ensemble":
            candidate_variants["vocals"] = [
                ("ensemble", "Best-of-3 Ensemble", final_stems["vocals"]),
                ("bs_roformer", "BS-RoFormer (SDR 12.97)", bs_v),
                ("mdx_net", "UVR-MDX-NET Inst HQ 3", mdx_v),
                ("htdemucs", "HTDemucs 6s (Meta)", d_vox),
            ]
            for inst_name in ["drums", "bass", "guitar", "piano", "other"]:
                candidate_variants[inst_name] = [
                    ("ensemble", "HTDemucs 6s + Bleed Clean", final_stems[inst_name]),
                    ("htdemucs", "HTDemucs 6s (Raw)", align_audio(demucs_stems[inst_name], target_len)),
                ]
        elif args.mode == "fast_ensemble":
            candidate_variants["vocals"] = [
                ("ensemble", "Fast Ensemble (MDX + Demucs)", final_stems["vocals"]),
                ("mdx_net", "UVR-MDX-NET Inst HQ 3", m_vox),
                ("htdemucs", "HTDemucs 6s (Meta)", d_vox),
            ]
            for inst_name in ["drums", "bass", "guitar", "piano", "other"]:
                candidate_variants[inst_name] = [
                    ("ensemble", "HTDemucs 6s + Bleed Clean", final_stems[inst_name]),
                    ("htdemucs", "HTDemucs 6s (Raw)", align_audio(demucs_stems[inst_name], target_len)),
                ]
        elif args.mode == "vocals_pro":
            bs_v_al = align_audio(bs_vox, target_len)
            mdx_v_al = align_audio(mdx_vox, target_len)
            bs_i_al = align_audio(bs_inst, target_len)
            mdx_i_al = align_audio(mdx_inst, target_len)
            candidate_variants["vocals"] = [
                ("ensemble", "Vocals Pro Ensemble", final_stems["vocals"]),
                ("bs_roformer", "BS-RoFormer (SDR 12.97)", bs_v_al),
                ("mdx_net", "UVR-MDX-NET Inst HQ 3", mdx_v_al),
            ]
            candidate_variants["instrumental"] = [
                ("ensemble", "Instrumental Pro Ensemble", final_stems["instrumental"]),
                ("bs_roformer", "BS-RoFormer (SDR 12.97)", bs_i_al),
                ("mdx_net", "UVR-MDX-NET Inst HQ 3", mdx_i_al),
            ]

        sources_dir = output_dir / "sources"
        if candidate_variants:
            sources_dir.mkdir(parents=True, exist_ok=True)

        stem_metadata = []
        stem_order = ["vocals", "drums", "bass", "guitar", "piano", "other", "instrumental"]
        for name in stem_order:
            if name not in final_stems:
                continue
            arr = np.clip(final_stems[name], -1.0, 1.0).astype(np.float32)
            out_wav = output_dir / f"{name}.wav"
            sf.write(str(out_wav), arr, sr, subtype="PCM_24")
            peaks = compute_waveform_peaks(arr, num_bins=240)
            rms = float(np.sqrt(np.mean(arr ** 2)))

            variants_meta = []
            if name in candidate_variants:
                for idx, (var_id, var_label, var_arr) in enumerate(candidate_variants[name]):
                    if idx == 0:
                        variants_meta.append({
                            "id": var_id,
                            "label": var_label,
                            "filename": out_wav.name,
                            "peaks": peaks,
                        })
                    else:
                        v_clipped = np.clip(var_arr, -1.0, 1.0).astype(np.float32)
                        v_rel = f"sources/{name}_{var_id}.wav"
                        sf.write(str(output_dir / v_rel), v_clipped, sr, subtype="PCM_24")
                        variants_meta.append({
                            "id": var_id,
                            "label": var_label,
                            "filename": v_rel,
                            "peaks": compute_waveform_peaks(v_clipped, num_bins=240),
                        })
            else:
                default_label = models_used[0] if models_used else args.mode
                variants_meta.append({
                    "id": args.mode,
                    "label": default_label,
                    "filename": out_wav.name,
                    "peaks": peaks,
                })

            stem_metadata.append(
                {
                    "id": name,
                    "filename": out_wav.name,
                    "duration": round(target_len / sr, 3),
                    "sampleRate": sr,
                    "rms": round(rms, 5),
                    "peaks": peaks,
                    "variants": variants_meta,
                }
            )

        meta = {
            "sourceFile": input_path.name,
            "mode": args.mode,
            "device": device,
            "modelsUsed": models_used,
            "sampleRate": sr,
            "duration": round(target_len / sr, 3),
            "stems": stem_metadata,
        }
        (output_dir / "metadata.json").write_text(json.dumps(meta, indent=2), encoding="utf-8")

        emit("complete", percent=1.0, outputDir=str(output_dir), metadata=meta)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        emit("error", message=str(exc))
        sys.exit(1)
