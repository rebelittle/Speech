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

- **Start / Stop** begins and ends listening. The screen stays awake while listening.
- **Speaker buttons** at the bottom: tap the person who is talking. Press and hold a button to rename it, for example
  to "Dad". Names are remembered between conversations.
- **Text size buttons** go from 24 to 80 points.
- **Clear** erases the conversation after you confirm.

Words still being recognized appear faded and may change. Each finished sentence goes to the person who was marked
as talking when it started, so tap the button just before or as someone begins speaking.
