// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - The calls, one at a time

public enum CallStartError: Error, Equatable {
    /// A call is being recorded already.
    case recording
    /// Neither capture could start.
    case nothingToRecord
}

public enum CallError: Error, Equatable {
    /// The call is being recorded, saved, recovered or moved just now.
    case busy
    /// The call has no journal with its stop in it, or the file its stop names is not the one
    /// that was kept: it is final already, or its audio is still to be saved (`Notetaker.recover`).
    case notStopped
}

/// A note under Application Support, waiting for a person to move it into a notes folder.
public struct WaitingNote: Equatable, Sendable {
    public var id: UUID
    public var url: URL
}

/// The notetaker as the app holds it, one for the process: records one call at a time, saves
/// it, recovers what a crash left, and moves the notes that had nowhere to go. The folders, the
/// encoder and the clock are handed to it once; the captures and the notes folder with each call.
///
/// On the main actor, so that a menu and a quit can ask `isRecording` and have the answer at
/// once; everything that touches the disk runs off it.
@MainActor
public final class Notetaker {
    /// The call under way, and until its note is written, the one that has just ended.
    public private(set) var call: CallSession?

    private let support: URL
    private let encoder: CallAudioEncoder
    private let clock: CallClock
    private var isStarting = false
    /// Calls whose files are being worked on: a recovery started meanwhile leaves them out.
    private var busy: Set<UUID> = []
    private var outcomes: [UUID: Task<CallOutcome, Never>] = [:]

    // A test's ways in: to a disk that fills up, and to the disk between two steps of a stop.
    var journalWrite: CallJournalWriter.Write = { try $0.write(contentsOf: $1) }
    var reached: @Sendable (CallKeeping.Step) -> Void = { _ in }

    /// `support` is the notetaker's own folder under Application Support.
    public init(support: URL, encoder: CallAudioEncoder, clock: CallClock = .system) {
        self.support = support
        self.encoder = encoder
        self.clock = clock
    }

    /// Whether a quit or an update would cut a recording short. A call being saved does not
    /// count: its audio is safe in its journal, and the next launch saves it.
    public var isRecording: Bool { isStarting || (call.map { $0.phase != .ended } ?? false) }

    /// Starts recording a call. `folder` is the notes folder, nil while none is chosen: that and
    /// a folder out of reach hold up nothing, and the note waits under Application Support.
    /// `choices` are the call's to its end, whatever Settings says meanwhile.
    public func start(app: String, title: String? = nil, folder: URL?, choices: NoteChoices,
                      microphone: CallAudioSource, call source: CallAudioSource) async throws -> CallSession {
        guard !isRecording else { throw CallStartError.recording }
        isStarting = true
        defer { isStarting = false }
        let id = UUID(), keeping = keeping(choices)
        busy.insert(id)
        let session: CallSession
        do {
            session = try await Self.open(id: id, app: app, title: title, folder: folder, keeping: keeping, clock: clock,
                                          microphone: microphone, call: source, write: journalWrite)
        } catch {
            busy.remove(id)
            throw error
        }
        call = session
        outcomes[id] = Task {
            await session.waitUntilEnded()
            var outcome = await keeping.settle(keeping.journal(id), id: id, recovering: false) ?? CallOutcome(id: id, state: .leftAlone)
            outcome.trouble = session.trouble
            busy.remove(id)
            if call === session { call = nil }
            return outcome
        }
        return session
    }

    private nonisolated static func open(id: UUID, app: String, title: String?, folder: URL?, keeping: CallKeeping, clock: CallClock,
                                         microphone: CallAudioSource, call: CallAudioSource,
                                         write: @escaping CallJournalWriter.Write) async throws -> CallSession {
        let started = NoteDate(clock.date(), in: clock.timeZone())
        let places = NotePlaces(started: started, app: app, title: title, choices: keeping.choices) { path in
            folder.map { keeping.exists($0.appendingPathComponent(path)) } ?? false
        }
        let start = CallJournalStart(id: id, started: started, app: app, title: title, audio: keeping.choices.audio,
                                     folder: folder, note: places.note)
        let directory = keeping.journal(id)
        let writer: CallJournalWriter
        do {
            writer = try CallJournalWriter(directory: directory, start: start, write: write)
        } catch {
            // The writer has taken its own files away.
            rmdir(directory.path)
            throw error
        }
        do {
            let session = CallSession(start: start, microphone: microphone, call: call, clock: clock, writer: writer, keeping: keeping)
            try session.begin()
            return session
        } catch {
            // Nothing was recorded into it.
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// What became of a call, once its recording has ended and its file and note are written —
    /// or could not be. Returns whoever ended it: the recording stops itself on a full disk.
    public func outcome(of call: CallSession) async -> CallOutcome {
        await outcomes[call.start.id]?.value ?? CallOutcome(id: call.start.id, state: .leftAlone)
    }

    /// Goes through the journals on the disk, at launch and whenever a call is still owed its
    /// file: each is saved as far as it goes and returned with what became of it. Made twice,
    /// the second time changes nothing.
    public func recover(choices: NoteChoices) async -> [CallOutcome] {
        let keeping = keeping(choices)
        var found: [CallOutcome] = []
        for id in await Self.ids(in: keeping.journals) where !busy.contains(id) {
            busy.insert(id)
            let outcome = await keeping.settle(keeping.journal(id), id: id, recovering: true)
            busy.remove(id)
            if let outcome { found.append(outcome) }
        }
        dlog("Notetaker", "recovery: \(found.count) journal(s)")
        return found
    }

    /// Makes a `live` note `final`, as it stands: the journal goes, and with *Delete once the
    /// note is final* the audio.
    public func finish(_ id: UUID, choices: NoteChoices) async throws {
        let keeping = keeping(choices)
        try await exclusively(id) {
            guard let replay = try? CallJournal.replay(directory: keeping.journal(id)), replay.start != nil, replay.stop != .none else {
                throw CallError.notStopped
            }
            try keeping.finish(keeping.journal(id), replay)
        }
    }

    /// The notes that wait to be moved, but for the call under way.
    public func waitingNotes() async -> [WaitingNote] {
        // Only its folders are asked for, which no choice moves.
        let keeping = keeping(NoteChoices(style: .markdown))
        return await Self.ids(in: keeping.waiting).filter { !busy.contains($0) }.compactMap { id in
            keeping.waitingNote(id).map { WaitingNote(id: id, url: $0) }
        }
    }

    /// Moves a waiting note, with its audio, into the notes folder, and returns where it is now.
    /// `choices` are the folder's, so the note's names and links are what they would have been.
    public func move(_ id: UUID, to folder: URL, choices: NoteChoices) async throws -> URL {
        let keeping = keeping(choices)
        return try await exclusively(id) { try keeping.move(id, to: folder) }
    }

    private func keeping(_ choices: NoteChoices) -> CallKeeping {
        CallKeeping(support: support, choices: choices, encoder: encoder, reached: reached)
    }

    private func exclusively<T: Sendable>(_ id: UUID, _ work: @Sendable () throws -> T) async throws -> T {
        guard busy.insert(id).inserted else { throw CallError.busy }
        defer { busy.remove(id) }
        return try await Self.offMain(work)
    }

    private nonisolated static func offMain<T: Sendable>(_ work: @Sendable () throws -> T) async throws -> T { try work() }

    /// The calls with a folder in `directory`. Anything else in there is not the app's.
    private nonisolated static func ids(in directory: URL) async -> [UUID] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted().compactMap { UUID(uuidString: $0) }
    }
}
