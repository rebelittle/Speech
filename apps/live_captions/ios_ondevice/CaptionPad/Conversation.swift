import Foundation

/// One stretch of speech by one person.
struct Utterance: Identifiable, Equatable {
    let id = UUID()
    let speaker: Int
    var text: String
}

/// Records who was marked as talking at each moment of the recording.
struct SpeakerTimeline {
    private var switches: [(time: Double, speaker: Int)] = [(0, 0)]

    mutating func reset(to speaker: Int) {
        switches = [(0, speaker)]
    }

    mutating func switchSpeaker(to speaker: Int, at time: Double) {
        switches.append((time, speaker))
    }

    /// The speaker marked as talking at `time` seconds into the recording.
    func speaker(at time: Double) -> Int {
        switches.last(where: { $0.time <= time })?.speaker ?? switches[0].speaker
    }
}

/// The transcript so far, grouped into one bubble per turn.
struct Conversation {
    private(set) var utterances: [Utterance] = []

    /// Adds finished text; text from the same person as the last bubble joins that bubble.
    mutating func appendFinal(_ text: String, speaker: Int) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if var last = utterances.last, last.speaker == speaker {
            last.text += " " + trimmed
            utterances[utterances.count - 1] = last
        } else {
            utterances.append(Utterance(speaker: speaker, text: trimmed))
        }
    }

    mutating func clear() {
        utterances = []
    }
}
