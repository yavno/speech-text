// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import os

/// Whose recording a speech engine on this Mac takes next. It takes one at a time, and a
/// dictation's goes before every line of a call that waits (decision 29 of
/// docs/specs/2026-11-25-notetaker.md), whatever came first and however many calls have lines to
/// send: so a dictation waits for the one line being transcribed at the most.
///
/// Each engine has turns of its own, since each has a queue of its own behind them, in order of
/// arrival: a turn lasts as long as that queue would have been held, so a dictation never waits
/// longer here than it would have there, behind a line that hangs included, nor for the other engine.
final class LocalModelTurns: Sendable {
    private static let whisperKit = LocalModelTurns(), parakeet = LocalModelTurns()

    static func of(_ model: String) -> LocalModelTurns {
        switch localSTTModel(id: model)?.engine {
        case .whisperKit: whisperKit
        // A model the catalogue does not know is refused before any engine sees it.
        case .parakeet, nil: parakeet
        }
    }

    private struct Waiting {
        var isTaken = false
        var dictations: [CheckedContinuation<Void, Never>] = []
        var calls: [CheckedContinuation<Void, Never>] = []

        mutating func next() -> CheckedContinuation<Void, Never>? {
            if !dictations.isEmpty { return dictations.removeFirst() }
            if !calls.isEmpty { return calls.removeFirst() }
            isTaken = false
            return nil
        }
    }

    private let waiting = OSAllocatedUnfairLock(initialState: Waiting())

    /// Returns with the model taken; `giveBack` ends the turn.
    func take(isCall: Bool) async {
        await withCheckedContinuation { waiter in
            let isFree = waiting.withLock { state in
                guard state.isTaken else {
                    state.isTaken = true
                    return true
                }
                if isCall { state.calls.append(waiter) } else { state.dictations.append(waiter) }
                return false
            }
            if isFree { waiter.resume() }
        }
    }

    func giveBack() { waiting.withLock { $0.next() }?.resume() }

    /// For a test, which has to know that one has come.
    var dictationsWaiting: Int { waiting.withLock { $0.dictations.count } }
}

/// A transcriber that runs on this Mac, waiting for its turn at the model.
struct TakingTurns: BatchTranscriber {
    let transcriber: any BatchTranscriber
    let isCall: Bool
    let turns: LocalModelTurns

    var meter: UsageMeter? { transcriber.meter }

    func transcribe(audioFileURL: URL, language: String?) async throws -> String {
        try await transcribeMetered(audioFileURL: audioFileURL, language: language).text
    }

    /// The turn lasts until the model is done, not until the caller has had enough: a line given up
    /// after its time keeps it, as it keeps the model.
    func transcribeMetered(audioFileURL: URL, language: String?) async throws -> Transcription {
        await turns.take(isCall: isCall)
        defer { turns.giveBack() }
        // Of a line that was given up while it waited here nobody wants the answer.
        if isCall { try Task.checkCancellation() }
        return try await transcriber.transcribeMetered(audioFileURL: audioFileURL, language: language)
    }
}
