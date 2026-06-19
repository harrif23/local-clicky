//
//  LocalKokoroTTSClient.swift
//  leanring-buddy
//
//  TTS client for a locally running Kokoro-FastAPI server.
//  Kokoro-FastAPI exposes an OpenAI-compatible /v1/audio/speech endpoint at
//  127.0.0.1:8880. It returns 24 kHz WAV audio, which AVAudioPlayer handles
//  directly without any resampling.
//
//  Drop-in replacement for ElevenLabsTTSClient — same public interface.
//
//  Supports two modes:
//  - speakText(_:)           one-shot: synthesize the whole string, then play.
//  - enqueueSpeechChunk(_:)  streaming: synthesize one sentence at a time and
//                            play chunks back-to-back. This lets the caller feed
//                            sentences as the LLM generates them, so audio for
//                            sentence 1 plays while sentence 2 is still being
//                            generated — drastically lowering time-to-first-audio.
//

import AVFoundation
import Foundation

@MainActor
final class LocalKokoroTTSClient: NSObject {
    /// The URL of the Kokoro-FastAPI speech endpoint.
    /// Default assumes the server running at http://127.0.0.1:8880.
    private let serverURL: URL
    private let session: URLSession

    /// The Kokoro voice to use. "af_heart" is a natural-sounding English voice.
    /// Available voices: af_heart, af_bella, af_nicole, am_adam, am_michael, bf_emma, bm_george, etc.
    private let voiceName: String

    /// Retained so audio finishes playing even if the caller drops its reference.
    private var audioPlayer: AVAudioPlayer?

    /// Synthesized-but-not-yet-played audio segments, played strictly in order.
    private var pendingPlaybackQueue: [Data] = []

    /// Whether a queued segment is currently playing. Guards `playNextQueuedSegment`
    /// so we never start a second player on top of a playing one.
    private var isPlayingQueuedSegment = false

    init(
        serverURL: String = "http://127.0.0.1:8880/v1/audio/speech",
        voiceName: String = "af_heart"
    ) {
        self.serverURL = URL(string: serverURL)!
        self.voiceName = voiceName

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: configuration)
        super.init()
    }

    /// Sends `text` to the local Kokoro TTS server and returns the raw WAV audio.
    /// Does not play anything — the caller decides when/how to play it.
    private func synthesizeSpeechAudio(_ text: String) async throws -> Data {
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

        let synthesisStartTime = Date()
        let (data, response) = try await session.data(for: request)
        let synthesisElapsedSeconds = Date().timeIntervalSince(synthesisStartTime)
        print(String(format: "⏱️ Kokoro TTS: %.2fs to synthesize %d chars (%dKB audio)",
                     synthesisElapsedSeconds, text.count, data.count / 1024))

        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "LocalKokoroTTS", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid response from Kokoro server"])
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw NSError(domain: "LocalKokoroTTS", code: httpResponse.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "Kokoro TTS error (\(httpResponse.statusCode)): \(errorBody)"])
        }

        return data
    }

    /// One-shot: synthesize the whole `text` and play it. Returns once playback
    /// has started (after `player.play()`).
    func speakText(_ text: String) async throws {
        let audioData = try await synthesizeSpeechAudio(text)
        try Task.checkCancellation()

        let player = try AVAudioPlayer(data: audioData)
        self.audioPlayer = player
        player.play()
        print("🔊 Kokoro TTS: playing \(audioData.count / 1024)KB audio")
    }

    /// Streaming: synthesize a single sentence/chunk and append it to the playback
    /// queue. Chunks play strictly in the order this method is awaited, and a chunk
    /// begins synthesizing while the previous chunk is still playing — so the
    /// caller should `await` these sequentially (one per sentence) as the LLM
    /// produces them. Returns once this chunk's audio has been synthesized and
    /// enqueued (not when it finishes playing).
    func enqueueSpeechChunk(_ text: String) async throws {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else { return }

        let audioData = try await synthesizeSpeechAudio(trimmedText)
        try Task.checkCancellation()

        pendingPlaybackQueue.append(audioData)
        if !isPlayingQueuedSegment {
            playNextQueuedSegment()
        }
    }

    /// Starts playback of the next queued audio segment, if any.
    private func playNextQueuedSegment() {
        guard !pendingPlaybackQueue.isEmpty else {
            isPlayingQueuedSegment = false
            return
        }

        isPlayingQueuedSegment = true
        let audioData = pendingPlaybackQueue.removeFirst()

        do {
            let player = try AVAudioPlayer(data: audioData)
            player.delegate = self
            self.audioPlayer = player
            player.play()
            print("🔊 Kokoro TTS: playing \(audioData.count / 1024)KB chunk (\(pendingPlaybackQueue.count) queued)")
        } catch {
            // If one chunk fails to decode, skip it and keep the queue moving.
            print("⚠️ Kokoro TTS: failed to play chunk: \(error)")
            playNextQueuedSegment()
        }
    }

    /// Whether TTS audio is currently playing back, or more is queued to play.
    var isPlaying: Bool {
        (audioPlayer?.isPlaying ?? false) || !pendingPlaybackQueue.isEmpty
    }

    /// Stops any in-progress playback immediately and clears the queue.
    func stopPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        pendingPlaybackQueue.removeAll()
        isPlayingQueuedSegment = false
    }
}

extension LocalKokoroTTSClient: AVAudioPlayerDelegate {
    /// When a queued segment finishes, advance to the next one. The delegate
    /// callback is nonisolated, so hop back to the main actor to touch state.
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.playNextQueuedSegment()
        }
    }
}
