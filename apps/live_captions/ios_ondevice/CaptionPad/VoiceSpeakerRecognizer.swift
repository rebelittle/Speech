import AVFoundation
import Foundation

/// Recognizes up to four enrolled people by voice, entirely on the iPad.
///
/// Each person enrolls by saying a few short phrases. While listening, every half second the last two seconds of
/// audio are compared with the enrolled voiceprints, and `onSpeakerChange` fires once the same person wins twice in
/// a row. Call `prepare()` once at launch; until it finishes, enrollment throws and live audio is ignored.
nonisolated final class VoiceSpeakerRecognizer: SpeakerRecognizing, @unchecked Sendable {
    static let maxSpeakers = 4
    static let sampleRate = 16_000.0
    /// Audio compared at each step, in seconds.
    static let windowSeconds = 2.0
    /// Time between comparisons, in seconds.
    static let hopSeconds = 0.5
    /// Speech needed in a window before it is compared, in seconds.
    static let minWindowSpeech = 0.8
    /// Speech needed in an enrollment phrase for it to count, in seconds.
    static let minPhraseSpeech = 1.5

    private let embedder: FluidAudioEmbedder
    private let store: SpeakerProfileStore
    private let settings: SpeakerMatcher.Settings
    private let queue = DispatchQueue(label: "CaptionPad.VoiceSpeakerRecognizer", qos: .userInitiated)
    private let lock = NSLock()

    // Guarded by `lock`.
    private var isReady = false
    private var voiceprints: [Int: [Float]]
    private var pendingPhrases: [Int: [[Float]]] = [:]
    private var changeHandler: (@Sendable (_ speaker: Int?, _ time: Double) -> Void)?
    private var recent: [Float] = []
    private var recentEndTime = 0.0
    private var samplesSinceCompare = 0
    private var isComparing = false
    private var decider: SpeakerMatcher.LiveDecider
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
        self.decider = SpeakerMatcher.LiveDecider(settings: settings)
    }

    /// Downloads the voice model the first time (internet needed) and loads it. Safe to call more than once.
    func prepare() async throws {
        if lock.withLock({ isReady }) { return }
        try await embedder.prepare()
        lock.withLock { isReady = true }
    }

    // MARK: SpeakerRecognizing

    var enrolledSpeakers: [Int] {
        lock.withLock { voiceprints.keys.sorted() }
    }

    var onSpeakerChange: (@Sendable (_ speaker: Int?, _ time: Double) -> Void)? {
        get { lock.withLock { changeHandler } }
        set { lock.withLock { changeHandler = newValue } }
    }

    func addEnrollmentAudio(_ buffer: AVAudioPCMBuffer, speaker: Int) throws {
        try Self.checkSlot(speaker)
        let samples = try Self.samples(from: buffer)
        lock.withLock { pendingPhrases[speaker, default: []].append(samples) }
    }

    func finishEnrollment(speaker: Int) async throws {
        try Self.checkSlot(speaker)
        let (ready, phrases) = lock.withLock { (isReady, pendingPhrases[speaker] ?? []) }
        guard ready else { throw VoiceRecognitionError.modelNotReady }

        let voiceprint: [Float] = try await withCheckedThrowingContinuation { continuation in
            queue.async { [embedder, settings] in
                do {
                    let clips = phrases.map(SpeechGate.speechOnly).filter {
                        Double($0.count) / Self.sampleRate >= Self.minPhraseSpeech
                    }
                    let embeddings = try clips.map { try embedder.embedding(for: $0) }
                    let result = try SpeakerMatcher.enrollmentCentroid(phraseEmbeddings: embeddings, settings: settings)
                    continuation.resume(returning: result)
                } catch is SpeakerMatcher.EnrollmentProblem {
                    continuation.resume(throwing: VoiceRecognitionError.notEnoughClearSpeech)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        // Phrases stay pending after a failure so one more phrase can be added and enrollment retried.
        let snapshot = lock.withLock {
            voiceprints[speaker] = voiceprint
            pendingPhrases[speaker] = nil
            return voiceprints
        }
        try store.save(snapshot, modelID: embedder.modelID)
    }

    func removeSpeaker(_ speaker: Int) {
        let snapshot = lock.withLock {
            voiceprints[speaker] = nil
            pendingPhrases[speaker] = nil
            return voiceprints
        }
        try? store.save(snapshot, modelID: embedder.modelID)
    }

    func process(_ buffer: AVAudioPCMBuffer, time: Double) {
        guard let samples = try? Self.samples(from: buffer) else { return }
        let windowLength = Int(Self.windowSeconds * Self.sampleRate)

        let job: (window: [Float], start: Double, generation: Int)? = lock.withLock {
            guard isReady, !voiceprints.isEmpty else { return nil }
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
            generation += 1
        }
    }

    // MARK: Private

    /// Runs on `queue`: scores one window and reports a speaker change if it settles one.
    private func compare(_ window: [Float], start: Double, generation job: Int) {
        let prints = lock.withLock { voiceprints }
        let result: SpeakerMatcher.LiveDecider.Window
        if SpeechGate.speechSeconds(window) < Self.minWindowSpeech {
            result = .silence
        } else if let embedding = try? embedder.embedding(for: SpeechGate.speechOnly(window)) {
            if let match = SpeakerMatcher.bestMatch(for: embedding, voiceprints: prints, settings: settings) {
                result = .matched(match.speaker)
            } else {
                result = .unmatched
            }
        } else {
            result = .silence
        }
        // A new voice usually starts about a second before the end of the first window it wins.
        let end = start + Double(window.count) / Self.sampleRate
        let speechStart = max(start + (SpeechGate.firstSpeechOffset(window) ?? 0), end - 1.0)

        var change: (speaker: Int?, time: Double)?
        var handler: (@Sendable (Int?, Double) -> Void)?
        lock.withLock {
            isComparing = false
            guard job == generation else { return }
            change = decider.update(result, speechStart: speechStart)
            handler = changeHandler
        }
        if let change { handler?(change.speaker, change.time) }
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
            return "The voice model is still loading. Connect to Wi-Fi the first time and try again in a moment."
        case .speakerOutOfRange:
            return "Only four speakers can be added."
        case .unsupportedAudio:
            return "The voice audio was not in the expected format."
        case .notEnoughClearSpeech:
            return "That was hard to hear clearly. Please say one more phrase, a little closer to the iPad."
        }
    }
}
