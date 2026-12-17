# SPDX-License-Identifier: Apache-2.0
import asyncio
import json

import numpy as np
import pytest
from live_captions_server import CaptionServer, pcm16le_to_float32
from websockets.asyncio.client import connect
from websockets.asyncio.server import serve

START = json.dumps({"type": "start", "sample_rate": 16000, "format": "pcm_s16le"})


class _FakeSession:
    """Reports one more word for speaker 0 every time audio arrives."""

    def __init__(self):
        self.samples_seen = 0

    def feed(self, samples):
        self.samples_seen += samples.size
        words = " ".join(["word"] * (self.samples_seen // 1600))
        return [{"speaker": "speaker_0", "start_time": 0.0, "end_time": self.samples_seen / 16000, "words": words}]


def _run(coro):
    return asyncio.run(asyncio.wait_for(coro, timeout=10))


async def _with_server(test_body, sessions=None):
    sessions = sessions if sessions is not None else []

    def factory():
        sessions.append(_FakeSession())
        return sessions[-1]

    server = CaptionServer(factory, max_speakers=3)
    async with serve(server.handle, "127.0.0.1", 0) as ws_server:
        port = ws_server.sockets[0].getsockname()[1]
        await test_body(f"ws://127.0.0.1:{port}")


@pytest.mark.unit
def test_streams_captions_after_start():
    async def body(url):
        async with connect(url) as ws:
            await ws.send(START)
            assert json.loads(await ws.recv()) == {"type": "ready", "max_speakers": 3}
            await ws.send(np.zeros(1600, dtype="<i2").tobytes())
            msg = json.loads(await ws.recv())
            assert msg["type"] == "captions"
            assert msg["speakers"][0]["speaker"] == 0
            assert msg["speakers"][0]["lines"] == ["word"]

    _run(_with_server(body))


@pytest.mark.unit
def test_rejects_wrong_sample_rate():
    async def body(url):
        async with connect(url) as ws:
            await ws.send(json.dumps({"type": "start", "sample_rate": 44100, "format": "pcm_s16le"}))
            msg = json.loads(await ws.recv())
            assert msg["type"] == "error"
            assert "16000" in msg["message"]

    _run(_with_server(body))


@pytest.mark.unit
def test_rejects_second_conversation_while_busy():
    async def body(url):
        async with connect(url) as first:
            await first.send(START)
            await first.recv()
            async with connect(url) as second:
                msg = json.loads(await second.recv())
                assert msg["type"] == "error"

    _run(_with_server(body))


@pytest.mark.unit
def test_pcm_conversion_scales_and_keeps_odd_byte():
    data = np.array([0, 16384, -32768], dtype="<i2").tobytes() + b"\x01"
    samples, leftover = pcm16le_to_float32(data)
    np.testing.assert_allclose(samples, [0.0, 0.5, -1.0])
    assert samples.dtype == np.float32
    assert leftover == b"\x01"
