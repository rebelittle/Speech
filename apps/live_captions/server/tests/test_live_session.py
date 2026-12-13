# SPDX-License-Identifier: Apache-2.0
from types import SimpleNamespace

import multitalker_engine
import numpy as np
import pytest
import torch
from omegaconf import OmegaConf

from nemo.collections.asr.modules import ConformerEncoder
from nemo.collections.asr.parts.utils.streaming_utils import CacheAwareStreamingAudioBuffer
from nemo.core.classes.common import Serialization


class _TinyStreamingModel:
    """Smallest object CacheAwareStreamingAudioBuffer accepts: a streaming encoder plus a preprocessor config."""

    def __init__(self):
        self.encoder = ConformerEncoder(
            feat_in=80,
            n_layers=1,
            d_model=32,
            n_heads=2,
            subsampling="dw_striding",
            subsampling_factor=8,
            subsampling_conv_channels=16,
            self_attention_model="rel_pos",
            att_context_size=[[70, 13]],
            att_context_style="chunked_limited",
            conv_context_size="causal",
        ).eval()
        self.encoder.setup_streaming_params()
        self._cfg = OmegaConf.create(
            {
                "preprocessor": {
                    "_target_": "nemo.collections.asr.modules.AudioToMelSpectrogramPreprocessor",
                    "sample_rate": 16000,
                    "normalize": "NA",
                    "window_size": 0.025,
                    "window_stride": 0.01,
                    "features": 80,
                    "n_fft": 512,
                    "dither": 1e-5,
                    "pad_to": 0,
                }
            }
        )
        self.device = torch.device("cpu")

    from_config_dict = staticmethod(Serialization.from_config_dict)


class _RecordingStreamer:
    """Stands in for SpeakerTaggedASR and records the chunks it would transcribe."""

    def __init__(self, cfg, asr_model, diar_model):
        self.calls = []
        state = SimpleNamespace(seglsts=[{"speaker": "speaker_0", "start_time": 0.0, "end_time": 1.0, "words": "hi"}])
        self.instance_manager = SimpleNamespace(batch_asr_states=[state])

    def perform_parallel_streaming_stt_spk(self, **kwargs):
        self.calls.append(kwargs)


def _reference_chunks(model, audio):
    buffer = CacheAwareStreamingAudioBuffer(model=model, online_normalization=False)
    buffer.append_audio(audio)
    return [chunk for chunk, _ in buffer]


def _live_session(model, monkeypatch):
    monkeypatch.setattr(multitalker_engine, "SpeakerTaggedASR", _RecordingStreamer)
    engine = SimpleNamespace(
        asr_model=model,
        diar_model=None,
        cfg=OmegaConf.create({"pad_and_drop_preencoded": False}),
        device=torch.device("cpu"),
        autocast_dtype=torch.bfloat16,
        use_bf16=False,
    )
    return multitalker_engine.LiveSession(engine)


@pytest.mark.unit
@pytest.mark.parametrize("trim_threshold", [6000, 50])
def test_live_chunks_match_file_streaming(monkeypatch, trim_threshold):
    monkeypatch.setattr(multitalker_engine, "_TRIM_THRESHOLD_FRAMES", trim_threshold)
    model = _TinyStreamingModel()
    rng = np.random.default_rng(1)
    audio = (0.1 * rng.standard_normal(16000 * 6)).astype(np.float32)
    expected = _reference_chunks(model, audio)

    session = _live_session(model, monkeypatch)
    results = [session.feed(audio[i : i + 1600]) for i in range(0, len(audio), 1600)]
    calls = session.streamer.calls

    # File streaming also emits trailing partial chunks; live streaming waits for full ones.
    assert len(expected) - 2 <= len(calls) <= len(expected)
    for call, ref in zip(calls, expected):
        torch.testing.assert_close(call["chunk_audio"], ref, atol=1e-4, rtol=1e-4)
    assert [c["step_num"] for c in calls] == list(range(len(calls)))
    assert calls[0]["drop_extra_pre_encoded"] == 0
    assert all(c["drop_extra_pre_encoded"] == model.encoder.streaming_cfg.drop_extra_pre_encoded for c in calls[1:])
    assert any(r is not None for r in results)
    if trim_threshold == 50:
        assert session.buffer.buffer.shape[-1] < 400


@pytest.mark.unit
def test_feed_returns_none_until_a_full_chunk_arrives(monkeypatch):
    session = _live_session(_TinyStreamingModel(), monkeypatch)
    assert session.feed(np.zeros(160, dtype=np.float32)) is None
    assert session.streamer.calls == []
