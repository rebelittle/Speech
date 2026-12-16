import SwiftUI

struct ContentView: View {
    @StateObject private var captioner = OnDeviceCaptioner(recognizer: VoiceSpeakerRecognizer())
    @StateObject private var roster = SpeakerRoster()
    @AppStorage("captionFontSize") private var fontSize = 36.0
    @State private var addingSlot: Int?
    @State private var removingSlot: Int?
    @State private var renamingSpeaker: Int?
    @State private var draftName = ""
    @State private var confirmingClear = false
    /// Hidden tuning view with live voice-match scores; triple-tap the status line to toggle it.
    @State private var showingScores = false

    var body: some View {
        VStack(spacing: 12) {
            topBar
            TranscriptView(
                utterances: captioner.conversation.utterances,
                liveText: captioner.liveText,
                liveSpeaker: captioner.liveSpeaker,
                fontSize: fontSize,
                name: roster.name(for:)
            )
            speakerBar
        }
        .sheet(item: $addingSlot.asIdentifiable) { item in
            AddSpeakerView(
                slot: item.id,
                recognizer: captioner.recognizer,
                voiceModelState: captioner.voiceModelState
            ) { speaker in
                roster.add(speaker)
            }
        }
        .confirmationDialog(
            "Remove \(roster.name(for: removingSlot ?? 0))?",
            isPresented: Binding(get: { removingSlot != nil }, set: { if !$0 { removingSlot = nil } }),
            presenting: removingSlot
        ) { slot in
            Button("Remove", role: .destructive) {
                captioner.recognizer.removeSpeaker(slot)
                roster.remove(slot: slot)
            }
        }
        .padding()
        .task { await captioner.prepare() }
        .alert("Who is this?", isPresented: isRenaming) {
            TextField("Name", text: $draftName)
            Button("Save") { saveName() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Clear the conversation?", isPresented: $confirmingClear) {
            Button("Clear", role: .destructive) { captioner.clearConversation() }
        }
    }

    private var topBar: some View {
        HStack(spacing: 16) {
            statusLabel
            Spacer()
            Button {
                fontSize = max(24, fontSize - 4)
            } label: {
                Image(systemName: "textformat.size.smaller")
            }
            .accessibilityLabel("Smaller text")
            Button {
                fontSize = min(80, fontSize + 4)
            } label: {
                Image(systemName: "textformat.size.larger")
            }
            .accessibilityLabel("Larger text")
            Button("Clear") { confirmingClear = true }
            startStopButton
        }
        .font(.title2)
    }

    @ViewBuilder
    private var startStopButton: some View {
        if captioner.status == .listening {
            Button("Stop") { Task { await captioner.stop() } }
                .buttonStyle(.borderedProminent)
                .tint(.red)
        } else {
            Button("Start") { Task { await captioner.start() } }
                .buttonStyle(.borderedProminent)
                .disabled(isPreparing)
        }
    }

    private var isPreparing: Bool {
        if case .preparing = captioner.status { return true }
        return false
    }

    private var statusLabel: some View {
        let (text, color): (String, Color) = {
            switch captioner.status {
            case .preparing(let message): return (message, .orange)
            case .ready: return ("Ready. Tap Start.", .secondary)
            case .listening: return ("Listening", .green)
            case .failed(let reason): return (reason, .red)
            }
        }()
        return VStack(alignment: .leading, spacing: 2) {
            Label(text, systemImage: "circle.fill")
                .foregroundStyle(color)
                .lineLimit(2)
            if let voiceStatus {
                Text(voiceStatus).font(.callout).foregroundStyle(.orange).lineLimit(2)
            }
            if showingScores {
                Text(scoresText).font(.callout.monospaced()).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 3) { showingScores.toggle() }
    }

    /// One box per added person, plus "Add speaker". The person talking fills in with their color automatically.
    /// Press and hold a person to rename or remove them.
    /// Voice model progress or problems; nil once voice matching is ready.
    private var voiceStatus: String? {
        if let problem = captioner.voiceProblem { return problem }
        switch captioner.voiceModelState {
        case .loading: return "Downloading the voice model. Keep Wi-Fi on…"
        case .failed(let reason): return "Voice matching is off: \(reason)"
        case .notLoaded, .ready: return nil
        }
    }

    private var scoresText: String {
        let parts = roster.speakers.map { speaker in
            let score = captioner.voiceScores[speaker.slot].map { String(format: "%.2f", $0) } ?? "–"
            return "\(speaker.name) \(score)"
        }
        return parts.isEmpty ? "No voice scores yet" : "Voice match: " + parts.joined(separator: "   ")
    }

    private var speakerBar: some View {
        HStack(spacing: 12) {
            ForEach(roster.speakers) { speaker in
                speakerButton(speaker)
            }
            if !roster.isFull {
                Button {
                    startAddingSpeaker()
                } label: {
                    Label("Add speaker", systemImage: "person.crop.circle.badge.plus")
                        .font(.system(size: 26, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: 90)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18)
                                .stroke(Color.secondary, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                        )
                }
                .disabled(captioner.status == .listening)
                .accessibilityHint("Type a name, then read a few short phrases so CaptionPad learns this voice.")
            }
        }
    }

    /// Shows one person; it fills in with their color automatically while the app hears their voice.
    private func speakerButton(_ speaker: Speaker) -> some View {
        let isCurrent = captioner.currentSpeaker == speaker.slot
        let isLearning = captioner.recognizer.weaklyEnrolledSpeakers.contains(speaker.slot)
        let subtitle = isCurrent ? "Talking" : (isLearning ? "Still learning voice" : " ")
        return VStack(spacing: 4) {
            Text(speaker.name).font(.system(size: 30, weight: .bold)).lineLimit(1)
            Text(subtitle).font(.headline)
        }
        .foregroundStyle(isCurrent ? .white : speaker.color)
        .frame(maxWidth: .infinity, minHeight: 90)
        .background(
            isCurrent ? speaker.color : speaker.color.opacity(0.12),
            in: RoundedRectangle(cornerRadius: 18)
        )
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(speaker.color, lineWidth: isCurrent ? 6 : 3))
        .scaleEffect(isCurrent ? 1.04 : 1)
        .animation(.easeInOut(duration: 0.2), value: isCurrent)
        .contentShape(RoundedRectangle(cornerRadius: 18))
        .contextMenu {
            if captioner.status == .listening {
                Button("\(speaker.name) is talking now", systemImage: "waveform") {
                    captioner.correctSpeaker(speaker.slot)
                }
            }
            Button("Rename", systemImage: "pencil") { beginRename(speaker.slot) }
            Button("Remove", systemImage: "trash", role: .destructive) { removingSlot = speaker.slot }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityHint("Lights up when \(speaker.name) is talking. Press and hold to rename or remove.")
    }

    private func startAddingSpeaker() {
        guard let slot = roster.nextFreeSlot else { return }
        addingSlot = slot
    }

    private func beginRename(_ slot: Int) {
        draftName = roster.name(for: slot)
        renamingSpeaker = slot
    }

    private func saveName() {
        guard let slot = renamingSpeaker else { return }
        let trimmed = draftName.trimmingCharacters(in: .whitespaces)
        roster.rename(slot: slot, to: trimmed.isEmpty ? "Speaker \(slot + 1)" : trimmed)
    }

    private var isRenaming: Binding<Bool> {
        Binding(
            get: { renamingSpeaker != nil },
            set: { if !$0 { renamingSpeaker = nil } }
        )
    }
}

/// The conversation as color-coded boxes, newest at the bottom, with words still being recognized shown faded.
struct TranscriptView: View {
    let utterances: [Utterance]
    let liveText: String
    let liveSpeaker: Int?
    let fontSize: Double
    let name: (Int) -> String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if utterances.isEmpty && liveText.isEmpty {
                        Text("Captions will appear here.")
                            .font(.system(size: fontSize))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(utterances) { utterance in
                        bubble(speaker: utterance.speaker, text: utterance.text, isLive: false)
                    }
                    if !liveText.isEmpty {
                        bubble(speaker: liveSpeaker, text: liveText, isLive: true)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.vertical, 8)
            }
            .onChange(of: utterances) { _, _ in scrollToBottom(proxy) }
            .onChange(of: liveText) { _, _ in scrollToBottom(proxy) }
        }
    }

    private func bubble(speaker: Int?, text: String, isLive: Bool) -> some View {
        let color = speaker.map { speakerColors[$0 % speakerColors.count] } ?? Color.gray
        return VStack(alignment: .leading, spacing: 6) {
            Text(speaker.map(name) ?? "Someone")
                .font(.system(size: fontSize * 0.6, weight: .bold))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: fontSize, weight: isLive ? .regular : .medium))
                .foregroundStyle(isLive ? .secondary : .primary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(color, lineWidth: 4))
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
    }
}

/// Lets an optional slot number drive `.sheet(item:)`.
struct SlotItem: Identifiable {
    let id: Int
}

extension Binding where Value == Int? {
    var asIdentifiable: Binding<SlotItem?> {
        Binding<SlotItem?>(
            get: { wrappedValue.map(SlotItem.init(id:)) },
            set: { wrappedValue = $0?.id }
        )
    }
}
