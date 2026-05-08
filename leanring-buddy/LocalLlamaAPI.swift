//
//  LocalLlamaAPI.swift
//  leanring-buddy
//
//  Vision API client for a locally running llama-server (llama.cpp).
//  Speaks the OpenAI-compatible /v1/chat/completions endpoint so it works
//  with any local server that follows that contract (llama-server, Ollama, etc.).
//
//  Drop-in replacement for ClaudeAPI — callers use the same method signatures.
//

import Foundation

class LocalLlamaAPI {
    /// The full URL of the local inference server's chat completions endpoint.
    /// Default assumes llama-server running at http://localhost:8080.
    var serverURL: URL

    /// The model identifier sent to the local server. llama-server ignores this
    /// (it always uses the loaded model), but Ollama uses it to route requests.
    var model: String

    private let session: URLSession

    init(
        serverURL: String = "http://localhost:8080/v1/chat/completions",
        model: String = "gemma-4-E2B-it-Q8_0.gguf"
    ) {
        self.serverURL = URL(string: serverURL)!
        self.model = model

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 300
        config.waitsForConnectivity = true
        config.urlCache = nil
        config.httpCookieStorage = nil
        self.session = URLSession(configuration: config)
    }

    private func makeRequest() -> URLRequest {
        var request = URLRequest(url: serverURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // llama-server/Ollama don't require auth, but some wrappers do.
        // A bearer token can be added here if needed.
        return request
    }

    /// Detects the MIME type of image data by inspecting the first bytes.
    /// Screen captures from ScreenCaptureKit are JPEG; pasted images may be PNG.
    private func detectImageMimeType(for imageData: Data) -> String {
        if imageData.count >= 4 {
            let pngMagicBytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
            if [UInt8](imageData.prefix(4)) == pngMagicBytes {
                return "image/png"
            }
        }
        return "image/jpeg"
    }

    /// Sends a vision request to the local model with SSE streaming.
    /// Calls `onTextChunk` on the main actor for each new text chunk so the UI
    /// updates progressively. Returns the full accumulated text when done.
    ///
    /// The OpenAI SSE format uses `choices[0].delta.content` instead of
    /// Anthropic's `content_block_delta` events.
    func analyzeImageStreaming(
        images: [(data: Data, label: String)],
        systemPrompt: String,
        conversationHistory: [(userPlaceholder: String, assistantResponse: String)] = [],
        userPrompt: String,
        onTextChunk: @MainActor @Sendable (String) -> Void
    ) async throws -> (text: String, duration: TimeInterval) {
        let startTime = Date()
        var request = makeRequest()

        // Build messages array in OpenAI multi-turn format
        var messages: [[String: Any]] = [
            ["role": "system", "content": systemPrompt]
        ]

        for (userPlaceholder, assistantResponse) in conversationHistory {
            messages.append(["role": "user", "content": userPlaceholder])
            messages.append(["role": "assistant", "content": assistantResponse])
        }

        // Build the current user message with interleaved image + label content blocks.
        // OpenAI vision format uses image_url with a data URI instead of Anthropic's
        // base64 source block.
        var contentBlocks: [[String: Any]] = []
        for image in images {
            let mimeType = detectImageMimeType(for: image.data)
            let base64ImageString = image.data.base64EncodedString()
            contentBlocks.append([
                "type": "image_url",
                "image_url": [
                    "url": "data:\(mimeType);base64,\(base64ImageString)"
                ]
            ])
            contentBlocks.append([
                "type": "text",
                "text": image.label
            ])
        }
        contentBlocks.append([
            "type": "text",
            "text": userPrompt
        ])
        messages.append(["role": "user", "content": contentBlocks])

        let requestBody: [String: Any] = [
            "model": model,
            "max_tokens": 1024,
            "stream": true,
            "messages": messages
        ]

        let requestBodyData = try JSONSerialization.data(withJSONObject: requestBody)
        request.httpBody = requestBodyData
        let payloadMB = Double(requestBodyData.count) / 1_048_576.0
        print("🏠 Local llama streaming request: \(String(format: "%.1f", payloadMB))MB, \(images.count) image(s)")

        let (byteStream, response) = try await session.bytes(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(
                domain: "LocalLlamaAPI",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid HTTP response from local server"]
            )
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            var errorLines: [String] = []
            for try await line in byteStream.lines {
                errorLines.append(line)
            }
            throw NSError(
                domain: "LocalLlamaAPI",
                code: httpResponse.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Local server error (\(httpResponse.statusCode)): \(errorLines.joined(separator: "\n"))"]
            )
        }

        var accumulatedResponseText = ""

        for try await line in byteStream.lines {
            guard line.hasPrefix("data: ") else { continue }
            let jsonString = String(line.dropFirst(6))

            guard jsonString != "[DONE]" else { break }

            guard let jsonData = jsonString.data(using: .utf8),
                  let eventPayload = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let choices = eventPayload["choices"] as? [[String: Any]],
                  let firstChoice = choices.first,
                  let delta = firstChoice["delta"] as? [String: Any],
                  let textChunk = delta["content"] as? String,
                  !textChunk.isEmpty else {
                continue
            }

            accumulatedResponseText += textChunk
            let currentAccumulatedText = accumulatedResponseText
            await onTextChunk(currentAccumulatedText)
        }

        let duration = Date().timeIntervalSince(startTime)
        return (text: accumulatedResponseText, duration: duration)
    }

    /// Non-streaming fallback — useful for short validation requests.
    func analyzeImage(
        images: [(data: Data, label: String)],
        systemPrompt: String,
        conversationHistory: [(userPlaceholder: String, assistantResponse: String)] = [],
        userPrompt: String
    ) async throws -> (text: String, duration: TimeInterval) {
        let startTime = Date()
        var request = makeRequest()

        var messages: [[String: Any]] = [
            ["role": "system", "content": systemPrompt]
        ]

        for (userPlaceholder, assistantResponse) in conversationHistory {
            messages.append(["role": "user", "content": userPlaceholder])
            messages.append(["role": "assistant", "content": assistantResponse])
        }

        var contentBlocks: [[String: Any]] = []
        for image in images {
            let mimeType = detectImageMimeType(for: image.data)
            let base64ImageString = image.data.base64EncodedString()
            contentBlocks.append([
                "type": "image_url",
                "image_url": [
                    "url": "data:\(mimeType);base64,\(base64ImageString)"
                ]
            ])
            contentBlocks.append([
                "type": "text",
                "text": image.label
            ])
        }
        contentBlocks.append([
            "type": "text",
            "text": userPrompt
        ])
        messages.append(["role": "user", "content": contentBlocks])

        let requestBody: [String: Any] = [
            "model": model,
            "max_tokens": 256,
            "messages": messages
        ]

        let requestBodyData = try JSONSerialization.data(withJSONObject: requestBody)
        request.httpBody = requestBodyData

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            let responseText = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw NSError(
                domain: "LocalLlamaAPI",
                code: (response as? HTTPURLResponse)?.statusCode ?? -1,
                userInfo: [NSLocalizedDescriptionKey: "Local server error: \(responseText)"]
            )
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any],
              let text = message["content"] as? String else {
            throw NSError(
                domain: "LocalLlamaAPI",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Unexpected response format from local server"]
            )
        }

        let duration = Date().timeIntervalSince(startTime)
        return (text: text, duration: duration)
    }
}
