import AVFoundation

/// Records one enrollment phrase from the microphone as a single 16 kHz mono Float32 buffer.
nonisolated final class PhraseRecorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var recorded: AVAudioPCMBuffer?
    private var level: Float = 0

    /// Recent loudness from 0 to 1, for a level meter.
    var currentLevel: Float { lock.withLock { level } }

    func start(maxSeconds: Double) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        // A device with no microphone reports an empty format, and tapping it would crash.
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw RecorderError.noMicrophone
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: speakerAudioFormat),
            let buffer = AVAudioPCMBuffer(
                pcmFormat: speakerAudioFormat,
                frameCapacity: AVAudioFrameCount(maxSeconds * speakerAudioFormat.sampleRate)
            )
        else {
            throw RecorderError.unsupportedFormat
        }
        lock.withLock {
            self.converter = converter
            self.recorded = buffer
            self.level = 0
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] chunk, _ in
            self?.append(chunk)
        }
        engine.prepare()
        try engine.start()
    }

    /// Stops recording and returns the phrase audio.
    func stop() -> AVAudioPCMBuffer? {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return lock.withLock {
            defer { recorded = nil }
            return recorded
        }
    }

    private func append(_ chunk: AVAudioPCMBuffer) {
        guard let converted = convertToSpeakerFormat(chunk, converter: lock.withLock({ converter })),
            let source = converted.floatChannelData?[0]
        else { return }
        lock.withLock {
            guard let recorded, let target = recorded.floatChannelData?[0] else { return }
            let room = Int(recorded.frameCapacity - recorded.frameLength)
            let count = min(room, Int(converted.frameLength))
            guard count > 0 else { return }
            (target + Int(recorded.frameLength)).update(from: source, count: count)
            recorded.frameLength += AVAudioFrameCount(count)

            var sumSquares: Float = 0
            for i in 0..<count { sumSquares += source[i] * source[i] }
            let rms = (sumSquares / Float(count)).squareRoot()
            level = min(1, rms * 8)
        }
    }

    enum RecorderError: LocalizedError {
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

/// Converts any microphone buffer to `speakerAudioFormat` with the given converter.
nonisolated func convertToSpeakerFormat(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter?) -> AVAudioPCMBuffer? {
    guard let converter else { return nil }
    let ratio = speakerAudioFormat.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
    guard let output = AVAudioPCMBuffer(pcmFormat: speakerAudioFormat, frameCapacity: capacity) else { return nil }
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
