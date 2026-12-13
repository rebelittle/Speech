# SPDX-License-Identifier: Apache-2.0
import numpy as np
import pytest
import torch

from incremental_features import LiveFeatureExtractor
from nemo.collections.asr.modules import AudioToMelSpectrogramPreprocessor


def _make_preprocessor(features: int = 128) -> AudioToMelSpectrogramPreprocessor:
    pre = AudioToMelSpectrogramPreprocessor(
        sample_rate=16000,
        normalize="NA",
        window_size=0.025,
        window_stride=0.01,
        window="hann",
        features=features,
        n_fft=512,
        dither=0.0,
        pad_to=0,
    )
    return pre.eval()


def _full_recording_features(pre, audio: np.ndarray) -> torch.Tensor:
    signal = torch.from_numpy(audio).unsqueeze(0)
    feats, length = pre(input_signal=signal, length=torch.tensor([len(audio)]))
    return feats[:, :, : int(length[0])]


@pytest.mark.unit
@pytest.mark.parametrize("piece_ms", [10, 37, 100, 320])
def test_live_features_match_full_recording(piece_ms):
    pre = _make_preprocessor()
    rng = np.random.default_rng(0)
    audio = (0.1 * rng.standard_normal(16000 * 3)).astype(np.float32)
    expected = _full_recording_features(pre, audio)

    extractor = LiveFeatureExtractor(pre)
    piece = 16 * piece_ms
    outputs = []
    for start in range(0, len(audio), piece):
        frames = extractor.feed(audio[start : start + piece])
        if frames is not None:
            outputs.append(frames)
    live = torch.cat(outputs, dim=-1)

    # Live output holds back the last frames until enough future audio exists.
    assert live.shape[-1] >= expected.shape[-1] - 2
    torch.testing.assert_close(live, expected[:, :, : live.shape[-1]], atol=1e-4, rtol=1e-4)


@pytest.mark.unit
def test_live_features_keep_audio_bounded():
    extractor = LiveFeatureExtractor(_make_preprocessor(features=80))
    chunk = np.zeros(1600, dtype=np.float32)
    for _ in range(200):
        extractor.feed(chunk)
    assert len(extractor._audio) < 16000


@pytest.mark.unit
def test_live_features_reject_wrong_dtype():
    extractor = LiveFeatureExtractor(_make_preprocessor(features=80))
    with pytest.raises(ValueError):
        extractor.feed(np.zeros(160, dtype=np.int16))
