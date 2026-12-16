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

1. In Xcode, choose **File > New > Project > iOS App**. Name it `CaptionPad`, set Interface to SwiftUI, and set the
   minimum deployment target to iOS 26.
2. Delete the template's `ContentView.swift` and app file, then drag every `.swift` file from `CaptionPad/` into the
   project.
3. Under the target's **Info** tab, add the two keys from `CaptionPad/Info-additions.plist` (microphone and speech
   recognition descriptions).
4. Under **Signing & Capabilities**, choose your team.
5. Connect the iPad by cable, turn on Developer Mode on the iPad (**Settings > Privacy & Security > Developer Mode**),
   pick the iPad as the run destination, and press Run.
6. Open the app once on Wi-Fi and wait for "Ready. Tap Start." so the speech model is downloaded before the visit.

If Xcode reports Swift concurrency errors, set **Build Settings > Swift Language Version** to Swift 5 and build again.

## Using it

- **Start / Stop** begins and ends listening. The screen stays awake while listening.
- **Speaker buttons** at the bottom: tap the person who is talking. Press and hold a button to rename it, for example
  to "Dad". Names are remembered between conversations.
- **Text size buttons** go from 24 to 80 points.
- **Clear** erases the conversation after you confirm.

Words still being recognized appear faded and may change. Each finished sentence goes to the person who was marked
as talking when it started, so tap the button just before or as someone begins speaking.
