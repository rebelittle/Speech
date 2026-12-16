import FluidAudio
import Foundation

/// Turns a clip of one person's speech (16 kHz mono) into a voice embedding.
nonisolated protocol SpeakerEmbedding: AnyObject {
    /// Identifies the model; voiceprints saved with a different model are discarded.
    var modelID: String { get }
    func embedding(for samples: [Float]) throws -> [Float]
}

/// WeSpeaker voice embeddings on the Neural Engine via FluidAudio's Core ML models.
/// Not thread-safe: `prepare()` must finish before `embedding(for:)` is used, and then only from one queue.
nonisolated final class FluidAudioEmbedder: SpeakerEmbedding, @unchecked Sendable {
    let modelID = "fluidaudio-wespeaker-256"
    private let diarizer = DiarizerManager()

    /// Downloads the voice models the first time (internet needed), then loads them.
    func prepare() async throws {
        let models = try await DiarizerModels.downloadIfNeeded()
        diarizer.initialize(models: models)
    }

    func embedding(for samples: [Float]) throws -> [Float] {
        try diarizer.extractSpeakerEmbedding(from: samples)
    }
}
