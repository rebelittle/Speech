import AVFoundation

/// Tells enrolled people apart by voice. Every buffer is 16 kHz, mono, Float32, non-interleaved.
nonisolated protocol SpeakerRecognizing: AnyObject, Sendable {
    /// Downloads and loads the voice model; needs internet the first time only.
    func prepare() async throws
    /// Enrolled speaker slots (0...3), in enrollment order.
    var enrolledSpeakers: [Int] { get }
    /// Adds one prompted phrase (about 4 seconds) of a new speaker's voice.
    func addEnrollmentAudio(_ buffer: AVAudioPCMBuffer, speaker: Int) throws
    /// Completes enrollment after the last phrase; throws if more clean speech is needed.
    func finishEnrollment(speaker: Int) async throws
    func removeSpeaker(_ speaker: Int)
    /// Live audio while captioning, called on the audio thread. `time` is seconds since Start.
    func process(_ buffer: AVAudioPCMBuffer, time: Double)
    /// Fires from any thread when the active speaker changes; nil means unknown voice or silence.
    var onSpeakerChange: (@Sendable (_ speaker: Int?, _ time: Double) -> Void)? { get set }
    /// Clears live state at each Start while keeping enrollments.
    func resetLiveState()
}

extension SpeakerRecognizing {
    func prepare() async throws {}
}

/// The format of every buffer passed to a `SpeakerRecognizing`.
nonisolated let speakerAudioFormat = AVAudioFormat(
    commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false
)!

/// Used until voice recognition is available: accepts enrollments but never detects a speaker.
nonisolated final class NoSpeakerRecognizer: SpeakerRecognizing, @unchecked Sendable {
    private let lock = NSLock()
    private var speakers: [Int] = []

    var enrolledSpeakers: [Int] { lock.withLock { speakers } }
    var onSpeakerChange: (@Sendable (Int?, Double) -> Void)?

    func addEnrollmentAudio(_ buffer: AVAudioPCMBuffer, speaker: Int) throws {}

    func finishEnrollment(speaker: Int) async throws {
        lock.withLock { if !speakers.contains(speaker) { speakers.append(speaker) } }
    }

    func removeSpeaker(_ speaker: Int) {
        lock.withLock { speakers.removeAll { $0 == speaker } }
    }

    func process(_ buffer: AVAudioPCMBuffer, time: Double) {}

    func resetLiveState() {}
}
