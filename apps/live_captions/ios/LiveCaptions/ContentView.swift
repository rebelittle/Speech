import SwiftUI

/// High-contrast colors that stay distinct for common kinds of color blindness.
private let speakerColors: [Color] = [
    Color(red: 0.00, green: 0.45, blue: 0.70),  // blue
    Color(red: 0.90, green: 0.45, blue: 0.00),  // orange
    Color(red: 0.55, green: 0.25, blue: 0.65),  // purple
    Color(red: 0.00, green: 0.55, blue: 0.35),  // green
]

struct ContentView: View {
    @StateObject private var client = CaptionClient()
    @AppStorage("serverAddress") private var serverAddress = "gaming-pc.local:8765"
    @AppStorage("captionFontSize") private var fontSize = 34.0
    @State private var names: [Int: String] = [:]
    @State private var renamingSpeaker: Int?
    @State private var draftName = ""

    var body: some View {
        VStack(spacing: 12) {
            controls
            boxes
        }
        .padding()
        .background(Color(.systemBackground))
        .alert("Who is this?", isPresented: isRenaming) {
            TextField("Name", text: $draftName)
            Button("Save") {
                if let speaker = renamingSpeaker {
                    let name = draftName.trimmingCharacters(in: .whitespaces)
                    names[speaker] = name.isEmpty ? nil : name
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            statusLabel
            Spacer()
            TextField("Server address", text: $serverAddress)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .frame(maxWidth: 260)
                .disabled(client.status == .listening || client.status == .connecting)
            Button {
                fontSize = max(20, fontSize - 4)
            } label: {
                Image(systemName: "textformat.size.smaller")
            }
            .accessibilityLabel("Smaller text")
            Button {
                fontSize = min(72, fontSize + 4)
            } label: {
                Image(systemName: "textformat.size.larger")
            }
            .accessibilityLabel("Larger text")
            startStopButton
        }
        .font(.title3)
    }

    @ViewBuilder
    private var startStopButton: some View {
        if client.status == .listening || client.status == .connecting {
            Button("Stop") { client.stop() }
                .buttonStyle(.borderedProminent)
                .tint(.red)
        } else {
            Button("Start") {
                names = [:]
                client.start(serverAddress: serverAddress)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var statusLabel: some View {
        let (text, color): (String, Color) = {
            switch client.status {
            case .idle: return ("Not listening", .secondary)
            case .connecting: return ("Connecting…", .orange)
            case .listening: return ("Listening", .green)
            case .failed(let reason): return (reason, .red)
            }
        }()
        return Label(text, systemImage: "circle.fill")
            .foregroundStyle(color)
            .lineLimit(2)
    }

    private var boxes: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { speakerBoxes }
                .frame(minWidth: 900)
            VStack(spacing: 12) { speakerBoxes }
        }
    }

    private var speakerBoxes: some View {
        ForEach(0..<client.maxSpeakers, id: \.self) { speaker in
            SpeakerBox(
                name: names[speaker] ?? "Speaker \(speaker + 1)",
                color: speakerColors[speaker % speakerColors.count],
                lines: client.captions[speaker]?.lines ?? [],
                isActive: client.activeSpeaker == speaker,
                fontSize: fontSize,
                onRename: {
                    draftName = names[speaker] ?? ""
                    renamingSpeaker = speaker
                }
            )
        }
    }

    private var isRenaming: Binding<Bool> {
        Binding(
            get: { renamingSpeaker != nil },
            set: { if !$0 { renamingSpeaker = nil } }
        )
    }
}

/// One person's box: their name on top and their most recent words below, newest last.
struct SpeakerBox: View {
    let name: String
    let color: Color
    let lines: [String]
    let isActive: Bool
    let fontSize: Double
    let onRename: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onRename) {
                HStack {
                    Text(name)
                        .font(.system(size: fontSize * 0.7, weight: .bold))
                    Image(systemName: "pencil")
                        .font(.system(size: fontSize * 0.45))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(color, in: Capsule())
            }
            .accessibilityLabel("Rename \(name)")

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if lines.isEmpty {
                            Text("Waiting for \(name) to talk")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .fontWeight(index == lines.count - 1 ? .semibold : .regular)
                                .foregroundStyle(index == lines.count - 1 ? .primary : .secondary)
                                .id(index)
                        }
                    }
                    .font(.system(size: fontSize))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: lines) { _, newLines in
                    withAnimation { proxy.scrollTo(newLines.count - 1, anchor: .bottom) }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(color.opacity(isActive ? 0.22 : 0.08), in: RoundedRectangle(cornerRadius: 20))
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(color, lineWidth: isActive ? 6 : 2)
        )
        .animation(.easeInOut(duration: 0.2), value: isActive)
    }
}
