import Foundation

/// Saves enrolled voiceprints on the iPad so speakers stay enrolled between launches. Nothing leaves the device.
nonisolated struct SpeakerProfileStore: Sendable {
    struct Saved: Codable, Equatable {
        var modelID: String
        /// Speaker slot (0...3) as a string key, mapped to its voiceprint.
        var voiceprints: [String: [Float]]
    }

    let fileURL: URL

    static var standard: SpeakerProfileStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SpeakerProfileStore(fileURL: base.appendingPathComponent("CaptionPad/voiceprints.json"))
    }

    /// Voiceprints made with `modelID`; empty when none are saved or they came from another model.
    func load(modelID: String) -> [Int: [Float]] {
        guard let data = try? Data(contentsOf: fileURL),
            let saved = try? JSONDecoder().decode(Saved.self, from: data),
            saved.modelID == modelID
        else { return [:] }
        var result: [Int: [Float]] = [:]
        for (key, voiceprint) in saved.voiceprints {
            if let slot = Int(key) { result[slot] = voiceprint }
        }
        return result
    }

    func save(_ voiceprints: [Int: [Float]], modelID: String) throws {
        let saved = Saved(
            modelID: modelID,
            voiceprints: Dictionary(uniqueKeysWithValues: voiceprints.map { (String($0.key), $0.value) })
        )
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        #if os(iOS)
            let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
            let options: Data.WritingOptions = [.atomic]
        #endif
        try JSONEncoder().encode(saved).write(to: fileURL, options: options)
    }
}
