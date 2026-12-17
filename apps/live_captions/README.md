# Live Captions

Live captions for people who cannot hear, with one large, color-coded box for each person talking.

An iPad sends microphone audio over Wi-Fi to a caption server on a CUDA GPU (tested target: RTX 3090). The server
works out who is speaking and what they said, then sends back the text for each speaker's box.

## Models

| Job | Model |
| --- | --- |
| Words for each speaker | [`nvidia/multitalker-parakeet-streaming-0.6b-v1`](https://huggingface.co/nvidia/multitalker-parakeet-streaming-0.6b-v1) |
| Who is speaking (up to 4 people) | [`nvidia/diar_streaming_sortformer_4spk-v2.1`](https://huggingface.co/nvidia/diar_streaming_sortformer_4spk-v2.1) |

Both models are English and use the [NVIDIA Open Model License](https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-open-model-license),
which allows commercial use. Hugging Face downloads them on first start.

## Run the server on the GPU machine

Use Linux or WSL2 with an NVIDIA driver that supports CUDA 13 (or use `--extra cu12`).

```bash
git clone https://github.com/rebelittle/Speech.git && cd Speech
uv sync --extra asr --extra cu13
uv pip install -r apps/live_captions/server/requirements.txt
cd apps/live_captions/server
uv run python live_captions_server.py --port 8765
```

The server is ready when it logs `Listening on ws://0.0.0.0:8765`. The iPad connects to
`ws://<GPU machine's local IP>:8765`.

Useful options:

- `--lookahead-frames 6` roughly halves the caption delay (about 0.56 s of lookahead instead of 1.12 s) at some cost in
  accuracy.
- `--max-speakers 4` allows a fourth person. Speech from people beyond this number is not captioned.

## Check the server with a recording

Record a short conversation, convert it, and play it into the server at real-time speed:

```bash
ffmpeg -i conversation.m4a -ac 1 -ar 16000 conversation.wav
uv run python stream_wav_client.py conversation.wav --url ws://localhost:8765
```

Each printed line shows when the caption arrived, measured from the start of playback.

## Build the iPad app

The SwiftUI source is in `ios/LiveCaptions/`. It needs Xcode 26 or newer and targets iPadOS 17 or newer.

1. In Xcode, choose **File > New > Project > iOS App**. Name it `LiveCaptions`, set Interface to SwiftUI, and set
   the minimum deployment target to iOS 17.
2. Delete the template's `ContentView.swift` and app file, then drag every `.swift` file from `ios/LiveCaptions/`
   into the project.
3. Under the target's **Info** tab, add the keys from `ios/LiveCaptions/Info-additions.plist`: microphone and local
   network descriptions, and App Transport Security with `NSAllowsLocalNetworking` set to YES.
4. Run on the iPad, enter the GPU machine's address, and tap **Start**.

Use the GPU machine's local name, such as `gaming-pc.local:8765`, for the server address. App Transport Security
allows unencrypted connections to `.local` names with `NSAllowsLocalNetworking`; a raw IP address may be blocked.

The screen shows one color-coded box per speaker. The person who spoke last gets a thicker border. Tap a name to
change "Speaker 1" to a real name; names reset when a new conversation starts, because the server numbers people in
the order they first speak. The text size buttons go from 20 to 72 points, and the iPad stays awake while listening.

## Protocol

One WebSocket connection is one conversation. The server runs one conversation at a time.

1. The app sends `{"type": "start", "sample_rate": 16000, "format": "pcm_s16le"}`.
2. The server replies `{"type": "ready", "max_speakers": 3}`.
3. The app streams binary messages of 16 kHz mono 16-bit little-endian PCM.
4. The server sends caption updates whenever a box changes:

```json
{"type": "captions", "speakers": [{"speaker": 0, "lines": ["Hi Mom.", "How was lunch?"], "last_spoke": 12.4}]}
```

`speaker` is zero-based and numbered in the order people first speak. `lines` holds the most recent sentences.
`last_spoke` is in seconds from the start of the conversation. Errors arrive as `{"type": "error", "message": "..."}`
before the server closes the connection.

## Tests

```bash
cd apps/live_captions/server
uv run pytest tests
```

The tests use tiny stand-in models, so they need no GPU and no model download.
