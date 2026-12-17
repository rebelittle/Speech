# CaptionPad (on-device)

Live captions that run entirely on the iPad: no server, no Wi-Fi during use, and no audio leaves the device.

Speech becomes text with Apple's on-device speech recognition (`SpeechAnalyzer`). Whoever holds the iPad taps the
colored button of the person talking, and that person's words appear in their color. For automatic speaker
detection, use the GPU server version in `apps/live_captions/` instead.

## Requirements

- iPad on iPadOS 26 or newer. iPads that cannot run Apple's newest speech model automatically use the dictation
  model instead.
- A Mac with Xcode 26 or newer, and your Apple Developer account.
- Internet the first time the app opens, to download the English speech model. After that it works offline.

## Install on your iPad

1. Open `CaptionPad.xcodeproj` in Xcode (double-click it in Finder, or `open CaptionPad.xcodeproj`).
2. Click the blue **CaptionPad** project at the top of the left sidebar, select the **CaptionPad** target, open
   **Signing & Capabilities**, and choose your team. If Xcode says the bundle ID is taken, change
   `com.rebelittle.CaptionPad` to something unique.
3. Connect the iPad by cable, tap **Trust** on the iPad, and turn on Developer Mode
   (**Settings > Privacy & Security > Developer Mode**, then restart the iPad).
4. Pick the iPad as the run destination at the top of the Xcode window and press Run. The first time, the iPad may
   ask you to trust the developer under **Settings > General > VPN & Device Management**.
5. Open the app once on Wi-Fi and wait for "Ready. Tap Start." so the speech model is downloaded before the visit.

The microphone and speech recognition descriptions are already set in the project's build settings
(`Info-additions.plist` is kept only for reference).

## Using it

- **Add speaker** (up to 4 people): type the person's name, then they read three short phrases aloud. After each
  phrase the app says "Got it" or asks them to move closer or read the whole phrase. The first launch downloads the
  voice model, so keep Wi-Fi on until the status line stops saying "Downloading the voice model".
- **Start / Stop** begins and ends listening. The screen stays awake while listening.
- **Speaker colors** switch on their own when the app recognizes who is talking, about a second after they start.
  Voices that match nobody added appear in grey as "Someone". "Still learning voice" under a name means the app
  heard less clear speech when that person was added.
- **Press and hold a person** to rename or remove them. While listening, the same menu has "<name> is talking now"
  to fix a wrong color; it also teaches the app that voice.
- **Text size buttons** go from 24 to 80 points. **Clear** erases the conversation after you confirm.
- **Tuning view:** triple-tap the status line to show how closely each person matches the current voice (higher is
  closer). See `VOICE_RECOGNITION.md` for what the numbers mean.

Words still being recognized appear faded and may change. Each finished sentence goes to the person talking when it
started.
