import Foundation

/// Voice-matching rules for up to four enrolled speakers. Pure Swift with no model or audio dependencies, so the
/// unit tests in `Tests/` can run with `swift test` on a Mac.
nonisolated enum SpeakerMatcher {
    /// Tunable limits. Similarities are cosine similarities between voice embeddings, from -1 to 1.
    struct Settings: Equatable, Sendable {
        /// The best enrolled voice must reach this similarity to count as a match.
        var minSimilarity: Float = 0.42
        /// The best voice must beat the second best by at least this much.
        var minMargin: Float = 0.10
        /// Consecutive windows that must agree before the active speaker changes.
        var windowsToSwitch = 1
        /// Consecutive unmatched speech windows before the active speaker becomes unknown.
        var windowsToUnknown = 3
        /// An enrollment phrase this far from the speaker's other phrases is treated as noise and dropped.
        var minPhraseConsistency: Float = 0.30
        /// Usable phrases needed to enroll a speaker.
        var minUsablePhrases = 2
        /// A live window this similar to the active speaker, and `adaptMinMargin` ahead of everyone else, nudges
        /// that speaker's voiceprint toward the live voice.
        var adaptMinSimilarity: Float = 0.6
        var adaptMinMargin: Float = 0.15
        /// Share of each confident window in the nudge; small so one window barely moves the voiceprint.
        var adaptWeight: Float = 0.03
        /// A voiceprint never drifts below this similarity to the one made at enrollment.
        var maxDriftSimilarity: Float = 0.85
    }

    // MARK: Vectors

    static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return -1 }
        var dot: Float = 0
        var normA: Float = 0
        var normB: Float = 0
        for i in a.indices {
            dot += a[i] * b[i]
            normA += a[i] * a[i]
            normB += b[i] * b[i]
        }
        guard normA > 0, normB > 0 else { return -1 }
        return dot / (normA.squareRoot() * normB.squareRoot())
    }

    static func normalized(_ v: [Float]) -> [Float] {
        let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0 else { return v }
        return v.map { $0 / norm }
    }

    /// The normalized mean of normalized embeddings.
    static func centroid(_ embeddings: [[Float]]) -> [Float] {
        guard let first = embeddings.first else { return [] }
        var sum = [Float](repeating: 0, count: first.count)
        for e in embeddings.map(normalized) where e.count == sum.count {
            for i in sum.indices { sum[i] += e[i] }
        }
        return normalized(sum)
    }

    /// Moves a voiceprint toward a newly confirmed sample of the same voice; `weight` is the new sample's share.
    static func blend(_ voiceprint: [Float], toward sample: [Float], weight: Float) -> [Float] {
        guard voiceprint.count == sample.count else { return voiceprint }
        let a = normalized(voiceprint)
        let b = normalized(sample)
        return normalized(a.indices.map { a[$0] * (1 - weight) + b[$0] * weight })
    }

    // MARK: Enrollment

    enum EnrollmentProblem: Error, Equatable {
        /// Fewer phrases than `minUsablePhrases` agree with each other.
        case notEnoughConsistentPhrases(usable: Int)
    }

    /// Picks the phrases that sound like the same person and returns the speaker's voiceprint.
    static func enrollmentCentroid(phraseEmbeddings: [[Float]], settings: Settings = .init()) throws -> [Float] {
        guard phraseEmbeddings.count >= settings.minUsablePhrases else {
            throw EnrollmentProblem.notEnoughConsistentPhrases(usable: phraseEmbeddings.count)
        }
        var kept = phraseEmbeddings
        // Drop the phrase least like the others while any phrase falls below the consistency limit.
        while kept.count > settings.minUsablePhrases - 1 {
            let scores = kept.indices.map { i -> Float in
                var others = kept
                others.remove(at: i)
                return cosineSimilarity(kept[i], centroid(others))
            }
            guard let worst = scores.indices.min(by: { scores[$0] < scores[$1] }),
                scores[worst] < settings.minPhraseConsistency
            else { break }
            kept.remove(at: worst)
        }
        guard kept.count >= settings.minUsablePhrases else {
            throw EnrollmentProblem.notEnoughConsistentPhrases(usable: kept.count)
        }
        return centroid(kept)
    }

    /// A voiceprint from whatever phrases are usable, so enrollment never dead-ends. It is strong when enough
    /// phrases agree, and weak (to be refined by taps during conversation) otherwise. Nil only with no phrases.
    static func forgivingVoiceprint(
        phraseEmbeddings: [[Float]], settings: Settings = .init()
    ) -> (voiceprint: [Float], isStrong: Bool)? {
        guard !phraseEmbeddings.isEmpty else { return nil }
        if let strong = try? enrollmentCentroid(phraseEmbeddings: phraseEmbeddings, settings: settings) {
            return (strong, true)
        }
        return (centroid(phraseEmbeddings), false)
    }

    // MARK: Identification

    struct Match: Equatable, Sendable {
        let speaker: Int
        let similarity: Float
    }

    /// The enrolled speaker whose voiceprint clearly matches `embedding`, or nil when no voice is a clear match.
    static func bestMatch(
        for embedding: [Float], voiceprints: [Int: [Float]], settings: Settings = .init()
    ) -> Match? {
        bestMatch(scores: voiceprints.mapValues { cosineSimilarity(embedding, $0) }, settings: settings)
    }

    /// The clear winner among per-speaker similarities, or nil when no voice is a clear match.
    static func bestMatch(scores: [Int: Float], settings: Settings = .init()) -> Match? {
        let ranked = scores.map { Match(speaker: $0.key, similarity: $0.value) }
            .sorted { $0.similarity > $1.similarity }
        guard let best = ranked.first, best.similarity >= settings.minSimilarity else { return nil }
        if ranked.count > 1, best.similarity - ranked[1].similarity < settings.minMargin { return nil }
        return best
    }

    /// How far the best similarity leads the second best; the best similarity itself when only one speaker exists.
    static func margin(of match: Match, in scores: [Int: Float]) -> Float {
        let others = scores.filter { $0.key != match.speaker }.values
        return match.similarity - (others.max() ?? 0)
    }

    /// The voiceprint nudged toward a confidently matched live sample, or nil when the sample is not confident enough
    /// or the nudge would drift too far from the enrollment voiceprint.
    static func adapted(
        _ voiceprint: [Float], anchor: [Float], toward sample: [Float], similarity: Float, margin: Float,
        settings: Settings = .init()
    ) -> [Float]? {
        guard similarity >= settings.adaptMinSimilarity, margin >= settings.adaptMinMargin else { return nil }
        let nudged = blend(voiceprint, toward: sample, weight: settings.adaptWeight)
        guard cosineSimilarity(nudged, anchor) >= settings.maxDriftSimilarity else { return nil }
        return nudged
    }

    /// Turns per-window results into speaker changes, ignoring one-off flickers.
    struct LiveDecider: Sendable {
        enum Window: Equatable {
            /// Too little speech in the window to judge; keeps the current speaker.
            case silence
            /// Speech that clearly matches an enrolled speaker.
            case matched(Int)
            /// Speech that matches nobody clearly.
            case unmatched
        }

        let settings: Settings
        private(set) var active: Int?
        private var candidate: Int?
        private var candidateStart: Double = 0
        private var candidateCount = 0
        private var unmatchedCount = 0
        private var unmatchedStart: Double = 0

        init(settings: Settings = .init()) {
            self.settings = settings
        }

        /// Feeds one window; `speechStart` is when speech in the window began. Returns the new active speaker and
        /// the time it started talking when the active speaker changes, otherwise nil.
        mutating func update(_ window: Window, speechStart: Double) -> (speaker: Int?, time: Double)? {
            switch window {
            case .silence:
                return nil
            case .unmatched:
                candidate = nil
                candidateCount = 0
                if unmatchedCount == 0 { unmatchedStart = speechStart }
                unmatchedCount += 1
                guard active != nil, unmatchedCount >= settings.windowsToUnknown else { return nil }
                active = nil
                return (nil, unmatchedStart)
            case .matched(let speaker):
                unmatchedCount = 0
                if speaker == active {
                    candidate = nil
                    candidateCount = 0
                    return nil
                }
                if speaker == candidate {
                    candidateCount += 1
                } else {
                    candidate = speaker
                    candidateStart = speechStart
                    candidateCount = 1
                }
                guard candidateCount >= settings.windowsToSwitch else { return nil }
                active = speaker
                candidate = nil
                candidateCount = 0
                return (speaker, candidateStart)
            }
        }

        /// Makes `speaker` active without waiting for agreeing windows, for example after a tap.
        mutating func force(_ speaker: Int?) {
            self = LiveDecider(settings: settings)
            active = speaker
        }

        mutating func reset() {
            self = LiveDecider(settings: settings)
        }
    }
}

