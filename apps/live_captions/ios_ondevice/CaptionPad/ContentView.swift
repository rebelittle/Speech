import SwiftUI

/// High-contrast colors that stay distinct for common kinds of color blindness.
let speakerColors: [Color] = [
    Color(red: 0.00, green: 0.45, blue: 0.70),  // blue
    Color(red: 0.90, green: 0.45, blue: 0.00),  // orange
    Color(red: 0.55, green: 0.25, blue: 0.65),  // purple
]

struct ContentView: View {
    @StateObject private var captioner = OnDeviceCaptioner()
    @AppStorage("captionFontSize") private var fontSize = 36.0
    @AppStorage("speakerName0") private var name0 = "Speaker 1"
    @AppStorage("speakerName1") private var name1 = "Speaker 2"
    @AppStorage("speakerName2") private var name2 = "Speaker 3"
    @State private var renamingSpeaker: Int?
    @State private var draftName = ""
    @State private var confirmingClear = false

    var body: some View {
        VStack(spacing: 12) {
            topBar
            TranscriptView(
                utterances: captioner.conversation.utterances,
                liveText: captioner.liveText,
                liveSpeaker: captioner.liveSpeaker,
                fontSize: fontSize,
                name: name(for:)
            )
            speakerBar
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
        return Label(text, systemImage: "circle.fill")
            .foregroundStyle(color)
            .lineLimit(2)
    }

    /// Big buttons for marking who is talking. Tap to switch; press and hold to rename.
    private var speakerBar: some View {
        HStack(spacing: 12) {
            ForEach(0..<speakerColors.count, id: \.self) { speaker in
                let isCurrent = captioner.currentSpeaker == speaker
                Button {
                    captioner.currentSpeaker = speaker
                } label: {
                    VStack(spacing: 4) {
                        Text(name(for: speaker))
                            .font(.system(size: 30, weight: .bold))
                        Text(isCurrent ? "Talking now" : "Tap when talking")
                            .font(.headline)
                    }
                    .foregroundStyle(isCurrent ? .white : speakerColors[speaker])
                    .frame(maxWidth: .infinity, minHeight: 90)
                    .background(
                        isCurrent ? speakerColors[speaker] : speakerColors[speaker].opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 18)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(speakerColors[speaker], lineWidth: 3))
                }
                .contextMenu {
                    Button("Rename", systemImage: "pencil") { beginRename(speaker) }
                }
                .accessibilityHint("Marks \(name(for: speaker)) as the person talking. Press and hold to rename.")
            }
        }
    }

    private func name(for speaker: Int) -> String {
        [name0, name1, name2][speaker]
    }

    private func beginRename(_ speaker: Int) {
        draftName = name(for: speaker)
        renamingSpeaker = speaker
    }

    private func saveName() {
        guard let speaker = renamingSpeaker else { return }
        let trimmed = draftName.trimmingCharacters(in: .whitespaces)
        let name = trimmed.isEmpty ? "Speaker \(speaker + 1)" : trimmed
        switch speaker {
        case 0: name0 = name
        case 1: name1 = name
        default: name2 = name
        }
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
    let liveSpeaker: Int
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

    private func bubble(speaker: Int, text: String, isLive: Bool) -> some View {
        let color = speakerColors[speaker % speakerColors.count]
        return VStack(alignment: .leading, spacing: 6) {
            Text(name(speaker))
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
