#!/usr/bin/env python3
"""Persistent local 3D-Speaker CAM++ (zh+en 16kHz) voiceprint embedding worker.

Communicates over newline-delimited JSON on stdin/stdout:
  Request:  {"id": 1, "wav_b64": "..."} or {"id": 1, "pcm_f32_b64": "..."}
  Response: {"id": 1, "embedding": [float, ...], "elapsed_ms": 14}
"""

from __future__ import annotations

import base64
import io
import json
import math
import os
import sys
import time
import wave
from typing import Any

import numpy as np
import onnxruntime as ort

SAMPLE_RATE = 16_000
FRAME_LEN = 400      # 25ms
FRAME_SHIFT = 160    # 10ms
N_FFT = 512
NUM_MELS = 80
LOW_FREQ = 20.0
HIGH_FREQ = 7600.0
PREEMPH = 0.97


def _hz_to_mel(hz: float) -> float:
    return 1127.0 * math.log(1.0 + hz / 700.0)


def _mel_to_hz(mel: float) -> float:
    return 700.0 * (math.exp(mel / 1127.0) - 1.0)


def build_kaldi_mel_filterbank() -> np.ndarray:
    """Builds an (80, 257) Kaldi-compatible triangular Mel filterbank matrix."""
    low_mel = _hz_to_mel(LOW_FREQ)
    high_mel = _hz_to_mel(HIGH_FREQ)
    mel_points = np.linspace(low_mel, high_mel, NUM_MELS + 2)
    hz_points = np.array([_mel_to_hz(float(m)) for m in mel_points], dtype=np.float64)
    fft_freqs = np.linspace(0.0, SAMPLE_RATE / 2.0, N_FFT // 2 + 1, dtype=np.float64)

    fb = np.zeros((NUM_MELS, N_FFT // 2 + 1), dtype=np.float32)
    for m in range(NUM_MELS):
        f_left, f_center, f_right = hz_points[m], hz_points[m + 1], hz_points[m + 2]
        up = (fft_freqs - f_left) / max(1e-8, f_center - f_left)
        down = (f_right - fft_freqs) / max(1e-8, f_right - f_center)
        fb[m] = np.maximum(0.0, np.minimum(up, down)).astype(np.float32)
    return fb


MEL_FB = build_kaldi_mel_filterbank()
POVEY_WINDOW = (np.hanning(FRAME_LEN).astype(np.float32)) ** 0.85


def trim_silence_frames(frames: np.ndarray) -> np.ndarray:
    """Keeps active voiced frames so pre-roll/trailing silence never dilutes short utterances."""
    if frames.shape[0] <= 20:
        return frames
    rms = np.sqrt(np.mean(frames * frames, axis=1) + 1e-12)
    peak = float(np.max(rms))
    if peak < 1e-4:
        return frames
    thresh = max(0.008, peak * 0.14)
    mask = rms >= thresh
    active_count = int(np.sum(mask))
    if active_count >= 18:
        return frames[mask]
    keep = max(18, int(frames.shape[0] * 0.6))
    top_idx = np.sort(np.argsort(rms)[-keep:])
    return frames[top_idx]


def compute_fbank(samples: np.ndarray) -> np.ndarray:
    """Extracts (T, 80) Kaldi-style log Mel-filterbank features with active-frame trimming and global-mean CMN."""
    x = np.asarray(samples, dtype=np.float32).reshape(-1)
    if x.size < FRAME_LEN:
        x = np.pad(x, (0, FRAME_LEN - x.size))

    # Normalize amplitude safely to [-1, 1] range as expected by normalize_samples=1
    peak = float(np.max(np.abs(x)))
    if peak > 1.0:
        x = x / peak

    num_frames = 1 + (x.size - FRAME_LEN) // FRAME_SHIFT
    strides = (x.strides[0] * FRAME_SHIFT, x.strides[0])
    frames = np.lib.stride_tricks.as_strided(x, shape=(num_frames, FRAME_LEN), strides=strides).copy()
    frames = trim_silence_frames(frames)

    # Remove DC offset per frame, apply pre-emphasis and Povey window
    frames -= frames.mean(axis=1, keepdims=True)
    pre = np.empty_like(frames)
    pre[:, 0] = frames[:, 0] * (1.0 - PREEMPH)
    pre[:, 1:] = frames[:, 1:] - PREEMPH * frames[:, :-1]
    pre *= POVEY_WINDOW

    spec = np.fft.rfft(pre, n=N_FFT, axis=1)
    power = (spec.real * spec.real + spec.imag * spec.imag).astype(np.float32)
    mel_energy = np.matmul(power, MEL_FB.T)
    log_mel = np.log(np.maximum(mel_energy, 1e-10)).astype(np.float32)

    # Global mean normalization (feature_normalize_type: global-mean)
    log_mel -= log_mel.mean(axis=0, keepdims=True)
    return log_mel


def decode_audio_request(req: dict[str, Any]) -> np.ndarray:
    if "pcm_f32_b64" in req:
        raw = base64.b64decode(req["pcm_f32_b64"])
        return np.frombuffer(raw, dtype="<f4").copy()
    if "wav_b64" in req:
        raw = base64.b64decode(req["wav_b64"])
        with wave.open(io.BytesIO(raw), "rb") as wf:
            pcm = wf.readframes(wf.getnframes())
            arr = np.frombuffer(pcm, dtype="<i2").astype(np.float32) / 32768.0
            return arr
    raise ValueError("Missing pcm_f32_b64 or wav_b64")


def extract_embedding(session: ort.InferenceSession, samples: np.ndarray) -> list[float]:
    feat = compute_fbank(samples)
    inp = feat[np.newaxis, :, :]  # (1, T, 80)
    out = session.run(None, {"x": inp})[0][0]  # (192,)
    norm = float(np.linalg.norm(out))
    if norm > 1e-8:
        out = out / norm
    return [float(v) for v in out]


def main() -> int:
    if len(sys.argv) < 2:
        sys.stderr.write("Usage: speaker_worker.py <model.onnx>\n")
        return 2

    model_path = sys.argv[1]
    if not os.path.isfile(model_path):
        sys.stderr.write(f"Model not found: {model_path}\n")
        return 1

    opts = ort.SessionOptions()
    opts.intra_op_num_threads = 2
    opts.inter_op_num_threads = 1
    opts.log_severity_level = 3
    session = ort.InferenceSession(model_path, sess_options=opts, providers=["CPUExecutionProvider"])

    # Signal readiness
    sys.stdout.write(json.dumps({"ready": True}) + "\n")
    sys.stdout.flush()

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        req_id: Any = None
        try:
            req = json.loads(line)
            req_id = req.get("id")
            if req.get("cmd") == "ping":
                resp: dict[str, Any] = {"id": req_id, "ok": True}
            else:
                t0 = time.perf_counter()
                samples = decode_audio_request(req)
                emb = extract_embedding(session, samples)
                elapsed_ms = int((time.perf_counter() - t0) * 1000)
                resp = {"id": req_id, "embedding": emb, "elapsed_ms": elapsed_ms}
        except Exception as exc:
            resp = {"id": req_id, "error": str(exc)}
        sys.stdout.write(json.dumps(resp) + "\n")
        sys.stdout.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
