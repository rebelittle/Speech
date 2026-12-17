# SPDX-License-Identifier: Apache-2.0
"""Live speaker-attributed transcription with NeMo's multitalker streaming ASR and Streaming Sortformer.

Wraps the same model calls as
``examples/asr/asr_cache_aware_streaming/speech_to_text_multitalker_streaming_infer.py``,
but takes audio as it arrives instead of from a file.
"""

import importlib.util
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence

import numpy as np
import torch
from incremental_features import LiveFeatureExtractor
from omegaconf import OmegaConf

import nemo.collections.asr as nemo_asr
from nemo.collections.asr.parts.submodules.subsampling import FeatureStacking
from nemo.collections.asr.parts.utils.multispk_transcribe_utils import (
    SpeakerTaggedASR,
    configure_diar_streaming,
    validate_feature_frame_strides,
)
from nemo.collections.asr.parts.utils.streaming_utils import CacheAwareStreamingAudioBuffer

DEFAULT_ASR_MODEL = "nvidia/multitalker-parakeet-streaming-0.6b-v1"
DEFAULT_DIAR_MODEL = "nvidia/diar_streaming_sortformer_4spk-v2.1"
SAMPLE_RATE = 16000
# Drop consumed feature frames once this many pile up, so long conversations keep memory flat.
_TRIM_THRESHOLD_FRAMES = 6000

_EXAMPLE_SCRIPT = (
    Path(__file__).resolve().parents[3]
    / "examples/asr/asr_cache_aware_streaming/speech_to_text_multitalker_streaming_infer.py"
)


class MultitalkerEngine:
    """Loads both models once and creates one live session per conversation.

    Args:
        asr_model: Pretrained name or ``.nemo`` path of a multitalker streaming ASR model.
        diar_model: Pretrained name, ``.nemo`` or ``.ckpt`` path of a Streaming Sortformer model.
        max_speakers: Most speakers to transcribe; the diarizer supports up to 4.
        att_context_size: ASR ``[left, right]`` attention context in 80 ms frames; right context sets the lag.
        device: Torch device; defaults to the first CUDA GPU.
    """

    def __init__(
        self,
        asr_model: str = DEFAULT_ASR_MODEL,
        diar_model: str = DEFAULT_DIAR_MODEL,
        max_speakers: int = 3,
        att_context_size: Sequence[int] = (70, 13),
        device: Optional[str] = None,
    ):
        if not 1 <= max_speakers <= 4:
            raise ValueError(f"max_speakers must be between 1 and 4, got {max_speakers}")
        example = _load_example_module()
        self.device = torch.device(device or ("cuda:0" if torch.cuda.is_available() else "cpu"))

        self.cfg = OmegaConf.structured(
            example.MultitalkerTranscriptionConfig(
                asr_model=asr_model,
                diar_model=diar_model,
                max_num_of_spks=max_speakers,
                att_context_size=list(att_context_size),
                deploy_mode=True,
                generate_realtime_scripts=False,
                batch_size=1,
                device=str(self.device),
            )
        )

        use_bf16 = self.device.type == "cuda" and torch.cuda.is_bf16_supported()
        self.diar_model = example.load_diar_model(diar_model, self.device)
        self.diar_model = self.diar_model.to(dtype=torch.bfloat16 if use_bf16 else torch.float32).eval()

        if asr_model.endswith(".nemo"):
            self.asr_model = nemo_asr.models.ASRModel.restore_from(restore_path=asr_model)
        else:
            self.asr_model = nemo_asr.models.ASRModel.from_pretrained(model_name=asr_model)
        self.asr_model.encoder.set_default_att_context_size(att_context_size=list(att_context_size))
        example.configure_asr_for_multitalker_streaming(self.cfg, self.asr_model)
        self.asr_model = self.asr_model.to(self.device).eval()
        self.autocast_dtype = torch.bfloat16
        self.use_bf16 = use_bf16

        validate_feature_frame_strides(asr_model=self.asr_model, diar_model=self.diar_model)
        streaming_cfg = self.asr_model.encoder.streaming_cfg
        configure_diar_streaming(
            diar_model=self.diar_model,
            cfg=self.cfg,
            output_subsampling_factor=self.asr_model.encoder.subsampling_factor,
            diar_chunk_len=streaming_cfg.valid_out_len + streaming_cfg.cache_drop_size,
        )
        if isinstance(self.diar_model.encoder.pre_encode, FeatureStacking):
            self.cfg.pad_and_drop_preencoded = True

        normalize = str(self.asr_model.cfg.preprocessor.get("normalize", "NA"))
        if normalize not in ("NA", "None"):
            raise ValueError(
                f"Live captions need per-frame features, but the ASR model normalizes over the recording "
                f"(normalize={normalize})."
            )
        if self.asr_model.cfg.preprocessor.get("sample_rate", SAMPLE_RATE) != SAMPLE_RATE:
            raise ValueError("Live captions expect a 16 kHz ASR model.")

    def new_session(self) -> "LiveSession":
        """Start a fresh conversation with no speaker history."""
        return LiveSession(self)


