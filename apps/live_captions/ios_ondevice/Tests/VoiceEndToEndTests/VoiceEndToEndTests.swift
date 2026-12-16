import AVFoundation
import XCTest

@testable import SpeakerMatching

/// Runs the real `VoiceSpeakerRecognizer` and voice model on conversations made with macOS synthetic voices.
///
/// Opt-in because it downloads the voice model (about 94 MB) and takes a few minutes:
///
///     CAPTIONPAD_E2E=1 swift test --filter VoiceEndToEndTests
///
/// Each scenario enrolls voices from three phrases, plays a seeded random conversation (one or two sentences per
/// turn, 0.5 to 5 seconds apart) in 0.1-second chunks, and prints accuracy, switch delay, false switches during
/// pauses, and how voices not enrolled are handled. It ends with a sweep of `SpeakerMatcher.Settings` that replays
/// the recorded similarities, to suggest better defaults. Synthetic voices are only a stand-in for real people.
final class VoiceEndToEndTests: XCTestCase {
    func testMainFamilyConversation() async throws {
        try await runScenario(
            name: "4 voices + 1 stranger, quiet room",
            enrolled: ["Samantha", "Daniel", "Karen", "Fred"], stranger: "Moira", noise: 0, seed: 1
        )
    }

    func testNoisyRoom() async throws {
        try await runScenario(
            name: "4 voices + 1 stranger, background noise",
            enrolled: ["Samantha", "Daniel", "Karen", "Fred"], stranger: "Moira", noise: 0.01, seed: 2
        )
    }

    func testSimilarVoices() async throws {
        try await runScenario(
            name: "2 similar voices", enrolled: ["Samantha", "Tessa"], stranger: nil, noise: 0, seed: 3
        )
    }

    // MARK: Scenario

    private func runScenario(name: String, enrolled: [String], stranger: String?, noise: Float, seed: UInt64)
        async throws
    {
        guard ProcessInfo.processInfo.environment["CAPTIONPAD_E2E"] == "1" else {
            throw XCTSkip("Set CAPTIONPAD_E2E=1 to run; it downloads the voice model and takes a few minutes.")
        }
        let installed = try Self.installedVoices()
        let missing = (enrolled + [stranger].compactMap { $0 }).filter { !installed.contains($0) }
        guard missing.isEmpty else { throw XCTSkip("Missing macOS voices: \(missing.joined(separator: ", "))") }

        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("captionpad-e2e-\(UUID())")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }
        let synth = Synthesizer(directory: workDir)

        let recognizer = VoiceSpeakerRecognizer(
            store: SpeakerProfileStore(fileURL: workDir.appendingPathComponent("voiceprints.json"))
        )
        try await recognizer.prepare()

        // Enrollment: three phrases each, with the half-second pauses a real recording has around speech.
        var report = "\n===== CaptionPad voice test: \(name) =====\n"
        for (slot, voice) in enrolled.enumerated() {
            var verdicts: [String] = []
            for phrase in Self.enrollmentPhrases {
                let audio = Self.silence(0.5) + (try synth.speak(phrase, voice: voice)) + Self.silence(0.5)
                let noisy = Self.addNoise(audio, amplitude: noise, seed: seed &+ UInt64(slot))
                let buffer = Self.buffer(noisy[...])
                let quality = try recognizer.phraseQuality(buffer)
                let detail = String(format: "%.1fs %.0fdB", quality.speechSeconds, quality.voiceLevelDB)
                verdicts.append("\(quality.verdict) \(detail)")
                if quality.verdict == .good { try recognizer.addEnrollmentAudio(buffer, speaker: slot) }
            }
            try await recognizer.finishEnrollment(speaker: slot)
            let strength = recognizer.weaklyEnrolledSpeakers.contains(slot) ? "weak" : "strong"
            report += "Enrolled \(voice) as speaker \(slot): \(strength); "
                + "phrases: \(verdicts.joined(separator: ", "))\n"
        }
        XCTAssertEqual(recognizer.enrolledSpeakers, Array(enrolled.indices), "every voice enrolls")

