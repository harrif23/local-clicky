//
//  LocalKokoroTTSClient.swift
//  leanring-buddy
//
//  TTS client for a locally running Kokoro-FastAPI server.
//  Kokoro-FastAPI exposes an OpenAI-compatible /v1/audio/speech endpoint at
//  localhost:8880. It returns 24 kHz WAV audio, which AVAudioPlayer handles
//  directly without any resampling.
//
//  Drop-in replacement for ElevenLabsTTSClient — same public interface.
//

import AVFoundation
import Foundation

@MainActor
final class LocalKokoroTTSClient {
    /// The URL of the Kokoro-FastAPI speech endpoint.
    /// Default assumes the server running at http://localhost:8880.
    private let serverURL: URL
    private let session: URLSession

    /// The Kokoro voice to use. "af_heart" is a natural-sounding English voice.
    /// Available voices: af_heart, af_bella, af_nicole, am_adam, am_michael, bf_emma, bm_george, etc.
    private let voiceName: String

    /// Retained so audio finishes playing even if the caller drops its reference.
    private var audioPlayer: AVAudioPlayer?

    init(
        serverURL: String = "http://localhost:8880/v1/audio/speech",
        voiceName: String = "af_heart"
    ) {
        self.serverURL = URL(string: serverURL)!
        self.voiceName = voiceName

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: configuration)
    }

    /// Sends `text` to the local Kokoro TTS server and plays the resulting audio.
    /// Kokoro returns 24 kHz WAV — AVAudioPlayer plays it directly.
    func speakText(_ text: String) async throws {
        var request = URLRequest(url: serverURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/wav", forHTTPHeaderField: "Accept")

        // OpenAI-compatible /v1/audio/speech request body
        let requestBody: [String: Any] = [
            "model": "kokoro",
            "input": text,
            "voice": voiceName,
            "response_format": "wav"
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "LocalKokoroTTS", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid response from Kokoro server"])
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw NSError(domain: "LocalKokoroTTS", code: httpResponse.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "Kokoro TTS error (\(httpResponse.statusCode)): \(errorBody)"])
        }

        try Task.checkCancellation()

        let player = try AVAudioPlayer(data: data)
        self.audioPlayer = player
        player.play()
        print("🔊 Kokoro TTS: playing \(data.count / 1024)KB audio")
    }

    /// Whether TTS audio is currently playing back.
    var isPlaying: Bool {
        audioPlayer?.isPlaying ?? false
    }

    /// Stops any in-progress playback immediately.
    func stopPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
    }
}