class LiveSession:
    """One conversation: accepts audio as it arrives and returns the updated transcript."""

    def __init__(self, engine: MultitalkerEngine):
        self.engine = engine
        self.buffer = CacheAwareStreamingAudioBuffer(
            model=engine.asr_model,
            online_normalization=False,
            pad_and_drop_preencoded=engine.cfg.pad_and_drop_preencoded,
        )
        self.features = LiveFeatureExtractor(self.buffer.preprocessor.eval())
        self.streamer = SpeakerTaggedASR(engine.cfg, engine.asr_model, engine.diar_model)
        self.step_num = 0

    def feed(self, samples: np.ndarray) -> Optional[List[Dict[str, Any]]]:
        """Add 16 kHz mono float32 audio; return all transcript segments when they changed, else None."""
        feats = self.features.feed(samples)
        if feats is None:
            return None
        self.buffer.append_processed_signal(feats, stream_id=-1 if self.buffer.buffer is None else 0)

        ran = False
        while self._chunk_ready():
            self._run_chunk()
            ran = True
        self._trim_consumed_frames()
        if not ran:
            return None
        return list(self.streamer.instance_manager.batch_asr_states[0].seglsts)

    def _chunk_size(self) -> int:
        cfg = self.buffer.streaming_cfg
        if not isinstance(cfg.chunk_size, list):
            return cfg.chunk_size
        first = self.buffer.buffer_idx == 0 and self.step_num == 0
        index = 1 if (not first or self.buffer.pad_and_drop_preencoded) else 0
        return cfg.chunk_size[index]

    def _chunk_ready(self) -> bool:
        available = int(self.buffer.streams_length[0]) - self.buffer.buffer_idx
        return available >= self._chunk_size()

    def _run_chunk(self) -> None:
        engine = self.engine
        chunk_audio, chunk_lengths = next(iter(self.buffer))
        if self.step_num == 0 and not self.buffer.pad_and_drop_preencoded:
            drop_extra_pre_encoded = 0
        else:
            drop_extra_pre_encoded = engine.asr_model.encoder.streaming_cfg.drop_extra_pre_encoded
        autocast = torch.amp.autocast(
            device_type=engine.device.type, dtype=engine.autocast_dtype, enabled=engine.use_bf16
        )
        with torch.inference_mode(), autocast:
            self.streamer.perform_parallel_streaming_stt_spk(
                step_num=self.step_num,
                chunk_audio=chunk_audio,
                chunk_lengths=chunk_lengths,
                is_buffer_empty=False,
                drop_extra_pre_encoded=drop_extra_pre_encoded,
            )
        self.step_num += 1

    def _trim_consumed_frames(self) -> None:
        cache = self.buffer.streaming_cfg.pre_encode_cache_size
        cache = cache[1] if isinstance(cache, list) else cache
        drop = self.buffer.buffer_idx - cache
        if drop < _TRIM_THRESHOLD_FRAMES:
            return
        self.buffer.buffer = self.buffer.buffer[:, :, drop:].contiguous()
        self.buffer.streams_length = self.buffer.streams_length - drop
        self.buffer.buffer_idx -= drop


def _load_example_module():
    """Import the multitalker example script so the app shares its model loading and config."""
    if not _EXAMPLE_SCRIPT.exists():
        raise FileNotFoundError(f"Run the server from a NeMo Speech checkout; missing {_EXAMPLE_SCRIPT}")
    spec = importlib.util.spec_from_file_location("multitalker_streaming_infer", _EXAMPLE_SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module
