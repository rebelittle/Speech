import AVFoundation
import Combine
import CoreMedia
import Speech
import UIKit

/// Live captions using Apple's on-device speech recognition; audio never leaves the iPad.
@MainActor
final class OnDeviceCaptioner: ObservableObject {
    enum Status: Equatable {
        case preparing(String)
        case ready
        case listening
        case failed(String)
    }

    @Published private(set) var status: Status = .preparing("Checking the speech model…")
    @Published private(set) var conversation = Conversation()
    /// Words still being recognized; they may change before they are added to the conversation.
    @Published private(set) var liveText = ""
    @Published private(set) var liveSpeaker: Int?
    /// The person talking now, from voice recognition; nil when unknown.
    @Published private(set) var currentSpeaker: Int?
    /// True when `currentSpeaker` came from voice recognition rather than a manual correction.
    @Published private(set) var detectedByVoice = false
    /// Problem with the voice model, shown under the status; captions still work without it.
    @Published private(set) var voiceProblem: String?
    @Published private(set) var voiceModelState: VoiceSpeakerRecognizer.ModelState = .notLoaded
    /// Latest similarity of each added person to the current voice, for the hidden tuning view.
    @Published private(set) var voiceScores: [Int: Float] = [:]

    let recognizer: VoiceSpeakerRecognizer
    private var timeline = SpeakerTimeline()
    private let microphone = MicrophoneFeed()
    private var analyzer: SpeechAnalyzer?
    private var inputBuilder: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var locale: Locale?

    init(recognizer: VoiceSpeakerRecognizer) {
        self.recognizer = recognizer
        recognizer.onSpeakerChange = { [weak self] speaker, time in
            Task { @MainActor [weak self] in self?.voiceDetected(speaker, at: time) }
        }
        recognizer.onModelStateChange = { [weak self] state in
            Task { @MainActor [weak self] in self?.voiceModelState = state }
        }
        recognizer.onScores = { [weak self] scores, _ in
            Task { @MainActor [weak self] in self?.voiceScores = scores }
        }
    }

    /// Corrects who is talking from the press-and-hold menu, and teaches the app that person's voice.
    func correctSpeaker(_ slot: Int) {
        let now = microphone.secondsFed
        if status == .listening {
            recognizer.confirmSpeaker(slot, at: now)
        }
        timeline.switchSpeaker(to: slot, at: now)
        currentSpeaker = slot
        detectedByVoice = false
    }

    /// Finds an English model for this iPad and downloads it if needed; needs internet the first time only.
    func prepare() async {
        Task {
            do {
                try await recognizer.prepare()
            } catch {
                voiceProblem = "Voice matching is off: \(error.localizedDescription)"
            }
        }
        let wanted = Locale.current.language.languageCode == .english ? Locale.current : Locale(identifier: "en-US")
        let found: Locale?
        if SpeechTranscriber.isAvailable {
            found = await SpeechTranscriber.supportedLocale(equivalentTo: wanted)
        } else {
            found = await DictationTranscriber.supportedLocale(equivalentTo: wanted)
        }
        guard let locale = found else {
            status = .failed("This iPad does not support on-device English speech recognition.")
            return
        }
        self.locale = locale
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: makeModules(locale)) {
                status = .preparing("Downloading the speech model. Keep Wi-Fi on…")
                try await request.downloadAndInstall()
            }
            status = .ready
        } catch {
            status = .failed("Could not download the speech model: \(error.localizedDescription)")
        }
    }

    func start() async {
        guard let locale, status != .listening else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            status = .failed("Allow microphone access in Settings > Privacy & Security > Microphone.")
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)

            let modules = makeModules(locale)
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
                throw CaptionError.noAudioFormat
            }
            let (inputSequence, builder) = AsyncStream<AnalyzerInput>.makeStream()
            let analyzer = SpeechAnalyzer(modules: modules)
            self.analyzer = analyzer
            self.inputBuilder = builder
            listen(to: modules)

            timeline.reset(to: currentSpeaker)
            liveText = ""
            recognizer.resetLiveState()
            let recognizer = self.recognizer
            microphone.onSpeakerAudio = { buffer, time in recognizer.process(buffer, time: time) }
            try await analyzer.start(inputSequence: inputSequence)
            try microphone.start(format: format, into: builder)
            UIApplication.shared.isIdleTimerDisabled = true
            status = .listening
        } catch {
            await stop()
            status = .failed("Could not start listening: \(error.localizedDescription)")
        }
    }

    func stop() async {
        microphone.stop()
        inputBuilder?.finish()
        inputBuilder = nil
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        analyzer = nil
        resultsTask = nil
        if !liveText.isEmpty {
            conversation.appendFinal(liveText, speaker: liveSpeaker)
            liveText = ""
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        UIApplication.shared.isIdleTimerDisabled = false
        if status == .listening { status = .ready }
    }

    func clearConversation() {
        conversation.clear()
        liveText = ""
    }

    /// Uses the newest speech model when this iPad supports it, otherwise the dictation model.
    private func makeModules(_ locale: Locale) -> [any SpeechModule] {
        if SpeechTranscriber.isAvailable {
            return [
                SpeechTranscriber(
                    locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: []
                )
            ]
        }
        return [
            DictationTranscriber(
                locale: locale,
                contentHints: [.farField],
                transcriptionOptions: [],
                reportingOptions: [.volatileResults],
                attributeOptions: []
            )
        ]
    }

    private func listen(to modules: [any SpeechModule]) {
        resultsTask = Task { [weak self] in
            do {
                if let transcriber = modules.first as? SpeechTranscriber {
                    for try await result in transcriber.results {
                        self?.handle(String(result.text.characters), isFinal: result.isFinal, start: result.range.start)
                    }
                } else if let transcriber = modules.first as? DictationTranscriber {
                    for try await result in transcriber.results {
                        self?.handle(String(result.text.characters), isFinal: result.isFinal, start: result.range.start)
                    }
                }
            } catch {
                self?.status = .failed("Speech recognition stopped: \(error.localizedDescription)")
            }
        }
    }

    /// A nil speaker means a voice that matches nobody added, shown as "Someone".
    private func voiceDetected(_ speaker: Int?, at time: Double) {
        guard status == .listening else { return }
        timeline.switchSpeaker(to: speaker, at: time)
        currentSpeaker = speaker
        detectedByVoice = true
    }

    private func handle(_ text: String, isFinal: Bool, start: CMTime) {
        let speaker = timeline.speaker(at: start.isNumeric ? start.seconds : 0)
        if isFinal {
            conversation.appendFinal(text, speaker: speaker)
            liveText = ""
        } else {
            liveText = text
            liveSpeaker = speaker
        }
    }

    enum CaptionError: LocalizedError {
        case noAudioFormat
        var errorDescription: String? { "The speech model did not offer an audio format." }
    }
}
