# Voice recognition in CaptionPad

CaptionPad can tell up to four enrolled people apart by voice and switch the caption color automatically. Everything
runs on the iPad; no audio or voiceprint leaves the device.

## How it works

- **Enrolling.** Each person says a few short phrases. After each phrase the app says whether it was usable
  ("too quiet" or "too short" means repeat it). Speech is found relative to the room's background noise, so a
  quiet voice or a noisy room still works, and each phrase needs about 1 second of speech. Pauses are trimmed and
  loudness is evened out, so the distance from the iPad matters less. Phrases that agree become a strong
  voiceprint; if they disagree, the app still saves a weak voiceprint instead of failing. Enrollment waits for the
  voice model if it is still downloading.
- **Listening.** Every half second, the last two seconds of audio are compared with the voiceprints. Windows with
  under 0.6 seconds of speech are skipped, and so is steady noise such as a fan, so pauses keep the current person.
  The color changes as soon as one enrolled voice matches clearly: at least 0.42 similarity and 0.10 ahead of
  everyone else. Speech that matches nobody
  for three windows in a row sets the speaker to unknown.
- **Timing.** A switch is reported roughly one second after the new person starts and is dated back to when they
  started, so the sentence still lands in the right color.
- **Learning while listening.** When a window matches the current person clearly, their voiceprint moves very
  slightly toward how they sound today, but never far from their enrollment. This learning lasts until the app
  closes. If the color is wrong, press and hold the right person and choose "<name> is talking now". That person
  becomes the speaker at once, and the next few seconds of their speech improve their saved voiceprint.
- **Saving.** Voiceprints are saved in the app's private storage and survive restarts. Removing a speaker deletes
  theirs.

## Model choice

The embeddings come from the WeSpeaker ResNet34 model (trained on VoxCeleb, released through pyannote under
CC-BY-4.0), converted to Core ML by [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0, Swift
package, version 0.18.7 or newer). FluidAudio downloads the model from Hugging Face the first time the app opens, so
that launch needs Wi-Fi, like the speech model.

NVIDIA's TitaNet speaker model from this repository was considered first. The repository has no Core ML export, so it
would need a custom conversion plus a hand-written audio front end in Swift, which could not be verified here. The
embedding model sits behind the `SpeakerEmbedding` protocol in `SpeakerEmbedder.swift`, so TitaNet can replace it
later. Changing the model invalidates saved voiceprints, and everyone enrolls again.

**Credit required:** the app's About or Settings screen should credit "WeSpeaker speaker embedding model (CC-BY-4.0)"
before App Store release.

## Files

| File | Purpose |
| --- | --- |
| `CaptionPad/VoiceSpeakerRecognizer.swift` | Implements `SpeakerRecognizing`: enrollment, live matching, saving. |
| `CaptionPad/SpeakerMatcher.swift` | Matching rules and speech detection; no model needed, unit tested. |
| `CaptionPad/SpeakerEmbedder.swift` | Wraps FluidAudio's Core ML voice model. |
| `CaptionPad/SpeakerProfileStore.swift` | Saves voiceprints on the iPad. |
| `Package.swift`, `Tests/` | Unit tests for the matching rules. |

## Test it in stages

### Stage 1: unit tests on the Mac (2 minutes)

In Terminal, from `apps/live_captions/ios_ondevice/`:

```bash
swift test --filter SpeakerMatcherTests
```

All 27 tests should pass. They check matching, ambiguity rejection, the two-window switch rule, silence handling,
enrollment that never dead-ends, learning with a drift limit, and room-aware speech detection.

### Stage 1b: end-to-end test with synthetic voices (about 5 minutes)

```bash
CAPTIONPAD_E2E=1 swift test --filter VoiceEndToEndTests 2>&1 | tee e2e-results.txt
```

This runs the real recognizer and voice model on conversations made with macOS voices (`say`). It enrolls
Samantha, Daniel, Karen and Fred from three phrases each, then plays 24 turns with pauses of 0.5 to 5 seconds and
Moira as a stranger who is not enrolled. It repeats the run with background noise, and once more with two similar
voices, Samantha and Tessa. Each run prints a table per turn, accuracy, switch delay, false switches during pauses,
similarity statistics, and a sweep of settings ranked best first. The first run downloads the voice model.
Synthetic voices differ more than real relatives do, so Stage 3 still matters.

### Stage 2: build in Xcode (5 minutes)

1. Open `CaptionPad.xcodeproj`. Xcode fetches the FluidAudio package; wait for "Resolve Package Graph" to finish.
2. Pick **My Mac (Designed for iPad)** or an iPad simulator and press **Product > Build** (Cmd+B). It should build
   with no errors.
3. Run it. The first launch downloads the voice model (needs internet). Add a speaker using the Mac microphone and
   check that enrollment finishes. A failed enrollment should show "That was hard to hear clearly…".

### Stage 3: on the iPad, two people (15 minutes)

1. Install on the iPad as in `README.md`, then open the app once on Wi-Fi and wait until it says it is ready.
2. Add two speakers with clearly different voices. Each person holds the iPad at normal talking distance and says the
   three phrases in a quiet room.
3. Press **Start**. Take turns speaking one or two sentences each, 10 times in total. The color should follow the
   talker within about a second. Count wrong colors.
4. Test pauses: one person speaks, waits five seconds, then speaks again. The color should not change.
5. Test the correction: while one person talks, press and hold the other person and choose "<name> is talking now".
   Their color should show at once, and later turns by that person should be recognized more reliably.
6. Quit and reopen the app. Both speakers should still be enrolled.

### Stage 4: realistic conditions

Repeat Stage 3 with three or four people, with similar voices (for example parent and adult child), with a TV or
background chatter, and at the distance the iPad will sit on the table during the visit.

## Tuning

Start from the settings sweep in Stage 1b. On the iPad, `VoiceSpeakerRecognizer.onScores` reports every enrolled
speaker's similarity (from -1 to 1) about twice a second. Show it on screen while two people take turns: the
talker's score should be clearly highest. If colors switch to the wrong person, raise `minSimilarity` (default 0.42)
or `minMargin` (default 0.10) in `SpeakerMatcher.Settings`.
If colors flicker between people, set `windowsToSwitch` to 2.
If colors are slow or stay unknown, lower `minSimilarity`.

The defaults come from the Stage 1b run with synthetic voices (December 2026). With them, the true speaker scored
0.84 on average (5th percentile 0.78), and the best other person scored 0.38 (95th percentile 0.58). Real voices
will likely score lower and vary more, so the defaults leave headroom below the sweep's best value of 0.45.