        // Conversation.
        var rng = SeededGenerator(seed: seed)
        var cast: [(voice: String, slot: Int?)] = enrolled.enumerated().map { (voice: $0.element, slot: $0.offset) }
        if let stranger { cast.append((voice: stranger, slot: nil)) }
        var audio = Self.silence(1)
        var turns: [Turn] = []
        var previous = -1
        var sentences = Self.conversationSentences.shuffled(using: &rng)
        for _ in 0..<24 {
            var who: Int
            repeat { who = Int.random(in: 0..<cast.count, using: &rng) } while who == previous
            previous = who
            if !turns.isEmpty { audio += Self.silence(Double.random(in: 0.5...5, using: &rng)) }
            let start = Double(audio.count) / 16_000
            for index in 0..<Int.random(in: 1...2, using: &rng) {
                if index > 0 { audio += Self.silence(0.3) }
                if sentences.isEmpty { sentences = Self.conversationSentences.shuffled(using: &rng) }
                audio += try synth.speak(sentences.removeLast(), voice: cast[who].voice)
            }
            let end = Double(audio.count) / 16_000
            turns.append(Turn(voice: cast[who].voice, slot: cast[who].slot, start: start, end: end))
        }
        audio += Self.silence(2)
        audio = Self.addNoise(audio, amplitude: noise, seed: seed &* 31)

        // Feed it like the microphone does, waiting for each comparison so timing is exact.
        let log = EventLog()
        recognizer.onSpeakerChange = { speaker, time in log.addChange(speaker: speaker, datedTime: time) }
        recognizer.onScores = { scores, end in log.addScores(scores, end: end) }
        recognizer.resetLiveState()
        let chunk = 1_600
        let clock = ContinuousClock()
        let started = clock.now
        var offset = 0
        while offset < audio.count {
            let slice = audio[offset..<min(offset + chunk, audio.count)]
            recognizer.process(Self.buffer(slice), time: Double(offset) / 16_000)
            recognizer.waitUntilIdle()
            offset += slice.count
            log.stampNewChanges(emittedAt: Double(offset) / 16_000)
        }
        let elapsed = clock.now - started
        let audioSeconds = Double(audio.count) / 16_000
        let computeSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18

        let metrics = Metrics(turns: turns, changes: log.changes)
        report += metrics.table()
        report += String(
            format: "Audio %.0f s processed in %.1f s (%.0fx faster than real time).\n",
            audioSeconds, computeSeconds, audioSeconds / max(computeSeconds, 0.001)
        )
        report += Self.scoreSummary(turns: turns, windows: log.windows)
        report += Self.settingsSweep(turns: turns, windows: log.windows)
        print(report)

