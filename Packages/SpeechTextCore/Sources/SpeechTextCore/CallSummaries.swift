// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

/// What is stored of how calls are summarized.
public struct CallSummarySettings: Equatable, Sendable {
    /// Whether a call is summarized by itself once its transcript is whole.
    public var isAutomatic: Bool
    /// What a summary is to be, for every call.
    public var prompt: String

    /// Reads the settings through `stored`, which answers for a key as `UserDefaults` does.
    public init(_ stored: (String) -> Any?) {
        isAutomatic = stored(SettingsKeys.callSummary) as? Bool ?? true
        let own = stored(SettingsKeys.callSummaryPrompt) as? String ?? ""
        prompt = own.allSatisfy(\.isWhitespace) ? CallSummaryPrompt.standard : own
    }

    /// What is stored for a prompt as it was typed: nothing for an empty one and for the standard one,
    /// so that whoever never changed it gets the next version's.
    public static func stored(_ typed: String) -> String {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed == CallSummaryPrompt.standard ? "" : typed
    }
}

/// What the summary's panel on a call's page is about.
public enum CallSummaryPanel: Equatable, Sendable {
    /// Lines are still to come, and the summary begins by itself after the last.
    case waitsForTranscript
    /// Nil while it has not begun, another call's being made. What the note had is shown until it is done.
    case running(CallSummaryProgress?)
    case failed(String)
    /// Why no model can be used.
    case noModel(String)
    case switchedOff
    case notYet
    case made
    /// The note has a summary and no words that one could be made from again.
    case written
}

/// The summaries of calls: which is being made, what became of the last try, and whose words are in the
/// sections they are written into. One is made at a time. It belongs to no page, so one that is closed
/// stops nothing.
@MainActor @Observable
public final class CallSummaries {
    enum Work: Equatable {
        case running(CallSummaryProgress?)
        case failed(String)
    }
    private(set) var work: [UUID: Work] = [:]
    /// Told when one was written, or was not: for whoever shows the note, and returns once they have read
    /// it again. Until then the summary is still said to be under way, or its page would say for a moment
    /// that the call has none.
    @ObservationIgnored public var ended: () async -> Void = {}

    private let notetaker: Notetaker
    private let model: @MainActor () -> Result<CallSummaryModel, any Error>
    private let settings: @MainActor () -> CallSummarySettings
    private let yourName: @MainActor () -> String
    private let turn: @MainActor @Sendable () async -> Void
    /// The one asked for last, which those before it are over for.
    @ObservationIgnored private(set) var last: Task<Void, Never>?
    @ObservationIgnored var waits = CallSummarizer.Waits()

    /// `CallSummary.mark` of each summary the app has written, by its call.
    private var marks: [String: String]
    private let marksFile: URL

