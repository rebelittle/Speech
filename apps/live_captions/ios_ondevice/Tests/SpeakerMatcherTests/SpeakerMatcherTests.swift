import XCTest

@testable import SpeakerMatching

final class SpeakerMatcherTests: XCTestCase {
    // Three clearly different "voices" and a noisy copy of the first.
    let alice: [Float] = [1, 0, 0, 0]
    let bob: [Float] = [0, 1, 0, 0]
    let carol: [Float] = [0, 0, 1, 0]
    let aliceAgain: [Float] = [0.9, 0.1, 0.05, 0]

    func testCosineSimilarity() {
        XCTAssertEqual(SpeakerMatcher.cosineSimilarity(alice, alice), 1, accuracy: 1e-6)
        XCTAssertEqual(SpeakerMatcher.cosineSimilarity(alice, bob), 0, accuracy: 1e-6)
        XCTAssertEqual(SpeakerMatcher.cosineSimilarity(alice, [1, 0]), -1, "mismatched sizes never match")
    }

    func testEnrollmentDropsOneNoisyPhrase() throws {
        let voiceprint = try SpeakerMatcher.enrollmentCentroid(phraseEmbeddings: [alice, aliceAgain, bob])
        XCTAssertGreaterThan(SpeakerMatcher.cosineSimilarity(voiceprint, alice), 0.95)
        XCTAssertLessThan(SpeakerMatcher.cosineSimilarity(voiceprint, bob), 0.2)
    }

    func testEnrollmentNeedsTwoConsistentPhrases() {
        XCTAssertThrowsError(try SpeakerMatcher.enrollmentCentroid(phraseEmbeddings: [alice, bob, carol]))
        XCTAssertThrowsError(try SpeakerMatcher.enrollmentCentroid(phraseEmbeddings: [alice]))
        XCTAssertNoThrow(try SpeakerMatcher.enrollmentCentroid(phraseEmbeddings: [alice, aliceAgain]))
    }

    func testBestMatchPicksClosestVoice() {
        let prints = [0: alice, 1: bob, 2: carol]
        XCTAssertEqual(SpeakerMatcher.bestMatch(for: aliceAgain, voiceprints: prints)?.speaker, 0)
        XCTAssertEqual(SpeakerMatcher.bestMatch(for: [0.1, 0.1, 0.9, 0], voiceprints: prints)?.speaker, 2)
    }

    func testBestMatchRejectsUnknownAndAmbiguousVoices() {
        let prints = [0: alice, 1: bob]
        XCTAssertNil(SpeakerMatcher.bestMatch(for: [0, 0, 0, 1], voiceprints: prints), "nobody is similar")
        XCTAssertNil(SpeakerMatcher.bestMatch(for: [1, 1, 0, 0], voiceprints: prints), "two voices tie")
        XCTAssertNil(SpeakerMatcher.bestMatch(for: alice, voiceprints: [:]))
    }

    /// Settings that wait for two agreeing windows, to test the flicker protection.
    var twoWindows: SpeakerMatcher.Settings {
        var settings = SpeakerMatcher.Settings()
        settings.windowsToSwitch = 2
        return settings
    }

    func testDefaultDeciderSwitchesOnFirstClearWindow() {
        var decider = SpeakerMatcher.LiveDecider()
        XCTAssertEqual(decider.update(.matched(1), speechStart: 3.0)?.speaker, 1)
        XCTAssertNil(decider.update(.silence, speechStart: 4.0))
        XCTAssertEqual(decider.active, 1)
    }

    func testDeciderSwitchesOnlyAfterTwoAgreeingWindows() {
        var decider = SpeakerMatcher.LiveDecider(settings: twoWindows)
        XCTAssertNil(decider.update(.matched(1), speechStart: 3.0))
        let change = decider.update(.matched(1), speechStart: 3.5)
        XCTAssertEqual(change?.speaker, 1)
        XCTAssertEqual(change?.time, 3.0, "the change is dated from the first agreeing window")
        XCTAssertNil(decider.update(.matched(1), speechStart: 4.0), "no repeat for the same speaker")
    }

    func testDeciderIgnoresOneWindowFlicker() {
        var decider = SpeakerMatcher.LiveDecider(settings: twoWindows)
        _ = decider.update(.matched(0), speechStart: 0)
        _ = decider.update(.matched(0), speechStart: 0.5)
        XCTAssertNil(decider.update(.matched(2), speechStart: 1.0))
        XCTAssertNil(decider.update(.matched(0), speechStart: 1.5))
        XCTAssertNil(decider.update(.matched(2), speechStart: 2.0))
        XCTAssertEqual(decider.active, 0)
    }

    func testDeciderKeepsSpeakerThroughSilenceAndGoesUnknownAfterUnmatchedSpeech() {
        var decider = SpeakerMatcher.LiveDecider(settings: twoWindows)
        _ = decider.update(.matched(0), speechStart: 0)
        _ = decider.update(.matched(0), speechStart: 0.5)
        for t in [1.0, 1.5, 2.0] { XCTAssertNil(decider.update(.silence, speechStart: t)) }
        XCTAssertNil(decider.update(.unmatched, speechStart: 5.0))
        XCTAssertNil(decider.update(.unmatched, speechStart: 5.5))
        let change = decider.update(.unmatched, speechStart: 6.0)
        XCTAssertNotNil(change)
        XCTAssertNil(change?.speaker)
        XCTAssertEqual(change?.time, 5.0)
    }

