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

    func testDeciderSwitchesOnlyAfterTwoAgreeingWindows() {
        var decider = SpeakerMatcher.LiveDecider()
        XCTAssertNil(decider.update(.matched(1), speechStart: 3.0))
        let change = decider.update(.matched(1), speechStart: 3.5)
        XCTAssertEqual(change?.speaker, 1)
        XCTAssertEqual(change?.time, 3.0, "the change is dated from the first agreeing window")
        XCTAssertNil(decider.update(.matched(1), speechStart: 4.0), "no repeat for the same speaker")
    }

    func testDeciderIgnoresOneWindowFlicker() {
        var decider = SpeakerMatcher.LiveDecider()
        _ = decider.update(.matched(0), speechStart: 0)
        _ = decider.update(.matched(0), speechStart: 0.5)
        XCTAssertNil(decider.update(.matched(2), speechStart: 1.0))
        XCTAssertNil(decider.update(.matched(0), speechStart: 1.5))
        XCTAssertNil(decider.update(.matched(2), speechStart: 2.0))
        XCTAssertEqual(decider.active, 0)
    }

    func testDeciderKeepsSpeakerThroughSilenceAndGoesUnknownAfterUnmatchedSpeech() {
        var decider = SpeakerMatcher.LiveDecider()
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
        var decider = SpeakerMatcher.LiveDecider()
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
}