/// Finds which parts of 16 kHz audio contain speech. The loudness limit adapts to the room: a frame counts as speech
/// when it is clearly louder than the background noise in the same clip. Pure Swift so it can be unit tested.
nonisolated enum SpeechGate {
    static let sampleRate = 16_000.0
    /// 20 ms analysis frames.
    static let frameLength = 320
    /// Speech must be this many dB above the clip's background noise.
    static let marginAboveNoiseDB: Float = 10
    /// The speech limit never drops below this, so near-silence is never speech.
    static let lowestThresholdDB: Float = -65
    /// The speech limit never rises above this, so a clip that is all speech keeps its speech.
    static let highestThresholdDB: Float = -40
    /// A clip whose loudest frames are below this is too quiet to use.
    static let tooQuietPeakDB: Float = -50
    /// Audio whose loud frames (90th percentile) are less than this above its quiet frames (10th) is steady noise.
    static let minSpeechSpreadDB: Float = 6

    /// Loudness of each 20 ms frame, in dB relative to full scale.
    static func frameLevels(_ samples: [Float]) -> [Float] {
        stride(from: 0, to: samples.count - frameLength + 1, by: frameLength).map { start in
            var sum: Float = 0
            for s in samples[start..<start + frameLength] { sum += s * s }
            return 20 * log10(max((sum / Float(frameLength)).squareRoot(), 1e-9))
        }
    }

    /// The loudness above which a frame counts as speech: background noise (the 10th-percentile frame) plus a margin.
    /// When that finds almost no speech in audible audio, such as a clip that is speech from start to end, the
    /// limit falls back to `tooQuietPeakDB`. Audio with an almost steady level, such as fan or room noise, has no
    /// speech at all, because speech always rises and falls with syllables and words.
    static func threshold(levels: [Float]) -> Float {
        guard !levels.isEmpty else { return highestThresholdDB }
        let sorted = levels.sorted()
        let noise = sorted[sorted.count / 10]
        let spread = sorted[min(sorted.count - 1, sorted.count * 90 / 100)] - noise
        guard spread >= minSpeechSpreadDB else { return .infinity }
        let adaptive = min(max(noise + marginAboveNoiseDB, lowestThresholdDB), highestThresholdDB)
        let loudFrames = levels.filter { $0 > adaptive }.count
        let voiceLevel = sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
        if loudFrames * 10 < levels.count, voiceLevel >= tooQuietPeakDB {
            return min(adaptive, tooQuietPeakDB)
        }
        return adaptive
    }

    /// One flag per 20 ms frame: true when the frame is speech.
    static func speechFrames(_ samples: [Float]) -> [Bool] {
        let levels = frameLevels(samples)
        let limit = threshold(levels: levels)
        return levels.map { $0 > limit }
    }

    static func speechSeconds(_ samples: [Float]) -> Double {
        Double(speechFrames(samples).filter { $0 }.count * frameLength) / sampleRate
    }

    /// Only the speech frames, joined and brought to a standard loudness, so pauses and mic distance matter less.
    static func speechOnly(_ samples: [Float]) -> [Float] {
        var out: [Float] = []
        for (i, isSpeech) in speechFrames(samples).enumerated() where isSpeech {
            out.append(contentsOf: samples[i * frameLength..<(i + 1) * frameLength])
        }
        return normalizedLoudness(out)
    }

    /// Scales audio to about -20 dB RMS, limited so peaks never clip.
    static func normalizedLoudness(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty else { return samples }
        let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
        let peak = samples.reduce(0) { max($0, abs($1)) }
        guard rms.isFinite, rms > 1e-6, peak.isFinite, peak > 0 else { return samples }
        let gain = min(0.1 / rms, 0.99 / peak)
        return samples.map { $0 * gain }
    }

    /// Seconds from the start of `samples` to the first speech frame, or nil when there is none.
    static func firstSpeechOffset(_ samples: [Float]) -> Double? {
        speechFrames(samples).firstIndex(of: true).map { Double($0 * frameLength) / sampleRate }
    }

    /// How usable one enrollment phrase is, for feedback right after it is recorded.
    struct PhraseQuality: Equatable, Sendable {
        enum Verdict: Equatable, Sendable {
            case good
            /// The voice was too quiet; move closer or speak up.
            case tooQuiet
            /// Too little speech; read the whole phrase.
            case tooShort
        }

        let verdict: Verdict
        let speechSeconds: Double
        /// Loudness of the loudest 5% of frames, in dB relative to full scale.
        let voiceLevelDB: Float
    }

    static func quality(of samples: [Float], minSpeechSeconds: Double) -> PhraseQuality {
        let levels = frameLevels(samples).sorted()
        let voiceLevel = levels.isEmpty ? -120 : levels[min(levels.count - 1, levels.count * 95 / 100)]
        let speech = speechSeconds(samples)
        let verdict: PhraseQuality.Verdict =
            voiceLevel < tooQuietPeakDB ? .tooQuiet : speech < minSpeechSeconds ? .tooShort : .good
        return PhraseQuality(verdict: verdict, speechSeconds: speech, voiceLevelDB: voiceLevel)
    }
}
