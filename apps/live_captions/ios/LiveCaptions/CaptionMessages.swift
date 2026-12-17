import Foundation

/// Text the caption server reports for one speaker's box.
struct SpeakerCaption: Decodable, Equatable {
    let speaker: Int
    let lines: [String]
    let lastSpoke: Double

    enum CodingKeys: String, CodingKey {
        case speaker
        case lines
        case lastSpoke = "last_spoke"
    }
}

/// Any message the caption server sends; see apps/live_captions/README.md for the protocol.
struct ServerMessage: Decodable {
    let type: String
    let speakers: [SpeakerCaption]?
    let maxSpeakers: Int?
    let message: String?

    enum CodingKeys: String, CodingKey {
        case type
        case speakers
        case maxSpeakers = "max_speakers"
        case message
    }
}

enum CaptionProtocol {
    static let sampleRate = 16_000.0
    static let startMessage = #"{"type": "start", "sample_rate": 16000, "format": "pcm_s16le"}"#
}
