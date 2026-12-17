# SPDX-License-Identifier: Apache-2.0
"""Plays a 16 kHz mono WAV file into the caption server at real-time speed and prints the captions.

Use it to check the server before the iPad app is ready:
  python stream_wav_client.py conversation.wav --url ws://localhost:8765
"""

import argparse
import asyncio
import json
import time

import soundfile as sf
from websockets.asyncio.client import connect

CHUNK_SECONDS = 0.1


async def stream(path: str, url: str) -> None:
    audio, sample_rate = sf.read(path, dtype="int16")
    if sample_rate != 16000 or audio.ndim != 1:
        raise ValueError("Use a 16 kHz mono WAV file, for example: ffmpeg -i in.m4a -ac 1 -ar 16000 out.wav")

    async with connect(url) as ws:
        await ws.send(json.dumps({"type": "start", "sample_rate": 16000, "format": "pcm_s16le"}))
        print(await ws.recv())
        start = time.monotonic()

        async def print_captions():
            async for message in ws:
                lag = time.monotonic() - start
                print(f"[{lag:6.2f}s sent] {message}")

        printer = asyncio.create_task(print_captions())
        step = int(16000 * CHUNK_SECONDS)
        for i, offset in enumerate(range(0, len(audio), step)):
            await ws.send(audio[offset : offset + step].astype("<i2").tobytes())
            await asyncio.sleep(max(0.0, start + (i + 1) * CHUNK_SECONDS - time.monotonic()))
        await asyncio.sleep(3)
        printer.cancel()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("wav")
    parser.add_argument("--url", default="ws://localhost:8765")
    args = parser.parse_args()
    asyncio.run(stream(args.wav, args.url))


if __name__ == "__main__":
    main()
