import Combine
import Foundation
import SwiftUI

/// High-contrast colors that stay distinct for common kinds of color blindness.
let speakerColors: [Color] = [
    Color(red: 0.00, green: 0.45, blue: 0.70),  // blue
    Color(red: 0.90, green: 0.45, blue: 0.00),  // orange
    Color(red: 0.55, green: 0.25, blue: 0.65),  // purple
    Color(red: 0.00, green: 0.55, blue: 0.35),  // green
]

/// A person added with "Add speaker". `slot` picks their color and is the id the voice recognizer uses.
struct Speaker: Codable, Identifiable, Equatable {
    let slot: Int
    var name: String
    var id: Int { slot }
    var color: Color { speakerColors[slot % speakerColors.count] }
}

/// The people added to CaptionPad, saved between launches.
@MainActor
final class SpeakerRoster: ObservableObject {
    static let maxSpeakers = 4
    private static let storageKey = "speakerRoster"

    @Published private(set) var speakers: [Speaker] = []

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
            let saved = try? JSONDecoder().decode([Speaker].self, from: data)
        {
            speakers = saved
        }
    }

    var isFull: Bool { speakers.count >= Self.maxSpeakers }

    /// The lowest free slot, or nil when four people are already added.
    var nextFreeSlot: Int? {
        (0..<Self.maxSpeakers).first { slot in !speakers.contains { $0.slot == slot } }
    }

    func speaker(slot: Int) -> Speaker? {
        speakers.first { $0.slot == slot }
    }

    func name(for slot: Int) -> String {
        speaker(slot: slot)?.name ?? "Speaker \(slot + 1)"
    }

    func add(_ speaker: Speaker) {
        speakers.removeAll { $0.slot == speaker.slot }
        speakers.append(speaker)
        save()
    }

    func rename(slot: Int, to name: String) {
        guard let index = speakers.firstIndex(where: { $0.slot == slot }) else { return }
        speakers[index].name = name
        save()
    }

    func remove(slot: Int) {
        speakers.removeAll { $0.slot == slot }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(speakers) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}
