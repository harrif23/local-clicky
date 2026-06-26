//
//  LiteRTLMClient.swift
//  leanring-buddy
//
//  Client for the local LiteRT-LM Gemma 4 multimodal server (local/litertlm_server.py).
//  Gemma 4 understands the user's voice, their screenshots, and text in a single
//  model — so this one client replaces BOTH the old Whisper transcription step and
//  the llama.cpp vision LLM. The user's recorded push-to-talk audio is sent straight
//  to the model; there is no separate speech-to-text step.
//
//  Streams the response over Server-Sent Events, calling onTextChunk with the
//  accumulated text as each token arrives (same streaming contract the rest of the
//  app expects).
//

import Foundation

final class LiteRTLMClient {
    /// The full URL of the local Gemma server's streaming endpoint.
    /// Default assumes litertlm_server.py running at http://127.0.0.1:8080.
    var serverURL: URL

    private let session: URLSession

    init(serverURL: String = "http://127.0.0.1:8080/respond") {
        self.serverURL = URL(string: serverURL)!

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 300
        configuration.waitsForConnectivity = true
        configuration.urlCache = nil
        self.session = URLSession(configuration: configuration)
    }

    /// Sends the user's spoken audio plus screenshot(s) to Gemma and streams the
    /// reply. Calls `onTextChunk` on the main actor with the accumulated text for
    /// each new token. Returns the full text when the stream completes.
    ///
    /// - Parameters:
    ///   - audioBase64WAV: base64-encoded WAV (16 kHz mono PCM16) of the user's voice.
    ///   - images: screenshot image data (JPEG/PNG), one per connected display.
    ///   - imageLabels: human-readable label per image (dimensions, focus) — sent as
    ///     text so Gemma knows each screenshot's coordinate space for [POINT:...].
    ///   - systemPrompt: the companion system prompt; the server (re)builds its
    ///     conversation when this changes or when `resetConversation` is true.
    ///   - resetConversation: start a fresh server-side conversation (used on the
    ///     first turn after the app launches).
    func streamResponse(
        audioBase64WAV: String = "",
        images: [Data],
        imageLabels: [String],
        systemPrompt: String,
        resetConversation: Bool,
        textInstructionOverride: String? = nil,
        onTextChunk: @MainActor @Sendable (String) -> Void
    ) async throws -> (text: String, duration: TimeInterval) {
        let startTime = Date()

        var request = URLRequest(url: serverURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        // Build the text instruction: the screenshot labels (so Gemma knows each
        // image's pixel space) followed by the spoken-to-you cue. Gemma hears the
        // audio blob itself, so we don't transcribe — we just orient it.
        var instructionText = ""
        if !imageLabels.isEmpty {
            instructionText += imageLabels.joined(separator: "\n") + "\n"
        }
        instructionText += textInstructionOverride ?? "the user just spoke to you. respond to what they said."

        let base64Images = images.map { $0.base64EncodedString() }

        let requestBody: [String: Any] = [
            "system_prompt": systemPrompt,
            "audio_b64": audioBase64WAV,
            "images": base64Images,
            "text": instructionText,
            "reset": resetConversation
        ]

        let requestBodyData = try JSONSerialization.data(withJSONObject: requestBody)
        request.httpBody = requestBodyData
        let payloadMB = Double(requestBodyData.count) / 1_048_576.0
        print("🤖 LiteRT-LM request: \(String(format: "%.1f", payloadMB))MB, \(images.count) image(s), audio + voice")

        let (byteStream, response) = try await session.bytes(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(
                domain: "LiteRTLMClient",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid HTTP response from LiteRT-LM server"]
            )
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            var errorLines: [String] = []
            for try await line in byteStream.lines {
                errorLines.append(line)
            }
            throw NSError(
                domain: "LiteRTLMClient",
                code: httpResponse.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "LiteRT-LM server error (\(httpResponse.statusCode)): \(errorLines.joined(separator: "\n"))"]
            )
        }

        var accumulatedResponseText = ""
        var timeToFirstTokenSeconds: TimeInterval? = nil

        // SSE frames: `data: <json-encoded token>` lines, ending with `data: [DONE]`.
        for try await line in byteStream.lines {
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))

            guard payload != "[DONE]" else { break }

            // Each token is JSON-encoded so newlines/quotes survive transport.
            guard let payloadData = payload.data(using: .utf8) else { continue }

            // Tokens are JSON-encoded as bare strings (e.g. `data: "hello"`), and an
            // error arrives as a JSON object. Both are top-level JSON *fragments*,
            // so `.fragmentsAllowed` is required or JSONSerialization rejects them.
            let decodedPayload = try? JSONSerialization.jsonObject(
                with: payloadData,
                options: [.fragmentsAllowed]
            )

            // The server may send an error object instead of a string token.
            if let errorObject = decodedPayload as? [String: Any],
               let serverError = errorObject["__error__"] as? String {
                throw NSError(
                    domain: "LiteRTLMClient",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "LiteRT-LM inference error: \(serverError)"]
                )
            }

            guard let token = decodedPayload as? String, !token.isEmpty else {
                continue
            }

            if timeToFirstTokenSeconds == nil {
                timeToFirstTokenSeconds = Date().timeIntervalSince(startTime)
            }

            accumulatedResponseText += token
            let currentAccumulatedText = accumulatedResponseText
            await onTextChunk(currentAccumulatedText)
        }

        let duration = Date().timeIntervalSince(startTime)
        print(String(format: "⏱️ LiteRT-LM: %.2fs total — %.2fs to first token",
                     duration, timeToFirstTokenSeconds ?? duration))
        return (text: accumulatedResponseText, duration: duration)
    }
}
