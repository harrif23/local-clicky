//
//  LocalWhisperTranscriptionProvider.swift
//  leanring-buddy
//
//  Transcription provider backed by a locally running whisper-server (whisper.cpp).
//  whisper-server exposes an OpenAI-compatible /v1/audio/transcriptions endpoint.
//
//  Like OpenAIAudioTranscriptionProvider, this is a batch-on-release provider:
//  audio is buffered while the user holds the push-to-talk key, then uploaded as
//  a WAV file on key-up. There are no real-time partial transcripts.
//
//  whisper-server accepts 16 kHz PCM WAV — an exact match for the app's
//  existing audio pipeline (BuddyPCM16AudioConverter targets 16 kHz).
//

import AVFoundation
import Foundation

struct LocalWhisperTranscriptionProviderError: LocalizedError {
    let message: String

    var errorDescription: String? {
        message
    }
}

final class LocalWhisperTranscriptionProvider: BuddyTranscriptionProvider {
    /// The URL of the whisper-server transcription endpoint.
    /// Default assumes whisper-server running at http://localhost:2022.
    private let serverURL: URL

    let displayName = "Whisper (Local)"
    let requiresSpeechRecognitionPermission = false

    /// Whisper is always configured because it needs no API key.
    /// If the server isn't running, the session will fail on first upload with a
    /// clear connection-refused error rather than a silent misconfiguration.
    var isConfigured: Bool { true }

    var unavailableExplanation: String? { nil }

    init(serverURL: String = "http://localhost:2022/v1/audio/transcriptions") {
        self.serverURL = URL(string: serverURL)!
    }

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        return LocalWhisperTranscriptionSession(
            serverURL: serverURL,
            keyterms: keyterms,
            onTranscriptUpdate: onTranscriptUpdate,
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )
    }
}

private final class LocalWhisperTranscriptionSession: BuddyStreamingTranscriptionSession {
    /// whisper-server typically responds in under 2 seconds for short clips.
    /// A generous 8-second fallback ensures we don't drop the transcript if
    /// the server is slow (first inference, model load, etc.).
    let finalTranscriptFallbackDelaySeconds: TimeInterval = 8.0

    private struct WhisperTranscriptionResponse: Decodable {
        let text: String
    }

    private static let targetSampleRate = 16_000

    private let serverURL: URL
    private let keyterms: [String]
    private let onTranscriptUpdate: (String) -> Void
    private let onFinalTranscriptReady: (String) -> Void
    private let onError: (Error) -> Void

    private let stateQueue = DispatchQueue(label: "com.learningbuddy.whisper.transcription")
    private let audioPCM16Converter = BuddyPCM16AudioConverter(
        targetSampleRate: Double(targetSampleRate)
    )
    private let urlSession: URLSession

    private var bufferedPCM16AudioData = Data()
    private var hasRequestedFinalTranscript = false
    private var hasDeliveredFinalTranscript = false
    private var isCancelled = false
    private var transcriptionUploadTask: Task<Void, Never>?

    init(
        serverURL: URL,
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        self.serverURL = serverURL
        self.keyterms = keyterms
        self.onTranscriptUpdate = onTranscriptUpdate
        self.onFinalTranscriptReady = onFinalTranscriptReady
        self.onError = onError

        let urlSessionConfiguration = URLSessionConfiguration.default
        urlSessionConfiguration.timeoutIntervalForRequest = 45
        urlSessionConfiguration.timeoutIntervalForResource = 90
        urlSessionConfiguration.waitsForConnectivity = false
        self.urlSession = URLSession(configuration: urlSessionConfiguration)
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        guard let audioPCM16Data = audioPCM16Converter.convertToPCM16Data(from: audioBuffer),
              !audioPCM16Data.isEmpty else {
            return
        }

        stateQueue.async {
            guard !self.hasRequestedFinalTranscript, !self.isCancelled else { return }
            self.bufferedPCM16AudioData.append(audioPCM16Data)
        }
    }

    func requestFinalTranscript() {
        stateQueue.async {
            guard !self.hasRequestedFinalTranscript, !self.isCancelled else { return }
            self.hasRequestedFinalTranscript = true

            let bufferedPCM16AudioData = self.bufferedPCM16AudioData
            self.transcriptionUploadTask = Task { [weak self] in
                await self?.transcribeBufferedAudio(bufferedPCM16AudioData)
            }
        }
    }

    func cancel() {
        stateQueue.sync {
            self.isCancelled = true
            self.bufferedPCM16AudioData.removeAll(keepingCapacity: false)
        }

        transcriptionUploadTask?.cancel()
        transcriptionUploadTask = nil
        urlSession.invalidateAndCancel()
    }