        XCTAssertGreaterThanOrEqual(metrics.midpointAccuracy, 0.6, "most turns are shown in the right color")
    }

    // MARK: Score analysis

    /// Similarities of fully inside-a-turn windows: the true speaker's vs. the best other speaker's.
    private static func scoreSummary(turns: [Turn], windows: [ScoredWindow]) -> String {
        var target: [Float] = []
        var impostor: [Float] = []
        var stranger: [Float] = []
        for window in windows {
            guard let turn = turns.first(where: { window.end - 2 >= $0.start - 0.1 && window.end <= $0.end + 0.1 })
            else { continue }
            if let slot = turn.slot, let own = window.scores[slot] {
                target.append(own)
                if let other = window.scores.filter({ $0.key != slot }).values.max() { impostor.append(other) }
            } else if let best = window.scores.values.max() {
                stranger.append(best)
            }
        }
        func describe(_ label: String, _ values: [Float]) -> String {
            guard !values.isEmpty else { return "\(label): no windows\n" }
            let sorted = values.sorted()
            let mean = values.reduce(0, +) / Float(values.count)
            return String(
                format: "%@: n=%d mean %.2f, 5%% %.2f, median %.2f, 95%% %.2f\n", label as NSString,
                values.count, mean, sorted[sorted.count * 5 / 100], sorted[sorted.count / 2],
                sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
            )
        }
        return "Similarity of the true speaker vs others (windows inside one turn):\n"
            + describe("  true speaker      ", target) + describe("  best other person ", impostor)
            + describe("  best for stranger ", stranger)
    }

    /// Replays the recorded similarities through the matching rules with other settings.
    private static func settingsSweep(turns: [Turn], windows: [ScoredWindow]) -> String {
        var results: [(settings: SpeakerMatcher.Settings, metrics: Metrics)] = []
        for minSimilarity in stride(from: Float(0.15), through: 0.7, by: 0.05) {
            for minMargin in [Float(0), 0.03, 0.05, 0.08, 0.12] {
                for windowsToSwitch in [1, 2, 3] {
                    var settings = SpeakerMatcher.Settings()
                    settings.minSimilarity = minSimilarity
                    settings.minMargin = minMargin
                    settings.windowsToSwitch = windowsToSwitch
                    var decider = SpeakerMatcher.LiveDecider(settings: settings)
                    var changes: [Change] = []
                    for window in windows {
                        var result = SpeakerMatcher.LiveDecider.Window.unmatched
                        if let match = SpeakerMatcher.bestMatch(scores: window.scores, settings: settings) {
                            result = .matched(match.speaker)
                        }
                        if let change = decider.update(result, speechStart: window.end - 1.0) {
                            changes.append(
                                Change(speaker: change.speaker, datedTime: change.time, emittedAt: window.end)
                            )
                        }
                    }
                    results.append((settings, Metrics(turns: turns, changes: changes)))
                }
            }
        }
        let ranked = results.sorted { $0.metrics.score > $1.metrics.score }
        var text = "Settings sweep (replayed; best first; current default is 0.42 / 0.10 / 1):\n"
        text += "  minSim margin windows | color@mid  color@start+0.5  stranger-ok  gap-false  median-delay\n"
        for entry in ranked.prefix(8) {
            let m = entry.metrics
            text += String(
                format: "  %.2f   %.2f   %d       | %5.0f%%     %5.0f%%           %@     %3d        %@\n",
                entry.settings.minSimilarity, entry.settings.minMargin, entry.settings.windowsToSwitch,
                m.midpointAccuracy * 100, m.startAccuracy * 100, m.strangerText as NSString,
                m.gapFalseSwitches, m.delayText as NSString
            )
        }
        return text
    }

    // MARK: Audio helpers

    static let enrollmentPhrases = [
        "The quick brown fox jumps over the lazy dog near the riverbank.",
        "I would like a cup of tea with a little milk and no sugar, please.",
        "We walked to the park on Sunday and watched the ducks on the pond.",
    ]

    static let conversationSentences = [
        "How are you feeling today?",
        "I slept pretty well, thank you for asking.",
        "Did you have lunch already?",
        "The soup was a little too salty for me.",
        "Your grandson called this morning and said hello.",
        "Tell him I miss him and I hope he visits soon.",
        "The weather is supposed to be warm this weekend.",
        "Maybe we can sit outside in the garden after dinner.",
        "Do you remember the old house on Maple Street?",
        "Of course I do, we planted those apple trees together.",
        "The nurse said your blood pressure looks good.",
        "That is wonderful news, I have been taking my medicine.",
        "Would you like me to bring some photos next time?",
        "Yes, please bring the ones from the lake trip.",
        "I brought you a new book from the library.",
        "Thank you, I will start reading it tonight.",
        "What would you like to do this afternoon?",
        "Let's play a game of cards like we used to.",
    ]

    static func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * 16_000))
    }

    static func addNoise(_ audio: [Float], amplitude: Float, seed: UInt64) -> [Float] {
        guard amplitude > 0 else { return audio }
        var rng = SeededGenerator(seed: seed)
        return audio.map { $0 + Float.random(in: -amplitude...amplitude, using: &rng) }
    }

    static func buffer(_ samples: ArraySlice<Float>) -> AVAudioPCMBuffer {
        let capacity = AVAudioFrameCount(max(samples.count, 1))
        let buffer = AVAudioPCMBuffer(pcmFormat: speakerAudioFormat, frameCapacity: capacity)!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { buffer.floatChannelData![0].update(from: base, count: source.count) }
        }
        return buffer
    }

    static func installedVoices() throws -> Set<String> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", "?"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        return Set(lines.compactMap { $0.split(separator: " ").first.map(String.init) })
    }
}