    func testDeciderResetForgetsActiveSpeaker() {
        var decider = SpeakerMatcher.LiveDecider(settings: twoWindows)
        _ = decider.update(.matched(0), speechStart: 0)
        _ = decider.update(.matched(0), speechStart: 0.5)
        decider.reset()
        XCTAssertNil(decider.active)
        XCTAssertNil(decider.update(.matched(0), speechStart: 1.0))
        XCTAssertEqual(decider.update(.matched(0), speechStart: 1.5)?.speaker, 0)
    }

    func testSpeechGateFindsSpeechAfterSilence() {
        let silence = [Float](repeating: 0, count: 8_000)
        let tone = (0..<16_000).map { Float(0.1 * sin(Double($0) * 2 * .pi * 200 / 16_000)) }
        let clip = silence + tone

        XCTAssertEqual(SpeechGate.speechSeconds(silence), 0)
        XCTAssertEqual(SpeechGate.speechSeconds(clip), 1.0, accuracy: 0.03)
        XCTAssertEqual(SpeechGate.firstSpeechOffset(clip) ?? -1, 0.5, accuracy: 0.03)
        XCTAssertNil(SpeechGate.firstSpeechOffset(silence))
        XCTAssertEqual(SpeechGate.speechOnly(clip).count, 16_000)
    }
    // MARK: Forgiving enrollment and learning

    func testForgivingVoiceprintNeverDeadEnds() throws {
        let strong = try XCTUnwrap(SpeakerMatcher.forgivingVoiceprint(phraseEmbeddings: [alice, aliceAgain]))
        XCTAssertTrue(strong.isStrong)
        let weak = try XCTUnwrap(SpeakerMatcher.forgivingVoiceprint(phraseEmbeddings: [alice, bob, carol]))
        XCTAssertFalse(weak.isStrong, "disagreeing phrases still give a voiceprint, marked weak")
        let single = try XCTUnwrap(SpeakerMatcher.forgivingVoiceprint(phraseEmbeddings: [alice]))
        XCTAssertFalse(single.isStrong)
        XCTAssertEqual(SpeakerMatcher.cosineSimilarity(single.voiceprint, alice), 1, accuracy: 1e-6)
        XCTAssertNil(SpeakerMatcher.forgivingVoiceprint(phraseEmbeddings: []))
    }

    func testBlendMovesVoiceprintTowardConfirmedSample() {
        let blended = SpeakerMatcher.blend(alice, toward: bob, weight: 0.3)
        XCTAssertGreaterThan(SpeakerMatcher.cosineSimilarity(blended, bob), 0.2, "was 0 before blending")
        XCTAssertGreaterThan(SpeakerMatcher.cosineSimilarity(blended, alice), 0.8, "one sample nudges, not replaces")
        XCTAssertEqual(blended.reduce(0) { $0 + $1 * $1 }, 1, accuracy: 1e-5)
    }

    func testDeciderForceMakesTappedSpeakerActive() {
        var decider = SpeakerMatcher.LiveDecider()
        decider.force(1)
        XCTAssertEqual(decider.active, 1)
        XCTAssertNil(decider.update(.matched(1), speechStart: 0))
    }

    // MARK: Room-aware speech detection

    func tone(seconds: Double, amplitude: Float) -> [Float] {
        (0..<Int(seconds * 16_000)).map { amplitude * Float(sin(Double($0) * 2 * .pi * 200 / 16_000)) }
    }

    /// A tone that rises and falls four times a second, like syllables.
    func speechLike(seconds: Double, amplitude: Float) -> [Float] {
        (0..<Int(seconds * 16_000)).map {
            let t = Double($0) / 16_000
            return amplitude * Float((0.55 + 0.45 * sin(2 * .pi * 4 * t)) * sin(2 * .pi * 200 * t))
        }
    }

    func testQuietVoiceStillCountsAsSpeech() {
        // About -53 dB: quieter than the old fixed -45 dB limit, but clearly above a silent room.
        let clip = [Float](repeating: 0, count: 8_000) + tone(seconds: 1, amplitude: 0.003)
        XCTAssertEqual(SpeechGate.speechSeconds(clip), 1.0, accuracy: 0.03)
        XCTAssertEqual(SpeechGate.quality(of: clip, minSpeechSeconds: 1.0).verdict, .tooQuiet)
    }

    func testNoisyRoomNoiseIsNotSpeech() {
        let hum = (0..<16_000).map { Float($0 % 2 == 0 ? 0.008 : -0.008) }
        let clip = hum + tone(seconds: 1.5, amplitude: 0.1)
        XCTAssertEqual(SpeechGate.speechSeconds(clip), 1.5, accuracy: 0.03)
        XCTAssertEqual(SpeechGate.quality(of: clip, minSpeechSeconds: 1.0).verdict, .good)
    }

