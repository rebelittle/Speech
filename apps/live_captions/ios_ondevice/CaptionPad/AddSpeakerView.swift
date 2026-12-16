import AVFoundation
import SwiftUI

/// Short sentences with varied sounds, read aloud so the app can learn a new person's voice.
private let enrollmentPhrases = [
    "The quick brown fox jumps over the lazy dog.",
    "I love spending a sunny afternoon with my family.",
    "Please pass me a glass of water and a cookie.",
    "We watched the birds outside the window this morning.",
    "My favorite song always makes me want to dance.",
]
private let requiredPhrases = 3
private let secondsPerPhrase = 4.0

/// Adds one person: they type their name, then read short phrases aloud.
struct AddSpeakerView: View {
    let slot: Int
    let recognizer: any SpeakerRecognizing
    let onFinished: (Speaker) -> Void
    @Environment(\.dismiss) private var dismiss

    private enum Step: Equatable {
        case name
        case phrase(index: Int)
        case finishing
        case done
    }

    @State private var step: Step = .name
    @State private var name = ""
    @State private var phrasesNeeded = requiredPhrases
    @State private var isRecording = false
    @State private var progress = 0.0
    @State private var level: Float = 0
    @State private var message: String?
    @State private var recorder = PhraseRecorder()
    @FocusState private var nameFocused: Bool

    private var color: Color { speakerColors[slot % speakerColors.count] }

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                switch step {
                case .name: nameStep
                case .phrase(let index): phraseStep(index)
                case .finishing: ProgressView("Learning \(displayName)'s voice…").font(.title)
                case .done: doneStep
                }
                if let message {
                    Text(message).font(.title3).foregroundStyle(.red).multilineTextAlignment(.center)
                }
                Spacer()
            }
            .padding(32)
            .navigationTitle("Add speaker")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        _ = recorder.stop()
                        recognizer.removeSpeaker(slot)
                        dismiss()
                    }
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Speaker \(slot + 1)" : trimmed
    }

    private var nameStep: some View {
        VStack(spacing: 24) {
            Text("What is this person's name?").font(.largeTitle.bold())
            TextField("Name", text: $name)
                .font(.system(size: 40))
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .submitLabel(.next)
                .onSubmit(beginPhrases)
                .frame(maxWidth: 500)
            Button("Next", action: beginPhrases)
                .font(.title.bold())
                .buttonStyle(.borderedProminent)
                .tint(color)
        }
        .onAppear { nameFocused = true }
    }

    private func phraseStep(_ index: Int) -> some View {
        VStack(spacing: 24) {
            Text("\(displayName), please read this out loud").font(.title.bold())
            Text("Phrase \(index + 1) of \(phrasesNeeded)").font(.title3).foregroundStyle(.secondary)
            Text("\u{201C}\(enrollmentPhrases[index % enrollmentPhrases.count])\u{201D}")
                .font(.system(size: 44, weight: .semibold))
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: .infinity)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(color, lineWidth: 4))
            if isRecording {
                ProgressView(value: progress).tint(color).frame(maxWidth: 500)
                ProgressView(value: Double(level)).tint(.green).frame(maxWidth: 500)
                Text("Listening…").font(.title2)
            } else {
                Button {
                    Task { await recordPhrase(index) }
                } label: {
                    Label("Tap, then read", systemImage: "mic.fill").font(.title.bold())
                }
                .buttonStyle(.borderedProminent)
                .tint(color)
            }
        }
    }

    private var doneStep: some View {
        VStack(spacing: 24) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 80)).foregroundStyle(color)
            Text("\(displayName) is added").font(.largeTitle.bold())
            Button("Done") { dismiss() }
                .font(.title.bold())
                .buttonStyle(.borderedProminent)
                .tint(color)
        }
    }

    private func beginPhrases() {
        message = nil
        step = .phrase(index: 0)
    }

    private func recordPhrase(_ index: Int) async {
        message = nil
        guard await AVAudioApplication.requestRecordPermission() else {
            message = "Allow microphone access in Settings > Privacy & Security > Microphone."
            return
        }
        do {
            try recorder.start(maxSeconds: secondsPerPhrase)
        } catch {
            message = error.localizedDescription
            return
        }
        isRecording = true
        progress = 0
        let steps = 40
        for tick in 1...steps {
            try? await Task.sleep(for: .seconds(secondsPerPhrase / Double(steps)))
            progress = Double(tick) / Double(steps)
            level = recorder.currentLevel
        }
        isRecording = false
        guard let audio = recorder.stop() else {
            message = "Nothing was recorded. Please try again."
            return
        }
        do {
            try recognizer.addEnrollmentAudio(audio, speaker: slot)
        } catch {
            message = "\(error.localizedDescription) Please read it again."
            return
        }
        if index + 1 < phrasesNeeded {
            step = .phrase(index: index + 1)
        } else {
            await finish(lastIndex: index)
        }
    }

    private func finish(lastIndex: Int) async {
        step = .finishing
        do {
            try await recognizer.finishEnrollment(speaker: slot)
            onFinished(Speaker(slot: slot, name: displayName))
            step = .done
        } catch {
            // Ask for one more phrase, up to every phrase available.
            if phrasesNeeded < enrollmentPhrases.count {
                phrasesNeeded += 1
                message = "Almost there. \(error.localizedDescription) Please read one more."
                step = .phrase(index: lastIndex + 1)
            } else {
                message = "Could not learn this voice: \(error.localizedDescription)"
                step = .phrase(index: 0)
                phrasesNeeded = requiredPhrases
                recognizer.removeSpeaker(slot)
            }
        }
    }
}