// MARK: - Support types

/// Speaks text with a macOS voice and returns 16 kHz mono samples; caches each phrase.
private final class Synthesizer {
    let directory: URL
    private var cache: [String: [Float]] = [:]

    init(directory: URL) { self.directory = directory }

    func speak(_ text: String, voice: String) throws -> [Float] {
        let key = voice + "|" + text
        if let cached = cache[key] { return cached }
        let url = directory.appendingPathComponent("\(UUID().uuidString).aiff")
        // macOS `say` occasionally hangs forever; give each attempt a time limit and try again.
        var finished = false
        for _ in 0..<3 where !finished {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            process.arguments = ["-v", voice, "-o", url.path, text]
            try process.run()
            let deadline = Date().addingTimeInterval(30)
            while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
                continue
            }
            finished = process.terminationStatus == 0
        }
        guard finished else { throw E2EError.sayFailed(voice) }
        let samples = try Self.load16kMono(url)
        cache[key] = samples
        return samples
    }

    static func load16kMono(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let inputFormat = file.processingFormat
        guard let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(file.length)),
            let converter = AVAudioConverter(from: inputFormat, to: speakerAudioFormat)
        else { throw E2EError.audioConversion }
        try file.read(into: input)
        let capacity = AVAudioFrameCount(Double(input.frameLength) * 16_000 / inputFormat.sampleRate) + 4_096
        guard let output = AVAudioPCMBuffer(pcmFormat: speakerAudioFormat, frameCapacity: capacity) else {
            throw E2EError.audioConversion
        }
        var delivered = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if delivered {
                inputStatus.pointee = .endOfStream
                return nil
            }
            delivered = true
            inputStatus.pointee = .haveData
            return input
        }
        guard status != .error, let data = output.floatChannelData else { throw error ?? E2EError.audioConversion }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
    }
}

private enum E2EError: Error {
    case sayFailed(String)
    case audioConversion
}

private struct Turn {
    let voice: String
    /// Nil for the stranger who is not enrolled.
    let slot: Int?
    let start: Double
    let end: Double
}

private struct Change {
    let speaker: Int?
    /// When the recognizer says the new person started talking.
    let datedTime: Double
    /// Audio time when the change was reported, which is when the color changes on screen.
    var emittedAt: Double
}

private struct ScoredWindow {
    let scores: [Int: Float]
    let end: Double
}

/// Collects recognizer callbacks, which arrive on the recognizer's queue.
private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _changes: [Change] = []
    private var stamped = 0
    private var _windows: [ScoredWindow] = []

    var changes: [Change] { lock.withLock { _changes } }
    var windows: [ScoredWindow] { lock.withLock { _windows } }

    func addChange(speaker: Int?, datedTime: Double) {
        lock.withLock { _changes.append(Change(speaker: speaker, datedTime: datedTime, emittedAt: .infinity)) }
    }

    func addScores(_ scores: [Int: Float], end: Double) {
        lock.withLock { _windows.append(ScoredWindow(scores: scores, end: end)) }
    }

    func stampNewChanges(emittedAt time: Double) {
        lock.withLock {
            for i in stamped..<_changes.count { _changes[i].emittedAt = time }
            stamped = _changes.count
        }
    }
}

/// Scores one run against the true turns.
private struct Metrics {
    let turns: [Turn]
    let changes: [Change]

    /// Who the screen shows at `time`.
    func shown(at time: Double) -> Int? {
        changes.last(where: { $0.emittedAt <= time })?.speaker
    }

    /// Who a sentence starting at `time` is credited to, using the back-dated change times.
    func credited(at time: Double) -> Int? {
        changes.filter { $0.emittedAt < .infinity }.sorted { $0.datedTime < $1.datedTime }
            .last(where: { $0.datedTime <= time })?.speaker
    }

    var enrolledTurns: [Turn] { turns.filter { $0.slot != nil } }

