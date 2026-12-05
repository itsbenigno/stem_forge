#!/usr/bin/env python3
"""
StemForge — Apple Silicon Multi-Model Audio Source Separation Engine
Supports:
  - htdemucs: 6 Stems — Fast (Meta HTDemucs 6s)
  - bs_roformer_sw: 6 Stems — Best Quality (BS-RoFormer-SW)
  - studio_6s: 6 Stems — Studio A/B Compare (BS-RoFormer-SW + BS-RoFormer 1297 + Meta HTDemucs 6s, pure outputs)
  - mdx_net: 2 Stems — Fast (UVR-MDX-NET-Inst_HQ_3)
  - bs_roformer: 2 Stems — Best Quality (BS-RoFormer 1297, SDR 12.98 dB)
  - studio_2s: 2 Stems — Studio A/B Compare (BS-RoFormer 1297 + UVR-MDX-NET-Inst_HQ_3, pure outputs)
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
import threading
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

# Ensure MPS fallback is enabled for any PyTorch ops not yet native on Metal
os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")

import numpy as np
import soundfile as sf
import torch
import tqdm.std as _tqdm_std


def emit(event_type: str, **kwargs) -> None:
    """Emit a structured JSON line to stdout for the macOS app."""
    payload = {"type": event_type, **kwargs}
    print(json.dumps(payload, ensure_ascii=False), flush=True)


# ---------------------------------------------------------------------------
# Global tqdm progress bridge (patches tqdm.std.tqdm class methods directly
# so even modules that execute `from tqdm import tqdm` at import time report
# live chunk-by-chunk progress, and even when stderr is a non-TTY pipe).
# ---------------------------------------------------------------------------


class _NullWriter:
    def write(self, _s: str) -> int:
        return 0

    def flush(self) -> None:
        pass

    def isatty(self) -> bool:
        return False


_null_writer = _NullWriter()
_progress_lock = threading.Lock()
_active_progress_ctx: Optional[Dict[str, Any]] = None

_orig_tqdm_init = _tqdm_std.tqdm.__init__
_orig_tqdm_update = _tqdm_std.tqdm.update


def _format_bytes(num_bytes: float) -> str:
    if num_bytes >= 1024 * 1024 * 1024:
        return f"{num_bytes / (1024 ** 3):.2f} GB"
    if num_bytes >= 1024 * 1024:
        return f"{num_bytes / (1024 ** 2):.1f} MB"
    if num_bytes >= 1024:
        return f"{num_bytes / 1024:.0f} KB"
    return f"{int(num_bytes)} B"


def _patched_tqdm_init(self, *args, **kwargs):
    with _progress_lock:
        ctx = _active_progress_ctx
    if ctx is not None:
        # Force enabled so tqdm.__iter__ always calls update(), and redirect output away from stderr
        kwargs["disable"] = False
        kwargs["file"] = _null_writer
    _orig_tqdm_init(self, *args, **kwargs)
    self._sf_last_emit = 0.0
    self._sf_unit = kwargs.get("unit", "it")


def _patched_tqdm_update(self, n=1):
    res = _orig_tqdm_update(self, n)
    with _progress_lock:
        ctx = _active_progress_ctx
    if ctx is None or not self.total or self.total <= 0:
        return res

    now = time.monotonic()
    last = getattr(self, "_sf_last_emit", 0.0)
    if now - last < 0.15 and self.n < self.total:
        return res

    self._sf_last_emit = now
    frac = min(1.0, max(0.0, float(self.n) / float(self.total)))
    pct = ctx["start_pct"] + (ctx["end_pct"] - ctx["start_pct"]) * frac
    stage_pct = ctx["stage_start"] + (ctx["stage_end"] - ctx["stage_start"]) * frac

    label = ctx["label"]
    phase = ctx["phase"]
    unit = getattr(self, "_sf_unit", "it")

    if phase == "download":
        if unit in ("B", "iB") or self.total > 500_000:
            msg = f"Downloading {label}: {_format_bytes(self.n)} / {_format_bytes(self.total)} ({int(frac * 100)}%)"
        else:
            msg = f"Downloading {label}… {int(frac * 100)}%"
    else:
        msg = f"Inferring {label}: step {int(self.n)}/{int(self.total)} ({int(frac * 100)}%)"

    emit(
        "progress",
        stage=ctx["stage"],
        percent=round(pct, 4),
        stagePercent=round(stage_pct, 4),
        message=msg,
    )
    return res


_tqdm_std.tqdm.__init__ = _patched_tqdm_init
_tqdm_std.tqdm.update = _patched_tqdm_update


@contextlib.contextmanager
def progress_bridge(
    stage_name: str,
    label: str,
    start_pct: float,
    end_pct: float,
    stage_start: float = 0.0,
    stage_end: float = 1.0,
    phase: str = "inference",
):
    """Route all tqdm updates within this block to live JSON progress events."""
    global _active_progress_ctx
    with _progress_lock:
        prev = _active_progress_ctx
        _active_progress_ctx = {
            "stage": stage_name,
            "label": label,
            "start_pct": start_pct,
            "end_pct": end_pct,
            "stage_start": stage_start,
            "stage_end": stage_end,
            "phase": phase,
        }
    try:
        yield
    finally:
        with _progress_lock:
            _active_progress_ctx = prev


def detect_device() -> str:
    if torch.backends.mps.is_available():
        return "mps"
    return "cpu"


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
    load_end = start_pct + (end_pct - start_pct) * 0.08
    emit(
        "progress",
        stage="htdemucs",
        percent=round(start_pct, 4),
        stagePercent=0.02,
        message="Loading Meta HTDemucs 6s weights…",
    )
    import demucs.api

    with progress_bridge("htdemucs", "HTDemucs 6s", start_pct, load_end, 0.02, 0.10, phase="download"):
        separator = demucs.api.Separator(
            model="htdemucs_6s",
            device=device,
            shifts=1,
            overlap=0.25,
            progress=True,
        )

    emit(
        "progress",
        stage="htdemucs",
        percent=round(load_end, 4),
        stagePercent=0.10,
        message="Running Meta HTDemucs 6s on Apple Silicon…",
    )
    wav_tensor = torch.from_numpy(orig_audio.T.copy())
    with progress_bridge("htdemucs", "HTDemucs 6s", load_end, end_pct, 0.10, 1.0, phase="inference"):
        _, separated = separator.separate_tensor(wav_tensor, sr=sr)

    stems: Dict[str, np.ndarray] = {}
    for name, tensor in separated.items():
        arr = tensor.detach().cpu().numpy().T.astype(np.float32)
        stems[name] = arr
    emit(
        "progress",
        stage="htdemucs",
        percent=round(end_pct, 4),
        stagePercent=1.0,
        message="Meta HTDemucs 6s completed.",
    )
    return stems


def _create_audio_separator(
    model_dir: Path,
    out_dir: Path,
    use_autocast: bool,
    mdxc_batch_size: int = 2,
):
    from audio_separator.separator import Separator

    out_dir.mkdir(parents=True, exist_ok=True)
    model_dir.mkdir(parents=True, exist_ok=True)

    return Separator(
        log_level=20,  # INFO so audio-separator enables its internal tqdm loops
        model_file_dir=str(model_dir),
        output_dir=str(out_dir),
        output_format="WAV",
        normalization_threshold=0.95,
        use_autocast=use_autocast,
        mdxc_params={
            "segment_size": 256,
            "overlap": 2,
            "batch_size": mdxc_batch_size,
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


def run_audio_separator_2stem(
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
    load_end = start_pct + (end_pct - start_pct) * 0.08
    emit(
        "progress",
        stage=stage_name,
        percent=round(start_pct, 4),
        stagePercent=0.02,
        message=f"Loading {label}…",
    )

    separator = _create_audio_separator(model_dir, out_dir, use_autocast=use_autocast, mdxc_batch_size=2)
    with progress_bridge(stage_name, label, start_pct, load_end, 0.02, 0.10, phase="download"):
        separator.load_model(model_filename=model_filename)

    emit(
        "progress",
        stage=stage_name,
        percent=round(load_end, 4),
        stagePercent=0.10,
        message=f"Running {label}…",
    )

    with progress_bridge(stage_name, label, load_end, end_pct, 0.10, 0.98, phase="inference"):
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
    emit(
        "progress",
        stage=stage_name,
        percent=round(end_pct, 4),
        stagePercent=1.0,
        message=f"{label} completed.",
    )
    return vocals, inst


def run_audio_separator_6stem(
    wav_path: Path,
    model_filename: str,
    model_dir: Path,
    out_dir: Path,
    stage_name: str,
    start_pct: float,
    end_pct: float,
    label: str,
    use_autocast: bool = True,
) -> Dict[str, np.ndarray]:
    """Run a 6-stem model (e.g. BS-Roformer-SW.ckpt) via audio-separator."""
    load_end = start_pct + (end_pct - start_pct) * 0.08
    emit(
        "progress",
        stage=stage_name,
        percent=round(start_pct, 4),
        stagePercent=0.02,
        message=f"Loading {label}…",
    )

    separator = _create_audio_separator(model_dir, out_dir, use_autocast=use_autocast, mdxc_batch_size=1)
    with progress_bridge(stage_name, label, start_pct, load_end, 0.02, 0.10, phase="download"):
        separator.load_model(model_filename=model_filename)

    emit(
        "progress",
        stage=stage_name,
        percent=round(load_end, 4),
        stagePercent=0.10,
        message=f"Running {label}…",
    )

    with progress_bridge(stage_name, label, load_end, end_pct, 0.10, 0.98, phase="inference"):
        output_files = separator.separate(str(wav_path))

    expected = ["vocals", "drums", "bass", "guitar", "piano", "other"]
    stems: Dict[str, np.ndarray] = {}

    for f in output_files:
        p = Path(f)
        if not p.is_absolute():
            p = out_dir / p
        lower = p.name.lower()
        matched: Optional[str] = None
        for key in expected:
            if f"({key})" in lower:
                matched = key
                break
        if matched is None:
            for key in expected:
                if key in lower and key not in stems:
                    matched = key
                    break
        if matched is not None:
            stems[matched] = load_audio_stereo(p)

    if not stems:
        raise RuntimeError(f"{label} did not produce expected 6 stems: {output_files}")

    emit(
        "progress",
        stage=stage_name,
        percent=round(end_pct, 4),
        stagePercent=1.0,
        message=f"{label} completed.",
    )
    return stems


def build_plan(mode: str) -> List[Dict[str, str]]:
    """Return the ordered list of UI progress steps for the chosen mode."""
    decode_step = {"id": "decode", "title": "Decode Audio", "subtitle": "Convert input to 44.1 kHz stereo WAV"}
    export_step = {"id": "export", "title": "Export Stems", "subtitle": "Save 24-bit WAV files & waveform peaks"}

    if mode == "bs_roformer_sw":
        return [
            decode_step,
            {"id": "bs_roformer_sw", "title": "BS-RoFormer-SW", "subtitle": "6-Stem Transformer (Vocals, Drums, Bass, Guitar, Piano, Other)"},
            export_step,
        ]
    if mode == "studio_6s":
        return [
            decode_step,
            {"id": "bs_roformer_sw", "title": "BS-RoFormer-SW", "subtitle": "SOTA 6-Stem Separation (Guitar, Piano, Drums, Bass, Vocals, Other)"},
            {"id": "bs_roformer", "title": "BS-RoFormer 1297", "subtitle": "SOTA Specialist Vocals (SDR 12.98 dB)"},
            {"id": "htdemucs", "title": "Meta HTDemucs 6s", "subtitle": "Alternative 6-Stem Model for Live A/B Comparison"},
            export_step,
        ]
    if mode == "htdemucs":
        return [
            decode_step,
            {"id": "htdemucs", "title": "Meta HTDemucs 6s", "subtitle": "Fast 6-Stem Separation (Vocals, Drums, Bass, Guitar, Piano, Other)"},
            export_step,
        ]
    if mode == "bs_roformer":
        return [
            decode_step,
            {"id": "bs_roformer", "title": "BS-RoFormer 1297", "subtitle": "SOTA 2-Stem Vocals & Instrumental (SDR 12.98 dB)"},
            export_step,
        ]
    if mode == "studio_2s":
        return [
            decode_step,
            {"id": "bs_roformer", "title": "BS-RoFormer 1297", "subtitle": "SOTA Vocals & Instrumental (SDR 12.98 dB)"},
            {"id": "mdx", "title": "UVR-MDX-NET Inst HQ 3", "subtitle": "Alternative ONNX Model for Live A/B Comparison"},
            export_step,
        ]
    if mode == "mdx_net":
        return [
            decode_step,
            {"id": "mdx", "title": "UVR-MDX-NET Inst HQ 3", "subtitle": "Fast 2-Stem ONNX Vocals & Instrumental"},
            export_step,
        ]
    return [decode_step, export_step]


def main() -> int:
    parser = argparse.ArgumentParser(description="StemForge Apple Silicon Audio Separator")
    parser.add_argument("--input", required=True, help="Input audio file (mp3, flac, wav, m4a)")
    parser.add_argument("--output-dir", required=True, help="Directory for output stems")
    parser.add_argument(
        "--mode",
        choices=["bs_roformer_sw", "studio_6s", "htdemucs", "bs_roformer", "studio_2s", "mdx_net"],
        default="bs_roformer_sw",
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
    emit("plan", steps=build_plan(args.mode))

    with tempfile.TemporaryDirectory(prefix="stemforge_") as tmp:
        tmp_dir = Path(tmp)
        wav_44k = tmp_dir / "input_44k.wav"

        emit("progress", stage="decode", percent=0.01, stagePercent=0.20, message="Decoding audio to 44.1 kHz stereo…")
        sr, _ = convert_to_wav_44k(input_path, wav_44k)
        orig_audio = load_audio_stereo(wav_44k)
        target_len = orig_audio.shape[0]
        sf.write(str(output_dir / "original.wav"), orig_audio, sr, subtype="PCM_24")
        emit("progress", stage="decode", percent=0.04, stagePercent=1.0, message="Audio decoded.")

        final_stems: Dict[str, np.ndarray] = {}
        models_used: List[str] = []
        candidate_variants: Dict[str, List[Tuple[str, str, np.ndarray]]] = {}

        if args.mode == "bs_roformer_sw":
            sw_stems = run_audio_separator_6stem(
                wav_44k,
                "BS-Roformer-SW.ckpt",
                model_cache,
                tmp_dir / "bs_roformer_sw",
                "bs_roformer_sw",
                0.04,
                0.94,
                "BS-RoFormer-SW (6-Stem)",
                use_autocast=True,
            )
            models_used = ["BS-RoFormer-SW (6-Stem)"]
            for k, v in sw_stems.items():
                final_stems[k] = align_audio(v, target_len)

        elif args.mode == "htdemucs":
            demucs_stems = run_htdemucs_6s(orig_audio, sr, device, 0.04, 0.94)
            models_used = ["Meta HTDemucs 6s"]
            for k, v in demucs_stems.items():
                final_stems[k] = align_audio(v, target_len)

        elif args.mode == "bs_roformer":
            bs_vox, bs_inst = run_audio_separator_2stem(
                wav_44k,
                "model_bs_roformer_ep_317_sdr_12.9755.ckpt",
                model_cache,
                tmp_dir / "bs_roformer",
                "bs_roformer",
                0.04,
                0.94,
                "BS-RoFormer 1297 (SDR 12.98)",
                use_autocast=True,
            )
            models_used = ["BS-RoFormer 1297 (SDR 12.98)"]
            final_stems["vocals"] = align_audio(bs_vox, target_len)
            final_stems["instrumental"] = align_audio(bs_inst, target_len)

        elif args.mode == "mdx_net":
            mdx_vox, mdx_inst = run_audio_separator_2stem(
                wav_44k,
                "UVR-MDX-NET-Inst_HQ_3.onnx",
                model_cache,
                tmp_dir / "mdx",
                "mdx",
                0.04,
                0.94,
                "UVR-MDX-NET Inst HQ 3",
                use_autocast=False,
            )
            models_used = ["UVR-MDX-NET-Inst_HQ_3"]
            final_stems["vocals"] = align_audio(mdx_vox, target_len)
            final_stems["instrumental"] = align_audio(mdx_inst, target_len)

        elif args.mode == "studio_2s":
            bs_vox, bs_inst = run_audio_separator_2stem(
                wav_44k,
                "model_bs_roformer_ep_317_sdr_12.9755.ckpt",
                model_cache,
                tmp_dir / "bs_roformer",
                "bs_roformer",
                0.04,
                0.68,
                "BS-RoFormer 1297 (SDR 12.98)",
                use_autocast=True,
            )
            mdx_vox, mdx_inst = run_audio_separator_2stem(
                wav_44k,
                "UVR-MDX-NET-Inst_HQ_3.onnx",
                model_cache,
                tmp_dir / "mdx",
                "mdx",
                0.68,
                0.94,
                "UVR-MDX-NET Inst HQ 3",
                use_autocast=False,
            )
            models_used = ["BS-RoFormer 1297 (SDR 12.98)", "UVR-MDX-NET-Inst_HQ_3"]
            bs_v = align_audio(bs_vox, target_len)
            mdx_v = align_audio(mdx_vox, target_len)
            bs_i = align_audio(bs_inst, target_len)
            mdx_i = align_audio(mdx_inst, target_len)

            # Pure unblended outputs — default to BS-RoFormer 1297 with live A/B switch to MDX-Net
            final_stems["vocals"] = bs_v
            final_stems["instrumental"] = bs_i
            candidate_variants["vocals"] = [
                ("bs_roformer", "BS-RoFormer 1297", bs_v),
                ("mdx_net", "UVR-MDX-NET Inst HQ 3", mdx_v),
            ]
            candidate_variants["instrumental"] = [
                ("bs_roformer", "BS-RoFormer 1297", bs_i),
                ("mdx_net", "UVR-MDX-NET Inst HQ 3", mdx_i),
            ]

        elif args.mode == "studio_6s":
            sw_stems = run_audio_separator_6stem(
                wav_44k,
                "BS-Roformer-SW.ckpt",
                model_cache,
                tmp_dir / "bs_roformer_sw",
                "bs_roformer_sw",
                0.04,
                0.50,
                "BS-RoFormer-SW (6-Stem)",
                use_autocast=True,
            )
            bs_vox, _ = run_audio_separator_2stem(
                wav_44k,
                "model_bs_roformer_ep_317_sdr_12.9755.ckpt",
                model_cache,
                tmp_dir / "bs_roformer",
                "bs_roformer",
                0.50,
                0.78,
                "BS-RoFormer 1297 (SDR 12.98)",
                use_autocast=True,
            )
            demucs_stems = run_htdemucs_6s(orig_audio, sr, device, 0.78, 0.94)
            models_used = [
                "BS-RoFormer-SW (6-Stem)",
                "BS-RoFormer 1297 (SDR 12.98)",
                "Meta HTDemucs 6s",
            ]

            # Pure unblended outputs — default to BS-RoFormer 1297 for Vocals and BS-RoFormer-SW for instruments,
            # with live per-stem A/B switching across all pure models
            bs_v = align_audio(bs_vox, target_len)
            sw_v = align_audio(sw_stems["vocals"], target_len)
            dm_v = align_audio(demucs_stems["vocals"], target_len)
            final_stems["vocals"] = bs_v
            candidate_variants["vocals"] = [
                ("bs_roformer", "BS-RoFormer 1297", bs_v),
                ("bs_roformer_sw", "BS-RoFormer-SW", sw_v),
                ("htdemucs", "Meta HTDemucs 6s", dm_v),
            ]

            for inst_name in ["drums", "bass", "guitar", "piano", "other"]:
                if inst_name not in sw_stems:
                    continue
                sw_arr = align_audio(sw_stems[inst_name], target_len)
                final_stems[inst_name] = sw_arr
                variants = [("bs_roformer_sw", "BS-RoFormer-SW", sw_arr)]
                if inst_name in demucs_stems:
                    dm_arr = align_audio(demucs_stems[inst_name], target_len)
                    variants.append(("htdemucs", "Meta HTDemucs 6s", dm_arr))
                candidate_variants[inst_name] = variants

        sources_dir = output_dir / "sources"
        if candidate_variants:
            sources_dir.mkdir(parents=True, exist_ok=True)

        stem_metadata = []
        stem_order = [n for n in ["vocals", "drums", "bass", "guitar", "piano", "other", "instrumental"] if n in final_stems]
        total_stems = max(1, len(stem_order))

        for s_idx, name in enumerate(stem_order):
            frac = (s_idx + 1) / total_stems
            emit(
                "progress",
                stage="export",
                percent=round(0.94 + 0.055 * frac, 4),
                stagePercent=round(frac, 4),
                message=f"Saving {name.capitalize()} stem & waveform ({s_idx + 1}/{total_stems})…",
            )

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

        emit("progress", stage="export", percent=1.0, stagePercent=1.0, message="All stems exported.")
        emit("complete", percent=1.0, outputDir=str(output_dir), metadata=meta)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        emit("error", message=str(exc))
        sys.exit(1)
