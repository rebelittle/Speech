import AVFoundation
import Foundation

/// Recognizes up to four enrolled people by voice, entirely on the iPad.
///
/// Each person enrolls by saying a few short phrases. While listening, every half second the last two seconds of
/// audio are compared with the enrolled voiceprints, and `onSpeakerChange` fires when another enrolled person
/// clearly matches. Confident matches slowly adapt the voiceprint, never far from the enrolled one. `confirmSpeaker` (from
/// "<name> is talking now") makes that person active at once and teaches their voiceprint from what they say next.
nonisolated final class VoiceSpeakerRecognizer: SpeakerRecognizing, @unchecked Sendable {
    /// Whether the voice model can be used yet.
    enum ModelState: Equatable, Sendable {
        case notLoaded
        /// Downloading (first launch, about 94 MB) or loading.
        case loading
        case ready
        case failed(String)
    }

    static let maxSpeakers = 4
    static let sampleRate = 16_000.0
    /// Audio compared at each step, in seconds.
    static let windowSeconds = 2.0
    /// Time between comparisons, in seconds.
    static let hopSeconds = 0.5
    /// Speech needed in a window before it is compared, in seconds.
    static let minWindowSpeech = 0.6
    /// Speech needed in an enrollment phrase for it to count, in seconds.
    static let minPhraseSpeech = 1.0
    /// Speech windows after a tap that are used to teach the tapped voice.
    static let windowsTaughtPerTap = 3
    /// Seconds after a tap during which speech still counts as the tapped person's.
    static let teachingSeconds = 6.0

    private let embedder: FluidAudioEmbedder
    private let store: SpeakerProfileStore
    private let settings: SpeakerMatcher.Settings
    private let queue = DispatchQueue(label: "CaptionPad.VoiceSpeakerRecognizer", qos: .userInitiated)
    private let lock = NSLock()

    // Guarded by `lock`.
    private var state = ModelState.notLoaded
    private var loadTask: Task<Void, Error>?
    private var stateHandler: (@Sendable (ModelState) -> Void)?
    private var voiceprints: [Int: [Float]]
    /// Voiceprints as enrolled or taught by a person; passive learning never drifts far from these.
    private var anchors: [Int: [Float]]
    private var weakSpeakers: Set<Int> = []
    private var pendingPhrases: [Int: [[Float]]] = [:]
    private var changeHandler: (@Sendable (_ speaker: Int?, _ time: Double) -> Void)?
    private var scoresHandler: (@Sendable (_ scores: [Int: Float], _ time: Double) -> Void)?
    private var recent: [Float] = []
    private var recentEndTime = 0.0
    private var samplesSinceCompare = 0
    private var isComparing = false
    private var decider: SpeakerMatcher.LiveDecider
    private var teaching: (speaker: Int, since: Double, windowsLeft: Int)?
    /// Bumped on each reset so comparisons started before it are ignored.
    private var generation = 0

    init(
        embedder: FluidAudioEmbedder = FluidAudioEmbedder(),
        store: SpeakerProfileStore = .standard,
        settings: SpeakerMatcher.Settings = .init()
    ) {
        self.embedder = embedder
        self.store = store
        self.settings = settings
        self.voiceprints = store.load(modelID: embedder.modelID)
        self.anchors = voiceprints
        self.decider = SpeakerMatcher.LiveDecider(settings: settings)
    }

    // MARK: Model state

    var modelState: ModelState { lock.withLock { state } }

    /// Fires from any thread whenever `modelState` changes.
    var onModelStateChange: (@Sendable (ModelState) -> Void)? {
        get { lock.withLock { stateHandler } }
        set { lock.withLock { stateHandler = newValue } }
    }

    /// Downloads the voice model the first time (internet needed) and loads it. Calls made while a download is in
    /// progress wait for it; a call after a failure tries again.
    func prepare() async throws {
        let task: Task<Void, Error> = lock.withLock {
            if let loadTask { return loadTask }
            let task = Task { [embedder] in try await embedder.prepare() }
            loadTask = task
            return task
        }
        setState(.loading, unlessAlready: .ready)
        do {
            try await task.value
            setState(.ready)
        } catch {
            lock.withLock { loadTask = nil }
            setState(.failed(error.localizedDescription))
            throw error
        }
    }

    // MARK: SpeakerRecognizing

    var enrolledSpeakers: [Int] {
        lock.withLock { voiceprints.keys.sorted() }
    }

    /// Enrolled speakers whose voiceprint came from phrases that did not fully agree. Taps improve them.
    var weaklyEnrolledSpeakers: [Int] {
        lock.withLock { weakSpeakers.sorted() }
    }

    var onSpeakerChange: (@Sendable (_ speaker: Int?, _ time: Double) -> Void)? {
        get { lock.withLock { changeHandler } }
        set { lock.withLock { changeHandler = newValue } }
    }

    /// For tuning: fires after each compared window with every enrolled speaker's similarity (-1 to 1).
    var onScores: (@Sendable (_ scores: [Int: Float], _ time: Double) -> Void)? {
        get { lock.withLock { scoresHandler } }
        set { lock.withLock { scoresHandler = newValue } }
    }

    /// Judges one recorded phrase right away, so the person can repeat it if it was too quiet or too short.
    func phraseQuality(_ buffer: AVAudioPCMBuffer) throws -> SpeechGate.PhraseQuality {
        SpeechGate.quality(of: try Self.samples(from: buffer), minSpeechSeconds: Self.minPhraseSpeech)
    }

    func addEnrollmentAudio(_ buffer: AVAudioPCMBuffer, speaker: Int) throws {
        try Self.checkSlot(speaker)
        let samples = try Self.samples(from: buffer)
        lock.withLock { pendingPhrases[speaker, default: []].append(samples) }
    }

    /// Builds the voiceprint from the phrases added so far, waiting for the voice model if it is still loading.
    /// Throws only when no phrase had enough clear speech; then the phrases stay so more can be added.
    func finishEnrollment(speaker: Int) async throws {
        try Self.checkSlot(speaker)
        do {
            try await prepare()
        } catch {
            throw VoiceRecognitionError.modelNotReady
        }
        let phrases = lock.withLock { pendingPhrases[speaker] ?? [] }

        let result: (voiceprint: [Float], isStrong: Bool) = try await withCheckedThrowingContinuation { continuation in
            queue.async { [embedder, settings] in
                do {
                    let clips = phrases.filter { SpeechGate.speechSeconds($0) >= Self.minPhraseSpeech }
                        .map(SpeechGate.speechOnly)
                    let embeddings = try clips.map { try embedder.embedding(for: $0) }
                    guard
                        let result = SpeakerMatcher.forgivingVoiceprint(
                            phraseEmbeddings: embeddings, settings: settings
                        )
                    else { throw VoiceRecognitionError.notEnoughClearSpeech }
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        let snapshot = lock.withLock {
            voiceprints[speaker] = result.voiceprint
            anchors[speaker] = result.voiceprint
            if result.isStrong { weakSpeakers.remove(speaker) } else { weakSpeakers.insert(speaker) }
            pendingPhrases[speaker] = nil
            return voiceprints
        }
        try store.save(snapshot, modelID: embedder.modelID)
    }

    func removeSpeaker(_ speaker: Int) {
        let snapshot = lock.withLock {
            voiceprints[speaker] = nil
            anchors[speaker] = nil
            weakSpeakers.remove(speaker)
            pendingPhrases[speaker] = nil
            if teaching?.speaker == speaker { teaching = nil }
            return voiceprints
        }
        try? store.save(snapshot, modelID: embedder.modelID)
    }

    /// Call when someone taps a speaker during listening: that person becomes active now, and the next few
    /// seconds of their speech refine their voiceprint.
    func confirmSpeaker(_ speaker: Int, at time: Double) {
        lock.withLock {
            decider.force(speaker)
            guard voiceprints[speaker] != nil else { return }
            teaching = (speaker, time, Self.windowsTaughtPerTap)
        }
    }

    func process(_ buffer: AVAudioPCMBuffer, time: Double) {
        guard let samples = try? Self.samples(from: buffer) else { return }
        let windowLength = Int(Self.windowSeconds * Self.sampleRate)

        let job: (window: [Float], start: Double, generation: Int)? = lock.withLock {
            guard state == .ready, !voiceprints.isEmpty else { return nil }
            recent.append(contentsOf: samples)
            if recent.count > windowLength { recent.removeFirst(recent.count - windowLength) }
            recentEndTime = time + Double(samples.count) / Self.sampleRate
            samplesSinceCompare += samples.count
            guard !isComparing, samplesSinceCompare >= Int(Self.hopSeconds * Self.sampleRate),
                recent.count >= Int(Self.sampleRate)
            else { return nil }
            isComparing = true
            samplesSinceCompare = 0
            return (recent, recentEndTime - Double(recent.count) / Self.sampleRate, generation)
        }
        guard let job else { return }
        queue.async { [weak self] in self?.compare(job.window, start: job.start, generation: job.generation) }
    }

    func resetLiveState() {
        lock.withLock {
            recent = []
            recentEndTime = 0
            samplesSinceCompare = 0
            decider.reset()
            teaching = nil
            generation += 1
        }
    }

    // MARK: Private

    private func setState(_ newState: ModelState, unlessAlready skip: ModelState? = nil) {
        let handler: (@Sendable (ModelState) -> Void)? = lock.withLock {
            guard state != newState, state != skip else { return nil }
            state = newState
            return stateHandler
        }
        handler?(newState)
    }

    /// Waits until every comparison queued so far has finished. For tests that feed audio faster than real time.
    func waitUntilIdle() {
        queue.sync {}
    }

    /// Runs on `queue`: scores one window, learns from it, and reports a settled speaker change.
    private func compare(_ window: [Float], start: Double, generation job: Int) {
        let prints = lock.withLock { voiceprints }
        let end = start + Double(window.count) / Self.sampleRate
        var embedding: [Float]?
        var scores: [Int: Float] = [:]
        var match: SpeakerMatcher.Match?
        let result: SpeakerMatcher.LiveDecider.Window
        if SpeechGate.speechSeconds(window) < Self.minWindowSpeech {
            result = .silence
        } else if let found = try? embedder.embedding(for: SpeechGate.speechOnly(window)) {
            embedding = found
            scores = prints.mapValues { SpeakerMatcher.cosineSimilarity(found, $0) }
            match = SpeakerMatcher.bestMatch(scores: scores, settings: settings)
            if let match {
                result = .matched(match.speaker)
            } else {
                result = .unmatched
            }
        } else {
            result = .silence
        }
        // A new voice usually starts about a second before the end of the first window it wins.
        let speechStart = max(start + (SpeechGate.firstSpeechOffset(window) ?? 0), end - 1.0)

        var change: (speaker: Int?, time: Double)?
        var onChange: (@Sendable (Int?, Double) -> Void)?
        var onScores: (@Sendable ([Int: Float], Double) -> Void)?
        var learned: [Int: [Float]]?
        lock.withLock {
            isComparing = false
            guard job == generation else { return }
            onScores = scoresHandler
            // A tap teaches only from speech that follows within a few seconds.
            if let lesson = teaching, end > lesson.since + Self.teachingSeconds { teaching = nil }
            if let lesson = teaching {
                // Speech after a tap belongs to the tapped person; weak voiceprints learn faster.
                guard let embedding, start >= lesson.since - 0.25, let current = voiceprints[lesson.speaker] else {
                    return
                }
                let weight: Float = weakSpeakers.contains(lesson.speaker) ? 0.3 : 0.1
                let taught = SpeakerMatcher.blend(current, toward: embedding, weight: weight)
                voiceprints[lesson.speaker] = taught
                anchors[lesson.speaker] = taught
                teaching = lesson.windowsLeft > 1 ? (lesson.speaker, lesson.since, lesson.windowsLeft - 1) : nil
                learned = voiceprints
                return
            }
            change = decider.update(result, speechStart: speechStart)
            onChange = changeHandler
            // Confident windows from the settled speaker slowly follow how their voice sounds today.
            if let match, let embedding, decider.active == match.speaker,
                let current = voiceprints[match.speaker], let anchor = anchors[match.speaker],
                let nudged = SpeakerMatcher.adapted(
                    current, anchor: anchor, toward: embedding, similarity: match.similarity,
                    margin: SpeakerMatcher.margin(of: match, in: scores), settings: settings
                )
            {
                voiceprints[match.speaker] = nudged
            }
        }
        if !scores.isEmpty { onScores?(scores, end) }
        if let change { onChange?(change.speaker, change.time) }
        if let learned { try? store.save(learned, modelID: embedder.modelID) }
    }

    private static func checkSlot(_ speaker: Int) throws {
        guard (0..<maxSpeakers).contains(speaker) else { throw VoiceRecognitionError.speakerOutOfRange }
    }

    /// Copies samples out of a 16 kHz mono Float32 buffer; other formats are rejected rather than misread.
    private static func samples(from buffer: AVAudioPCMBuffer) throws -> [Float] {
        let format = buffer.format
        guard format.sampleRate == sampleRate, format.channelCount == 1, let data = buffer.floatChannelData else {
            throw VoiceRecognitionError.unsupportedAudio
        }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
    }
}

nonisolated enum VoiceRecognitionError: LocalizedError, Equatable {
    case modelNotReady
    case speakerOutOfRange
    case unsupportedAudio
    case notEnoughClearSpeech

    var errorDescription: String? {
        switch self {
        case .modelNotReady:
            return "The voice model could not be downloaded. Connect to Wi-Fi and try again."
        case .speakerOutOfRange:
            return "Only four speakers can be added."
        case .unsupportedAudio:
            return "The voice audio was not in the expected format."
        case .notEnoughClearSpeech:
            return "That was hard to hear clearly. Please say one more phrase, a little closer to the iPad."
        }
    }
}
