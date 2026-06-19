//
//  LiteRTLMAudioCaptureProvider.swift
//  leanring-buddy
//
//  A "transcription provider" that does NOT transcribe. In local mode the user's
//  push-to-talk audio goes straight to the Gemma 4 multimodal model, which hears
//  the voice itself — so there is no speech-to-text step. This provider reuses the
//  existing dictation/audio-capture pipeline (key-down/up, AVAudioEngine taps,
//  PCM16 buffering) and, on release, delivers the recorded audio as a base64 WAV
//  string via onFinalTranscriptReady. CompanionManager forwards that audio to the
//  LiteRT-LM server alongside the screenshots.
//
//  Replaces LocalWhisperTranscriptionProvider for local mode.
//

import AVFoundation
import Foundation

final class LiteRTLMAudioCaptureProvider: BuddyTranscriptionProvider {
    let displayName = "Gemma (Local Voice)"
    let requiresSpeechRecognitionPermission = false
    var isConfigured: Bool { true }
    var unavailableExplanation: String? { nil }

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        return LiteRTLMAudioCaptureSession(
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )
    }
}

private final class LiteRTLMAudioCaptureSession: BuddyStreamingTranscriptionSession {
    // No network round-trip on release (the audio is handed off locally), so the
    // fallback delay can be short.
    let finalTranscriptFallbackDelaySeconds: TimeInterval = 2.0

    private static let targetSampleRate = 16_000

    private let onFinalTranscriptReady: (String) -> Void
    private let onError: (Error) -> Void

    private let stateQueue = DispatchQueue(label: "com.learningbuddy.litertlm.audiocapture")
    private let audioPCM16Converter = BuddyPCM16AudioConverter(
        targetSampleRate: Double(targetSampleRate)
    )

    private var bufferedPCM16AudioData = Data()
    private var hasRequestedFinalAudio = false
    private var hasDeliveredFinalAudio = false
    private var isCancelled = false

    init(
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        self.onFinalTranscriptReady = onFinalTranscriptReady
        self.onError = onError
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        guard let audioPCM16Data = audioPCM16Converter.convertToPCM16Data(from: audioBuffer),
              !audioPCM16Data.isEmpty else {
            return
        }

        stateQueue.async {
            guard !self.hasRequestedFinalAudio, !self.isCancelled else { return }
            self.bufferedPCM16AudioData.append(audioPCM16Data)
        }
    }

    func requestFinalTranscript() {
        stateQueue.async {
            guard !self.hasRequestedFinalAudio, !self.isCancelled else { return }
            self.hasRequestedFinalAudio = true

            if self.bufferedPCM16AudioData.isEmpty {
                self.deliverFinalAudio("")
                return
            }

            let wavAudioData = BuddyWAVFileBuilder.buildWAVData(
                fromPCM16MonoAudio: self.bufferedPCM16AudioData,
                sampleRate: Self.targetSampleRate
            )
            // Deliver the recorded voice as a base64 WAV string. CompanionManager
            // recognizes this (local mode) and sends it to the Gemma server.
            self.deliverFinalAudio(wavAudioData.base64EncodedString())
        }
    }

    func cancel() {
        stateQueue.async {
            self.isCancelled = true
            self.bufferedPCM16AudioData.removeAll(keepingCapacity: false)
        }
    }

    private func deliverFinalAudio(_ base64WAV: String) {
        guard !hasDeliveredFinalAudio else { return }
        hasDeliveredFinalAudio = true
        // Deliver off the state queue. The callback re-enters BuddyDictationManager
        // and tears this session down — doing that synchronously on the state queue
        // (mid-`stateQueue.async` block) deallocates self while we're still inside it,
        // which crashes. Hop to the main queue and capture the closure (not self).
        DispatchQueue.main.async { [onFinalTranscriptReady] in
            onFinalTranscriptReady(base64WAV)
        }
    }
}
