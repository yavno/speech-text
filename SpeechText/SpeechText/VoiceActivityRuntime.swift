// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

@preconcurrency import CoreML
import FluidAudio
import Foundation
import SpeechTextCore

// The voice activity detector behind `VoiceActivity`: Silero VAD v6, converted to
// Core ML by FluidInference and run by FluidAudio's `VadManager` — the same package as
// the Parakeet engine, so no new dependency. The model (1 MB, MIT) ships inside the app
// rather than being downloaded, so a dictation is judged from the first one, offline
// too. App and `SpeechTextEvaluation` targets only: the test bundle cannot import
// FluidAudio, and leaves `VoiceActivity.detector` nil.

/// The bundled model's file name.
let sileroVoiceActivityModel = "silero-vad-unified-256ms-v6.2.1"

final class SileroVoiceActivityDetector: VoiceActivityDetector {
    private let manager: VadManager

    init(manager: VadManager) {
        self.manager = manager
    }

    func speechProbabilities(_ samples: [Float]) async throws -> [Float] {
        try await manager.process(samples).map(\.probability)
    }

    func stream() -> any VoiceActivityStream { SileroVoiceActivityStream(manager: manager) }
}

/// The same model over audio that is still coming. FluidAudio hands the model's memory out with
/// each answer and takes it back with the next window, so one `VadManager` serves every track. Its
/// own start and end of speech are not used: they know no longest utterance (`UtteranceCutter`).
actor SileroVoiceActivityStream: VoiceActivityStream {
    private let manager: VadManager
    private var state = VadStreamState.initial()

    init(manager: VadManager) {
        self.manager = manager
    }

    func speechProbability(_ window: [Float]) async throws -> Float {
        let heard = try await manager.processStreamingChunk(window, state: state)
        state = heard.state
        return heard.probability
    }
}

/// Loads the model at `modelURL` (the app's own copy unless given one) in the
/// background and points `VoiceActivity.detector` at it; until it has loaded, and if it
/// never does, segments are let through as before. The task is returned for a caller that
/// must not start before it — the evaluation tool; in the app only a call waits for it
/// (`VoiceActivity.loading`).
@discardableResult
func registerVoiceActivity(modelURL: URL? = Bundle.main.url(forResource: sileroVoiceActivityModel,
                                                             withExtension: "mlmodelc")) -> Task<Void, Never>? {
    guard let modelURL else {
        dlog("Engine", "voice activity: the model is not in the app — every segment is sent", level: .error)
        return nil
    }
    let loading = Task.detached(priority: .utility) {
        let start = Date()
        do {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .cpuAndNeuralEngine
            let model = try MLModel(contentsOf: modelURL, configuration: configuration)
            VoiceActivity.detector = SileroVoiceActivityDetector(manager: VadManager(vadModel: model))
            dlog("Engine", String(format: "voice activity: Silero VAD loaded in %.0f ms",
                                  Date().timeIntervalSince(start) * 1000))
        } catch {
            dlog("Engine", "voice activity: the model would not load — every segment is sent: \(error.localizedDescription)", level: .error)
        }
    }
    VoiceActivity.loading = loading
    return loading
}
