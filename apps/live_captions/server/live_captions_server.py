# SPDX-License-Identifier: Apache-2.0
"""WebSocket server that turns live iPad audio into per-speaker captions.

Protocol (one conversation per connection):
  1. Client sends JSON ``{"type": "start", "sample_rate": 16000, "format": "pcm_s16le"}``.
  2. Server replies ``{"type": "ready", "max_speakers": N}``.
  3. Client streams binary messages of 16 kHz mono 16-bit little-endian PCM.
  4. Server sends ``{"type": "captions", "speakers": [{"speaker", "lines", "last_spoke"}]}`` when captions change.
  Errors arrive as ``{"type": "error", "message": ...}`` before the server closes the connection.

Run on the GPU machine:
  python live_captions_server.py --host 0.0.0.0 --port 8765
"""

import argparse
import asyncio
import json
import logging
from typing import Any, Callable, Optional, Protocol

import numpy as np
from caption_state import CaptionState
from websockets.asyncio.server import ServerConnection, serve
from websockets.exceptions import ConnectionClosed

SAMPLE_RATE = 16000
LOG = logging.getLogger("live_captions")


class Session(Protocol):
    def feed(self, samples: np.ndarray) -> Optional[list]: ...


class CaptionServer:
    """Serves one conversation at a time, since a session holds the GPU models' streaming state.

    Args:
        session_factory: Creates a fresh transcription session for each conversation.
        max_speakers: Number of speaker boxes reported to the app.
    """

    def __init__(self, session_factory: Callable[[], Session], max_speakers: int):
        self.session_factory = session_factory
        self.max_speakers = max_speakers
        self._busy = asyncio.Lock()

    async def handle(self, connection: ServerConnection) -> None:
        if self._busy.locked():
            await _send_error(connection, "Another conversation is already running on this server.")
            return
        async with self._busy:
            try:
                await self._run_conversation(connection)
            except ConnectionClosed:
                LOG.info("Client disconnected")
            except ProtocolError as err:
                await _send_error(connection, str(err))

    async def _run_conversation(self, connection: ServerConnection) -> None:
        _check_start_message(await connection.recv())
        session = await asyncio.to_thread(self.session_factory)
        captions = CaptionState(max_speakers=self.max_speakers)
        await connection.send(json.dumps({"type": "ready", "max_speakers": self.max_speakers}))
        LOG.info("Conversation started")

        leftover = b""
        async for message in connection:
            if isinstance(message, str):
                raise ProtocolError("Expected binary audio after the start message.")
            samples, leftover = pcm16le_to_float32(leftover + message)
            if samples.size == 0:
                continue
            seglsts = await asyncio.to_thread(session.feed, samples)
            if seglsts is None:
                continue
            update = captions.update(seglsts)
            if update is not None:
                await connection.send(json.dumps(update))


class ProtocolError(Exception):
    """The client broke the caption protocol."""


def pcm16le_to_float32(data: bytes) -> tuple[np.ndarray, bytes]:
    """Convert 16-bit little-endian PCM to float32 in [-1, 1]; return any trailing odd byte separately."""
    usable = len(data) - (len(data) % 2)
    samples = np.frombuffer(data[:usable], dtype="<i2").astype(np.float32) / 32768.0
    return samples, data[usable:]


def _check_start_message(message: Any) -> None:
    if not isinstance(message, str):
        raise ProtocolError("The first message must be the JSON start message.")
    try:
        start = json.loads(message)
    except json.JSONDecodeError as err:
        raise ProtocolError(f"Start message is not valid JSON: {err}") from err
    if start.get("type") != "start":
        raise ProtocolError("The first message must have type 'start'.")
    if start.get("sample_rate") != SAMPLE_RATE or start.get("format") != "pcm_s16le":
        raise ProtocolError(f"Audio must be {SAMPLE_RATE} Hz mono pcm_s16le.")


async def _send_error(connection: ServerConnection, message: str) -> None:
    LOG.warning("Closing connection: %s", message)
    try:
        await connection.send(json.dumps({"type": "error", "message": message}))
        await connection.close()
    except ConnectionClosed:
        pass


async def run_server(server: CaptionServer, host: str, port: int) -> None:
    async with serve(server.handle, host, port, max_size=2**20) as ws_server:
        LOG.info("Listening on ws://%s:%d", host, port)
        await ws_server.serve_forever()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--asr-model", default=None, help="Pretrained name or .nemo path")
    parser.add_argument("--diar-model", default=None, help="Pretrained name, .nemo or .ckpt path")
    parser.add_argument("--max-speakers", type=int, default=3, choices=[1, 2, 3, 4])
    parser.add_argument(
        "--lookahead-frames",
        type=int,
        default=13,
        choices=[0, 1, 6, 13],
        help="ASR right context in 80 ms frames: 13 is the most accurate, 6 roughly halves the caption delay",
    )
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

    # Imported here so the protocol code and its tests do not need the GPU stack.
    import multitalker_engine

    engine = multitalker_engine.MultitalkerEngine(
        asr_model=args.asr_model or multitalker_engine.DEFAULT_ASR_MODEL,
        diar_model=args.diar_model or multitalker_engine.DEFAULT_DIAR_MODEL,
        max_speakers=args.max_speakers,
        att_context_size=(70, args.lookahead_frames),
    )
    asyncio.run(run_server(CaptionServer(engine.new_session, args.max_speakers), args.host, args.port))


if __name__ == "__main__":
    main()
