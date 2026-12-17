import Foundation

/// One stretch of speech by one person; `speaker` is nil when nobody was identified.
struct Utterance: Identifiable, Equatable {
    let id = UUID()
    let speaker: Int?
    var text: String
}

/// Records who was talking at each moment of the recording, from taps or voice recognition.
struct SpeakerTimeline {
    private var switches: [(time: Double, speaker: Int?)] = [(0, nil)]

    mutating func reset(to speaker: Int?) {
        switches = [(0, speaker)]
    }

    mutating func switchSpeaker(to speaker: Int?, at time: Double) {
        // Voice recognition can report a change slightly in the past; keep the list in time order.
        let index = switches.lastIndex(where: { $0.time <= time }).map { $0 + 1 } ?? switches.count
        switches.insert((time, speaker), at: index)
    }

    /// The speaker talking at `time` seconds into the recording.
    func speaker(at time: Double) -> Int? {
        switches.last(where: { $0.time <= time })?.speaker ?? switches[0].speaker
    }
}

/// The transcript so far, grouped into one bubble per turn.
struct Conversation {
    private(set) var utterances: [Utterance] = []

    /// Adds finished text; text from the same person as the last bubble joins that bubble.
    mutating func appendFinal(_ text: String, speaker: Int?) {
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