    /// `support` is the notetaker's own folder under Application Support. `model` and `settings` are asked
    /// as each summary begins, `yourName` is how notes name their user, and `turn` is waited for before
    /// each request to a model that may take one at a time, as the one on this Mac does.
    public init(_ notetaker: Notetaker, support: URL, model: @escaping @MainActor () -> Result<CallSummaryModel, any Error>,
                settings: @escaping @MainActor () -> CallSummarySettings, yourName: @escaping @MainActor () -> String,
                turn: @escaping @MainActor @Sendable () async -> Void) {
        (self.notetaker, self.model, self.settings, self.yourName, self.turn) = (notetaker, model, settings, yourName, turn)
        marksFile = support.appendingPathComponent("summaries.json", isDirectory: false)
        marks = (try? Data(contentsOf: marksFile)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        notetaker.summarizes = { settings().isAutomatic && (try? model().get()) != nil }
        notetaker.awaitsSummary = { [weak self] outcome in
            if let note = outcome.note { self?.make(of: outcome.id, at: note, asked: false, seen: CallSummary(summary: "", actionItems: "")) }
        }
    }

    // MARK: The panel

    /// Nil where there is nothing to say: no summary, and no words to make one from.
    public func panel(for note: CallPageNote) -> CallSummaryPanel? {
        Self.panel(for: note, isArriving: notetaker.isArriving(note.call.call), work: work[note.call.call], isAutomatic: settings().isAutomatic) {
            if case .failure(let lack) = self.model() { CallSummaryFailure.words(for: lack) } else { nil }
        }
    }

    static func panel(for note: CallPageNote, isArriving: Bool, work: Work?, isAutomatic: Bool, lack: () -> String?) -> CallSummaryPanel? {
        if case .running(let progress) = work { return .running(progress) }
        // A note that says its call is being recorded, here or on another Mac, is not whole.
        let hasWords = note.call.state != .unfinished && note.lines.contains(where: CallMaterial.holdsWords)
        if isArriving, !note.hasSummary {
            if let lack = lack() { return .noModel(lack) }
            return isAutomatic ? .waitsForTranscript : nil
        }
        guard hasWords, !isArriving else { return note.hasSummary ? .written : nil }
        // Beside a summary that is there it would be in the way: *Summarize Again* says it.
        if !note.hasSummary, let lack = lack() { return .noModel(lack) }
        if case .failed(let why) = work { return .failed(why) }
        return note.hasSummary ? .made : isAutomatic ? .notYet : .switchedOff
    }

    /// Whether a new summary would replace something a person did: a box they ticked, a word they
    /// corrected. What the app wrote it knows by its mark. One it has no mark of, as of a summary that
    /// another Mac made, is taken for theirs.
    public func replacesTheirs(in note: CallPageNote) -> Bool {
        !note.written.isEmpty && marks[note.call.call.uuidString] != note.written.mark
    }

    // MARK: Making one

    /// A person asks for it, for the first time or again.
    ///
    /// What they saw is what they agreed to have replaced (`replacesTheirs`), however long the call then
    /// waits behind another's summary.
    public func make(of note: CallPageNote) { make(of: note.call.call, at: note.call.note, asked: true, seen: note.written) }

    /// `seen` is what is there to be replaced: nothing, for one that nobody asked for.
    private func make(of call: UUID, at note: URL, asked: Bool, seen: CallSummary) {
        if case .running = work[call] { return }
        work[call] = .running(nil)
        let before = last
        last = Task {
            await before?.value
            do {
                try await write(call, at: note, asked: asked, seen: seen)
                await ended()
                work[call] = nil
            } catch {
                dlog("Notetaker", "a summary could not be made: \(logged(error))", level: .error)
                work[call] = .failed(CallSummaryFailure.words(for: error))
                await notetaker.gaveUpSummary(of: call, noteIsGone: error as? CallSummaryFailure == .noteGone)
                await ended()
            }
        }
    }

    private func write(_ call: UUID, at url: URL, asked: Bool, seen: CallSummary) async throws {
        let (url, text) = try await notetaker.note(of: call, at: url)
        let (material, before) = try await Self.material(text, at: url, yourName: yourName())
        // Switched off while the call waited, it is over here, whatever the note has by now and whether or
        // not there is a model: switched on again a moment later, it could write over its user's words.
        guard isWanted(asked: asked) else { return try await leave(call, at: url, with: before) }
        guard seen == before else { throw CallSummaryFailure.changed }
        let model = try model().get(), prompt = settings().prompt, began = DispatchTime.now()
        let takesOneAtATime = [.local, .server].contains(model.provider)
        let summarizer = CallSummarizer(model: model, waits: waits, turn: { [weak self, turn] in
            if takesOneAtATime { await turn() }
            // Asked before every request: it may be switched off while this call waits behind another.
            guard await self?.isWanted(asked: asked) == true else { throw CancellationError() }
            // And its note may be deleted between two pieces of a long call: then no more of it is sent.
            _ = try await self?.notetaker.note(of: call, at: url)
        }, progress: { [weak self] progress in
            await self?.show(progress, of: call)
        })
        let summary: CallSummary
        do {
            summary = try await summarizer.summary(of: material, prompt: prompt)
        } catch is CancellationError {
            return try await leave(call, at: url, with: before)
        }
        let written = try await notetaker.write(summary, of: call, at: url, over: before, asked: asked)
        dlog("Notetaker", """
            summarized \(material.texts.count) line(s) with \(model.provider) in \((DispatchTime.now().uptimeNanoseconds - began.uptimeNanoseconds) / 1_000_000_000) s: \
            \(summary.summary.count) and \(summary.actionItems.count) chars, written: \(written != nil)
            """)
        if let written {
            marks[call.uuidString] = written.mark
            try? JSONEncoder().encode(marks).write(to: marksFile, options: .atomic)
        }
    }

    /// The note is done without a summary, as with the switch off from the start.
    private func leave(_ call: UUID, at url: URL, with before: CallSummary) async throws {
        dlog("Notetaker", "summaries were switched off, nothing more is sent")
        _ = try await notetaker.write(before, of: call, at: url, over: before, asked: false)
    }

    private func isWanted(asked: Bool) -> Bool { asked || settings().isAutomatic }

    private func show(_ progress: CallSummaryProgress, of call: UUID) { work[call] = .running(progress) }

    private nonisolated static func material(_ text: String, at url: URL, yourName: String) async throws -> (CallMaterial, CallSummary) {
        guard let note = CallPageNote(text, at: url, isWaiting: false, yourName: yourName) else { throw CallSummaryFailure.noteGone }
        return (CallMaterial(note), note.written)
    }
}