    var midpointAccuracy: Double {
        fraction(enrolledTurns) { shown(at: ($0.start + $0.end) / 2) == $0.slot }
    }

    var startAccuracy: Double {
        fraction(enrolledTurns) { credited(at: $0.start + 0.5) == $0.slot }
    }

    /// Strangers shown as nobody, out of stranger turns.
    var strangerRejected: (ok: Int, total: Int) {
        let strangerTurns = turns.filter { $0.slot == nil }
        return (strangerTurns.filter { shown(at: $0.end) == nil }.count, strangerTurns.count)
    }

    var strangerText: String {
        let s = strangerRejected
        return s.total == 0 ? "  n/a" : String(format: "%2d/%-2d", s.ok, s.total)
    }

    /// Changes reported during a pause (from 1.5 s after a turn ends until the next turn starts) to someone else.
    var gapFalseSwitches: Int {
        zip(turns, turns.dropFirst()).reduce(0) { count, pair in
            let (before, after) = pair
            return count + changes.filter {
                $0.emittedAt > before.end + 1.5 && $0.emittedAt < after.start && $0.speaker != before.slot
            }.count
        }
    }

    /// Seconds from each enrolled turn's start until the screen shows the right person.
    var delays: [Double] {
        enrolledTurns.compactMap { turn in
            if shown(at: turn.start) == turn.slot { return 0 }
            let hit = changes.first {
                $0.emittedAt >= turn.start && $0.speaker == turn.slot && $0.emittedAt <= turn.end + 2
            }
            return hit.map { $0.emittedAt - turn.start }
        }
    }

    var delayText: String {
        let sorted = delays.sorted()
        guard !sorted.isEmpty else { return "never" }
        return String(format: "%.1fs", sorted[sorted.count / 2])
    }

    /// Single number for ranking settings: right colors matter most, false switches and slow switches cost.
    var score: Double {
        let stranger = strangerRejected
        let strangerRate = stranger.total == 0 ? 1 : Double(stranger.ok) / Double(stranger.total)
        let missing = Double(enrolledTurns.count - delays.count) / Double(max(enrolledTurns.count, 1))
        return midpointAccuracy + 0.5 * startAccuracy + 0.25 * strangerRate - 0.05 * Double(gapFalseSwitches)
            - 0.5 * missing
    }

    func table() -> String {
        var text = "turn  voice      truth  shown@mid  credited@start+0.5  delay\n"
        for (i, turn) in turns.enumerated() {
            let shownMid = shown(at: (turn.start + turn.end) / 2)
            let credited = self.credited(at: turn.start + 0.5)
            let turnDelay: String
            if turn.slot == nil {
                turnDelay = "-"
            } else if shown(at: turn.start) == turn.slot {
                turnDelay = "0.0s"
            } else if let hit = changes.first(where: {
                $0.emittedAt >= turn.start && $0.speaker == turn.slot && $0.emittedAt <= turn.end + 2
            }) {
                turnDelay = String(format: "%.1fs", hit.emittedAt - turn.start)
            } else {
                turnDelay = "never"
            }
            text += String(
                format: "%4d  %-9@  %-5@  %-9@  %-18@  %@\n", i + 1, turn.voice as NSString,
                Self.label(turn.slot) as NSString, Self.label(shownMid) as NSString, Self.label(credited) as NSString,
                turnDelay as NSString
            )
        }
        text += String(
            format: "Right color at turn middle: %.0f%%. Sentence credited right: %.0f%%. Median delay: %@.\n",
            midpointAccuracy * 100, startAccuracy * 100, delayText as NSString
        )
        text += "Strangers shown as unknown: \(strangerText.trimmingCharacters(in: .whitespaces)). "
            + "False switches during pauses: \(gapFalseSwitches).\n"
        return text
    }

    private static func label(_ slot: Int?) -> String {
        slot.map { "#\($0)" } ?? "none"
    }

    private func fraction(_ items: [Turn], _ isRight: (Turn) -> Bool) -> Double {
        items.isEmpty ? 0 : Double(items.filter(isRight).count) / Double(items.count)
    }
}

/// Deterministic random numbers so every run plays the same conversation.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
