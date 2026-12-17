import AVFoundation
import Foundation
import UIKit

/// Connects to the caption server, streams the microphone, and publishes each speaker's captions.
@MainActor
final class CaptionClient: ObservableObject {
    enum Status: Equatable {
        case idle
        case connecting
        case listening
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var captions: [Int: SpeakerCaption] = [:]
    @Published private(set) var maxSpeakers = 3

    private var socket: URLSessionWebSocketTask?
    private let microphone = MicrophoneStreamer()

    /// The speaker who spoke most recently, used to highlight their box.
    var activeSpeaker: Int? {
        captions.values.max(by: { $0.lastSpoke < $1.lastSpoke })?.speaker
    }

    /// Starts a new conversation; `serverAddress` is `host:port`, for example `gaming-pc.local:8765`.
    func start(serverAddress: String) {
        stop()
        let trimmed = serverAddress.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: "ws://\(trimmed)"), url.host != nil else {
            status = .failed("Check the server address. It should look like gaming-pc.local:8765")
            return
        }
        captions = [:]
        status = .connecting
        let socket = URLSession.shared.webSocketTask(with: url)
        self.socket = socket
        socket.resume()

        Task {
            do {
                try await openConversation(on: socket)
                try await receiveCaptions(from: socket)
            } catch {
                if self.socket === socket {
                    fail(error.localizedDescription)
                }
            }
        }
    }

    func stop() {
        microphone.stop()
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        UIApplication.shared.isIdleTimerDisabled = false
        if case .failed = status { return }
        status = .idle
    }

    private func openConversation(on socket: URLSessionWebSocketTask) async throws {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw ClientError.server("Allow microphone access in Settings to show captions.")
        }
        try await socket.send(.string(CaptionProtocol.startMessage))
        let reply = try decode(try await socket.receive())
        guard reply.type == "ready" else {
            throw ClientError.server(reply.message ?? "The server did not accept the conversation.")
        }
        maxSpeakers = reply.maxSpeakers ?? 3

        microphone.onChunk = { @Sendable [weak socket] data in
            socket?.send(.data(data)) { _ in }
        }
        try microphone.start()
        UIApplication.shared.isIdleTimerDisabled = true
        status = .listening
    }

    private func receiveCaptions(from socket: URLSessionWebSocketTask) async throws {
        while self.socket === socket {
            let message = try decode(try await socket.receive())
            switch message.type {
            case "captions":
                var updated: [Int: SpeakerCaption] = [:]
                for caption in message.speakers ?? [] {
                    updated[caption.speaker] = caption
                }
                captions = updated
            case "error":
                throw ClientError.server(message.message ?? "The server reported an error.")
            default:
                continue
            }
        }
    }

    private func decode(_ message: URLSessionWebSocketTask.Message) throws -> ServerMessage {
        guard case .string(let text) = message, let data = text.data(using: .utf8) else {
            throw ClientError.server("The server sent an unexpected message.")
        }
        return try JSONDecoder().decode(ServerMessage.self, from: data)
    }

    private func fail(_ reason: String) {
        microphone.stop()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        UIApplication.shared.isIdleTimerDisabled = false
        status = .failed(reason)
    }

    enum ClientError: LocalizedError {
        case server(String)
        var errorDescription: String? {
            switch self {
            case .server(let reason): return reason
            }
        }
    }
}