    func testClipThatIsAllSpeechKeepsItsSpeech() {
        XCTAssertGreaterThan(SpeechGate.speechSeconds(speechLike(seconds: 2, amplitude: 0.1)), 1.5)
    }

    func testSteadyRoomNoiseIsNeverSpeech() {
        var rng = SystemRandomNumberGenerator()
        let fan = (0..<32_000).map { _ in Float.random(in: -0.01...0.01, using: &rng) }
        XCTAssertEqual(SpeechGate.speechSeconds(fan), 0)
        let loudHum = (0..<32_000).map { Float($0 % 2 == 0 ? 0.05 : -0.05) }
        XCTAssertEqual(SpeechGate.speechSeconds(loudHum), 0)
    }

    func testSpeechOverRoomNoiseStillCounts() {
        var rng = SystemRandomNumberGenerator()
        let clip = speechLike(seconds: 2, amplitude: 0.1).map { $0 + Float.random(in: -0.01...0.01, using: &rng) }
        XCTAssertGreaterThan(SpeechGate.speechSeconds(clip), 1.5)
    }

    func testShortPhraseIsTooShort() {
        let clip = [Float](repeating: 0, count: 16_000) + tone(seconds: 0.5, amplitude: 0.1)
        XCTAssertEqual(SpeechGate.quality(of: clip, minSpeechSeconds: 1.0).verdict, .tooShort)
    }

    func testSpeechIsBroughtToStandardLoudness() {
        // Silence first, as in a real phrase, so the gate can tell the quiet voice from the room.
        let clip = [Float](repeating: 0, count: 8_000) + tone(seconds: 1, amplitude: 0.003)
        let quiet = SpeechGate.speechOnly(clip)
        let rms = (quiet.reduce(0) { $0 + $1 * $1 } / Float(quiet.count)).squareRoot()
        XCTAssertEqual(rms, 0.1, accuracy: 0.005)
    }

    func testSpeechFromTheFirstInstantStillCounts() {
        // Speech with no silence before it, at about -49 dB: nothing to measure the room against.
        XCTAssertGreaterThan(SpeechGate.speechSeconds(speechLike(seconds: 2, amplitude: 0.005)), 1.0)
    }

    func testSilenceNeverGivesNaN() {
        let silence = [Float](repeating: 0, count: 16_000)
        XCTAssertTrue(SpeechGate.speechOnly(silence).isEmpty)
        XCTAssertTrue(SpeechGate.normalizedLoudness([]).isEmpty)
        let quality = SpeechGate.quality(of: silence, minSpeechSeconds: 1.0)
        XCTAssertTrue(quality.voiceLevelDB.isFinite)
        XCTAssertEqual(quality.verdict, .tooQuiet)
        XCTAssertEqual(SpeechGate.quality(of: [], minSpeechSeconds: 1.0).verdict, .tooQuiet)
    }

    // MARK: Passive learning

    func testConfidentMatchNudgesVoiceprintSlightly() throws {
        let nudged = try XCTUnwrap(
            SpeakerMatcher.adapted(alice, anchor: alice, toward: aliceAgain, similarity: 0.8, margin: 0.4)
        )
        let before = SpeakerMatcher.cosineSimilarity(alice, aliceAgain)
        XCTAssertGreaterThan(SpeakerMatcher.cosineSimilarity(nudged, aliceAgain), before)
        XCTAssertGreaterThan(SpeakerMatcher.cosineSimilarity(nudged, alice), 0.99)
    }

    func testUnsureMatchDoesNotAdapt() {
        XCTAssertNil(SpeakerMatcher.adapted(alice, anchor: alice, toward: aliceAgain, similarity: 0.5, margin: 0.4))
        XCTAssertNil(SpeakerMatcher.adapted(alice, anchor: alice, toward: aliceAgain, similarity: 0.8, margin: 0.05))
    }

    func testAdaptationNeverDriftsFarFromEnrollment() {
        var settings = SpeakerMatcher.Settings()
        settings.adaptWeight = 0.1
        // A voiceprint already at the drift limit cannot move further toward Bob.
        var voiceprint = alice
        var steps = 0
        while let next = SpeakerMatcher.adapted(
            voiceprint, anchor: alice, toward: bob, similarity: 0.9, margin: 0.5, settings: settings
        ) {
            voiceprint = next
            steps += 1
            XCTAssertLessThan(steps, 50)
        }
        XCTAssertGreaterThanOrEqual(SpeakerMatcher.cosineSimilarity(voiceprint, alice), settings.maxDriftSimilarity)
    }

    func testBestMatchFromScores() {
        XCTAssertEqual(SpeakerMatcher.bestMatch(scores: [0: 0.7, 1: 0.2])?.speaker, 0)
        XCTAssertNil(SpeakerMatcher.bestMatch(scores: [0: 0.5, 1: 0.48]))
        let match = SpeakerMatcher.Match(speaker: 0, similarity: 0.7)
        XCTAssertEqual(SpeakerMatcher.margin(of: match, in: [0: 0.7, 1: 0.2]), 0.5, accuracy: 1e-6)
    }
}
