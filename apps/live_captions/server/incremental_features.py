# SPDX-License-Identifier: Apache-2.0
"""Computes log-mel features for live audio so they match features computed over the whole recording."""

import math
from typing import Optional

import numpy as np
import torch


class LiveFeatureExtractor:
    """Feeds live audio through a NeMo mel preprocessor and returns only frames that later audio cannot change.

    Each call recomputes a short window that starts a few frames before the first new frame, so pre-emphasis and
    STFT padding see the same samples they would see in a full-recording pass.

    Args:
        preprocessor: NeMo ``AudioToMelSpectrogramPreprocessor`` with dither disabled and centered STFT framing.
    """

    def __init__(self, preprocessor: torch.nn.Module):
        featurizer = preprocessor.featurizer
        if featurizer.exact_pad or getattr(featurizer, "snip_edges", False):
            raise ValueError("Live features support only the default centered STFT framing.")
        if featurizer.dither != 0.0 and preprocessor.training:
            raise ValueError("Disable dither or put the preprocessor in eval mode for repeatable live features.")
        self.preprocessor = preprocessor
        self.hop_length = featurizer.hop_length
        self.half_window = featurizer.n_fft // 2
        # Frames of left context so the first returned frame never touches the window's first sample.
        self.margin_frames = math.ceil((self.half_window + 1) / self.hop_length) + 1
        self._audio = np.zeros(0, dtype=np.float32)
        self._audio_offset = 0  # Absolute index of self._audio[0].
        self._next_frame = 0  # Absolute index of the next frame to return.

    def feed(self, samples: np.ndarray) -> Optional[torch.Tensor]:
        """Add 16 kHz mono float32 samples; return new stable frames as ``(1, n_mels, T)`` or None."""
        if samples.dtype != np.float32 or samples.ndim != 1:
            raise ValueError("samples must be a 1-D float32 array")
        self._audio = np.concatenate([self._audio, samples])
        total = self._audio_offset + len(self._audio)
        last_stable = (total - self.half_window) // self.hop_length
        if last_stable < self._next_frame:
            return None

        window_start_frame = max(0, self._next_frame - self.margin_frames)
        window_start = window_start_frame * self.hop_length
        window = self._audio[window_start - self._audio_offset :]
        device = next(self.preprocessor.buffers(), torch.empty(0)).device
        signal = torch.from_numpy(window).unsqueeze(0).to(device)
        length = torch.tensor([len(window)], device=device)
        with torch.inference_mode():
            feats, _ = self.preprocessor(input_signal=signal, length=length)

        first = self._next_frame - window_start_frame
        last = last_stable - window_start_frame
        new_frames = feats[:, :, first : last + 1].clone()
        self._next_frame = last_stable + 1

        keep_from = max(0, self._next_frame - self.margin_frames) * self.hop_length
        self._audio = self._audio[keep_from - self._audio_offset :]
        self._audio_offset = keep_from
        return new_frames
