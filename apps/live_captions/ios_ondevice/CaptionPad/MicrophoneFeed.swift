import AVFoundation
import Speech

/// Streams microphone audio, converted to the speech model's format, into a SpeechAnalyzer input stream.
/// Not tied to the main actor because the audio callback runs on a real-time audio thread.
nonisolated final class MicrophoneFeed: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var speakerConverter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var framesFed: Int64 = 0

    /// Receives the same audio as 16 kHz mono Float32, with its start time in seconds, on the audio thread.
    var onSpeakerAudio: (@Sendable (AVAudioPCMBuffer, Double) -> Void)?

    /// Seconds of audio sent to the speech model since `start`; result times use the same clock.
    var secondsFed: Double {
        lock.withLock {
            guard let targetFormat else { return 0 }
            return Double(framesFed) / targetFormat.sampleRate
        }
    }

    func start(format: AVAudioFormat, into builder: AsyncStream<AnalyzerInput>.Continuation) throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        // A device with no microphone reports an empty format, and tapping it would crash.
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw MicrophoneError.noMicrophone
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: format) else {
            throw MicrophoneError.unsupportedFormat
        }
        let speakerConverter = AVAudioConverter(from: inputFormat, to: speakerAudioFormat)
        lock.withLock {
            self.converter = converter
            self.speakerConverter = speakerConverter
            self.targetFormat = format
            self.framesFed = 0
        }

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            guard let self, let converted = self.convert(buffer) else { return }
            let startTime = self.secondsFed
            self.lock.withLock { self.framesFed += Int64(converted.frameLength) }
            builder.yield(AnalyzerInput(buffer: converted))
            if let onSpeakerAudio = self.onSpeakerAudio,
                let speakerBuffer = convertToSpeakerFormat(buffer, converter: self.lock.withLock({ self.speakerConverter }))
            {
                onSpeakerAudio(speakerBuffer, startTime)
            }
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter, let targetFormat else { return nil }
        if buffer.format == targetFormat { return buffer }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }

        var delivered = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if delivered {
                inputStatus.pointee = .noDataNow
                return nil
            }
            delivered = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return output
    }

    enum MicrophoneError: LocalizedError {
        case unsupportedFormat
        case noMicrophone
        var errorDescription: String? {
            switch self {
            case .unsupportedFormat: "This iPad's microphone format is not supported."
            case .noMicrophone: "No microphone was found."
            }
        }
    }
}