    private func transcribeBufferedAudio(_ bufferedPCM16AudioData: Data) async {
        guard !Task.isCancelled else { return }

        let shouldAbort = stateQueue.sync {
            isCancelled || bufferedPCM16AudioData.isEmpty
        }

        if shouldAbort {
            deliverFinalTranscript("")
            return
        }

        let wavAudioData = BuddyWAVFileBuilder.buildWAVData(
            fromPCM16MonoAudio: bufferedPCM16AudioData,
            sampleRate: Self.targetSampleRate
        )

        do {
            let transcriptText = try await requestTranscription(for: wavAudioData)
            guard !stateQueue.sync(execute: { isCancelled }) else { return }

            if !transcriptText.isEmpty {
                onTranscriptUpdate(transcriptText)
            }

            deliverFinalTranscript(transcriptText)
        } catch {
            guard !stateQueue.sync(execute: { isCancelled }) else { return }
            print("[Whisper Transcription] ❌ Upload failed (audio size: \(wavAudioData.count) bytes): \(error.localizedDescription)")
            onError(error)
        }
    }

    private func requestTranscription(for wavAudioData: Data) async throws -> String {
        let multipartBoundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: serverURL)
        request.httpMethod = "POST"
        // whisper-server doesn't require an Authorization header, but the
        // OpenAI-compatible spec allows it — we send a dummy token so that
        // any reverse-proxy in front of whisper-server doesn't reject the request.
        request.setValue("Bearer local", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(multipartBoundary)", forHTTPHeaderField: "Content-Type")

        let requestBodyData = makeMultipartRequestBody(
            boundary: multipartBoundary,
            wavAudioData: wavAudioData
        )
        request.httpBody = requestBodyData

        let (responseData, response) = try await urlSession.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw LocalWhisperTranscriptionProviderError(
                message: "Whisper server returned an invalid response. Is whisper-server running on \(serverURL.host ?? "localhost")?")
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let responseText = String(data: responseData, encoding: .utf8) ?? "Unknown error"
            throw LocalWhisperTranscriptionProviderError(
                message: "Whisper server error (\(httpResponse.statusCode)): \(responseText)"
            )
        }

        if let transcriptionResponse = try? JSONDecoder().decode(
            WhisperTranscriptionResponse.self,
            from: responseData
        ) {
            return transcriptionResponse.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // whisper-server sometimes returns plain text instead of JSON
        let responseText = String(data: responseData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return responseText
    }

    private func makeMultipartRequestBody(
        boundary: String,
        wavAudioData: Data
    ) -> Data {
        var requestBodyData = Data()

        // whisper-server expects model="whisper-1" (the OpenAI model name)
        // even when running locally — it ignores the value and uses whatever
        // model was loaded at server startup.
        requestBodyData.appendMultipartFormField(named: "model", value: "whisper-1", usingBoundary: boundary)
        requestBodyData.appendMultipartFormField(named: "language", value: "en", usingBoundary: boundary)
        requestBodyData.appendMultipartFormField(named: "response_format", value: "json", usingBoundary: boundary)

        if let contextualPrompt = buildTranscriptionPromptText() {
            requestBodyData.appendMultipartFormField(named: "prompt", value: contextualPrompt, usingBoundary: boundary)
        }

        requestBodyData.appendMultipartFileField(
            named: "file",
            filename: "voice-input.wav",
            mimeType: "audio/wav",
            fileData: wavAudioData,
            usingBoundary: boundary
        )
        requestBodyData.appendString("--\(boundary)--\r\n")

        return requestBodyData
    }

    private func buildTranscriptionPromptText() -> String? {
        let normalizedKeyterms = keyterms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !normalizedKeyterms.isEmpty else { return nil }

        return """
        Push-to-talk voice input. Expect technical terms and product vocabulary: \(normalizedKeyterms.joined(separator: ", ")).
        """
    }

    private func deliverFinalTranscript(_ transcriptText: String) {
        guard !hasDeliveredFinalTranscript else { return }
        hasDeliveredFinalTranscript = true
        onFinalTranscriptReady(transcriptText)
    }

    deinit {
        cancel()
    }
}

// MARK: - Multipart helpers (mirrors those in OpenAIAudioTranscriptionProvider)

private extension Data {
    mutating func appendString(_ string: String) {
        append(string.data(using: .utf8)!)
    }

    mutating func appendMultipartFormField(
        named fieldName: String,
        value: String,
        usingBoundary boundary: String
    ) {
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"\(fieldName)\"\r\n\r\n")
        appendString("\(value)\r\n")
    }

    mutating func appendMultipartFileField(
        named fieldName: String,
        filename: String,
        mimeType: String,
        fileData: Data,
        usingBoundary boundary: String
    ) {
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"\(fieldName)\"; filename=\"\(filename)\"\r\n")
        appendString("Content-Type: \(mimeType)\r\n\r\n")
        append(fileData)
        appendString("\r\n")
    }
}
