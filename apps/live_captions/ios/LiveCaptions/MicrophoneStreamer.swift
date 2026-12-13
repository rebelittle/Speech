import AVFoundation

/// Captures the microphone and delivers 16 kHz mono 16-bit PCM chunks.
/// Not tied to the main actor because the audio callback runs on a real-time audio thread.
nonisolated final class MicrophoneStreamer: @unchecked Sendable {
    /// Called on the audio thread with little-endian 16-bit samples.
    var onChunk: (@Sendable (Data) -> Void)?

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: CaptionProtocol.sampleRate,
        channels: 1,
        interleaved: true
    )!

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        // Measurement mode turns off voice processing so the server hears every voice in the room evenly.
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw StreamerError.unsupportedInput
        }
        self.converter = converter

        // About 100 ms of audio per callback at 48 kHz.
        input.installTap(onBus: 0, bufferSize: 4800, format: inputFormat) { @Sendable [weak self] buffer, _ in
            self?.convertAndDeliver(buffer)
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func convertAndDeliver(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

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
        guard status != .error, output.frameLength > 0, let samples = output.int16ChannelData else { return }
        onChunk?(Data(bytes: samples[0], count: Int(output.frameLength) * MemoryLayout<Int16>.size))
    }

    enum StreamerError: LocalizedError {
        case unsupportedInput
        var errorDescription: String? { "This microphone format is not supported." }
    }
}
