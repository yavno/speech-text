// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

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

/// What lines of a call wait for that can be long in coming. Their audio waits with them, in the
/// call's journal.
public enum CallWait: Equatable, Sendable {
    case network
    /// For the engine the call began with, by name, or a model on this Mac, at a launch that can use
    /// one of them: nobody else may hear it (`CallEngine.heir`). Nil where it began with the latter.
    case engine(String?)

    /// What the page of the call says of it.
    public var detail: String {
        switch self {
        case .network: localized("There's no connection. The lines this call is missing are transcribed once there is one.")
        case .engine(nil): localized("The lines this call is missing wait for a model on this Mac, which it began with. They're transcribed the next time SpeechText opens and has one.")
        case .engine(let engine?): localized("The lines this call is missing wait for \(engine), which it began with. They're transcribed the next time SpeechText opens and can use it, or a model on this Mac.")
        }
    }
}

/// The notetaker as the app holds it, one for the process: records one call at a time, saves
/// it, recovers what a crash left, and moves the notes that had nowhere to go. The folders, the
/// encoder and the clock are handed to it once; the captures and the notes folder with each call;
/// and what makes lines of a call it asks for as each begins.
///
/// On the main actor, so that a menu and a quit can ask `isRecording` and have the answer at
/// once; everything that touches the disk runs off it. Observable, for a button that waits while a
/// call is recorded.
@MainActor @Observable
public final class Notetaker {
    /// The call under way, and until its note is written, the one that has just ended.
    public private(set) var call: CallSession?

    private let support: URL
    private let encoder: CallAudioEncoder
    private let clock: CallClock
    @ObservationIgnored private let hears: @MainActor () -> Result<CallHearing, CallEngine.Lack>
    @ObservationIgnored private let hearsAgain: @MainActor (String?) -> CallHearing?
    /// What calls came to, for Usage.
    public nonisolated let ledger: CallLedger
    /// Told when a call that has its outcome had its note written again with lines that came since:
    /// nil with more to come, and what became of it with the last.
    @ObservationIgnored public var linesCame: (CallOutcome?) -> Void = { _ in }
    /// The calls of which lines wait.
    public private(set) var waits: [UUID: CallWait] = [:]
    /// What became of the calls whose last line has come since their outcome.
    @ObservationIgnored private var settled: [UUID: CallOutcome.State] = [:]
    /// The start under way, if any.
    private var opening: Opening?
    private var isStarting: Bool { opening != nil }
    /// Whoever waits for a start under way to have its call, or to fail (`started`).
    @ObservationIgnored private var starts: [CheckedContinuation<Void, Never>] = []
    /// Calls whose files are being worked on: a recovery started meanwhile leaves them out.
    @ObservationIgnored private var busy: Set<UUID> = [] {
        didSet { for read in workedOn.keys { workedOn[read]?.formUnion(busy) } }
    }
    /// For each reading of the list under way, the calls that were worked on at any time during it.
    @ObservationIgnored private var workedOn: [UUID: Set<UUID>] = [:]

    /// The moves, one after the other whoever asks: two at once could choose one name.
    @ObservationIgnored private var lane: Task<Void, Never>?
    /// Moves asked for and not done.
    @ObservationIgnored private var movesAhead = 0
    /// Where this process has moved notes, for whoever still knows one as waiting.
    @ObservationIgnored private var movedNotes: [UUID: URL] = [:]

    /// How long a start waits for the notes folder to answer, in seconds. A folder on a server
    /// that is gone may take minutes to, and the call is under way. A first guess, with no
    /// measurement behind it: long for a disk that has to wake, short for a greeting lost.
    public nonisolated static let folderPatience: TimeInterval = 2
    /// How long the list waits for one answer, in seconds: one listing of a large folder on a server
    /// may take longer than a call can wait, and nobody is kept from anything by this. A first
    /// guess. Meanwhile the folder is asked nothing else for the list (`answer`).
    public nonisolated static let listPatience: TimeInterval = 30

    /// The calls whose outcome is known and whose lines are still to come, each with what it ends as.
    @ObservationIgnored private(set) var arriving: [UUID: Task<CallOutcome, Never>] = [:]
    /// When the note of each is written for them.
    @ObservationIgnored private var lineWrites: [UUID: NoteWrites] = [:]
    /// The calls whose files a line, a move or the last save is at, and whoever waits for that.
    @ObservationIgnored private var held: Set<UUID> = []
    @ObservationIgnored private(set) var holds: [UUID: [CheckedContinuation<Void, Never>]] = [:]

    // A test's ways in: to the folder as it is asked, to a disk that fills up, and to the disk between two steps of a stop.
    @ObservationIgnored var journalWrite: CallJournalWriter.Write = { try $0.write(contentsOf: $1) }
    @ObservationIgnored var folderAsked: @Sendable () -> Void = {}
    @ObservationIgnored var folderPatience = Notetaker.folderPatience
    @ObservationIgnored var listPatience = Notetaker.listPatience
    @ObservationIgnored var lineWaits = CallTranscriptionQueue.Waits()
    @ObservationIgnored var listStep = CallFolderScan.step
    @ObservationIgnored var reached: @Sendable (CallKeeping.Step) -> Void = { _ in }
    @ObservationIgnored var beforeClaim: @Sendable () -> Void = {}
    @ObservationIgnored var nameLost: @Sendable () -> Void = {}
    /// Whether a call gets a summary by itself now, asked when its transcript is whole; and told of one
    /// that waits for it. Both are `CallSummaries`'.
    @ObservationIgnored var summarizes: () -> Bool = { false }
    @ObservationIgnored var awaitsSummary: (CallOutcome) -> Void = { _ in }
    /// Where what a crash left of a move is cleared away, one after the other.
    @ObservationIgnored let clearing = DispatchQueue(label: "SpeechText.Notetaker.clearing", qos: .utility)

    /// `support` is the notetaker's own folder under Application Support. `hears` is asked as a call
    /// begins, and `hearsAgain` as a journal is recovered, with what it says the call began with
    /// (`CallJournalStart.engine`); where there is nothing to hear it with, that call is audio and a
    /// note with no lines.
    public init(support: URL, encoder: CallAudioEncoder, clock: CallClock = .system,
                hears: @escaping @MainActor () -> Result<CallHearing, CallEngine.Lack> = { .failure(.appleRecognizer) },
                hearsAgain: @escaping @MainActor (_ engine: String?) -> CallHearing? = { _ in nil }) {
        self.support = support
        self.encoder = encoder
        self.clock = clock
        (self.hears, self.hearsAgain) = (hears, hearsAgain)
        ledger = CallLedger(support.appendingPathComponent("Ledger", isDirectory: true))
    }

    /// Whether a quit or an update would cut a recording short. A call being saved does not
    /// count: its audio is safe in its journal, and the next launch saves it.
    public var isRecording: Bool { isStarting || (call.map { $0.phase != .ended } ?? false) }

    /// Starts recording a call, once the user has agreed to tell the others where that is due
    /// (`NotetakerSettings.isConsentDue`): `consents` asks, nothing begins until it has answered,
    /// and nil is returned for a no. The settings are read again after it, since it may stand for
    /// as long as it likes. Whether the folder is in a vault, which decides the style, is asked
    /// within the start, so that from the yes on there is a start to stop.
    public func start(app: String, title: String? = nil, settings read: () -> NotetakerSettings, consents: () async -> Bool,
                      microphone: CallAudioSource, call source: CallAudioSource) async throws -> CallSession? {
        guard !isRecording else { throw CallStartError.recording }
        if read().isConsentDue, !(await consents()) { return nil }
        let settings = read()
        return try await start(app: app, title: title, folder: settings.folder, choosing: { settings.choices(isDirectory: $0) },
                        microphone: microphone, call: source)
    }

    /// Starts recording a call. `folder` is the notes folder, nil while none is chosen: that and
    /// a folder out of reach hold up nothing, one that does not answer holds it up for
    /// `folderPatience`, and the note waits under Application Support. `choices` are the call's to
    /// its end, whatever Settings says meanwhile.
    public func start(app: String, title: String? = nil, folder: URL?, choices: NoteChoices,
                      microphone: CallAudioSource, call source: CallAudioSource) async throws -> CallSession {
        try await start(app: app, title: title, folder: folder, choosing: { _ in choices }, microphone: microphone, call: source)
    }

    /// The choices, given what tells whether a folder is there.
    private typealias Choosing = @Sendable ((URL) -> Bool) -> NoteChoices

    private func start(app: String, title: String?, folder: URL?, choosing: @escaping Choosing,
                       microphone: CallAudioSource, call source: CallAudioSource) async throws -> CallSession {
        guard !isRecording else { throw CallStartError.recording }
        let opening = Opening()
        self.opening = opening
        defer {
            self.opening = nil
            for waiter in starts { waiter.resume() }
            starts = []
        }
        let id = UUID(), asked = folderAsked, heard = hears()
        busy.insert(id)
        let session: CallSession
        do {
            session = try await Self.open(id: id, app: app, title: title, folder: folder, keeping: keeping(choosing { _ in false }),
                                          choosing: { isDirectory in
                                              asked()
                                              return choosing(isDirectory)
                                          },
                                          patience: folderPatience, noteSeconds: lineWaits.note, clock: clock,
                                          engine: try? heard.get().party,
                                          microphone: microphone, call: source, write: journalWrite, opening: opening)
        } catch {
            busy.remove(id)
            throw error
        }
        call = session
        let keeping = session.keeping
        var queue: CallTranscriptionQueue?
        switch heard {
        case .success(let hearing):
            let made = self.queue(hearing, for: id, keeping: keeping, session: session)
            session.transcribe(with: made)
            session.sent = hearing.sent
            queue = made
        case .failure(let lack): session.engineLack = lack
        }
        session.outcome = Task { [queue] in
            await session.waitUntilEnded()
            var outcome = await settle(id, keeping: keeping, queue: queue, recovering: false) ?? CallOutcome(id: id, state: .leftAlone)
            outcome.trouble = session.trouble
            busy.remove(id)
            if call === session { call = nil }
            if outcome.awaitsSummary { awaitsSummary(outcome) }
            return outcome
        }
        return session
    }

    /// Returns once no start is under way.
    private func started() async {
        guard isStarting else { return }
        await withCheckedContinuation { starts.append($0) }
    }

    /// Ends the call being recorded, one that is only starting included, and returns once its
    /// journal is closed and flushed, or at once when none is recorded. The stop waits for the
    /// captures and the disk, so it is made on a thread that may wait: not this one, which draws
    /// the menu, none of Swift's own, and none of the shared queue's, which questions to a folder
    /// that hangs may hold.
    public func stop(_ ending: CallEnding = .asked) async {
        await started()
        guard let call else { return }
        await withCheckedContinuation { waiter in
            Self.stops.async {
                call.stop(ending)
                waiter.resume()
            }
        }
    }

    private nonisolated static let stops = DispatchQueue(label: "SpeechText.Notetaker.stops", qos: .userInitiated)

    /// Ends the call being recorded before it returns, on the thread that asks: for the Mac about
    /// to sleep, which waits for that and for nothing handed on. A call that is only starting is
    /// waited for, off this thread as its start is, and ended. `limit` is for a start that hangs
    /// on its device: past it this returns, and the start ends the call itself once it can. The
    /// system gives whoever it tells of the sleep 30 s (IORegisterForSystemPower, IOPMLib.h).
    public func stopBeforeSleep(limit: TimeInterval = 10) {
        (opening.map { $0.end(within: limit) } ?? call)?.stop(.sleep)
    }

    private nonisolated static func open(id: UUID, app: String, title: String?, folder chosen: URL?, keeping: CallKeeping,
                                         choosing: @escaping Choosing, patience: TimeInterval, noteSeconds: TimeInterval, clock: CallClock,
                                         engine: String?, microphone: CallAudioSource, call: CallAudioSource,
                                         write: @escaping CallJournalWriter.Write, opening: Opening) async throws -> CallSession {
        var opened: CallSession?
        defer { opening.isOver(opened) }
        let started = NoteDate(clock.date(), in: clock.timeZone())
        // `keeping` came with the choices of a call that has no folder, which it stays with when
        // there is none or it does not answer.
        var keeping = keeping
        var folder: URL?
        var places = NotePlaces(started: started, app: app, title: title, choices: keeping.choices) { _ in false }
        if let chosen {
            let asking = keeping
            let answer = await Self.answer(of: chosen, within: patience) {
                let choices = choosing { asking.isDirectory($0) }
                return (choices, NotePlaces(started: started, app: app, title: title, choices: choices) { path in
                    asking.isTaken(chosen.appendingPathComponent(path))
                })
            }
            if let answer { (folder, keeping.choices, places) = (chosen, answer.0, answer.1) }
            else { dlog("Notetaker", "the notes folder did not answer in time, the call goes on without it", level: .error) }
        }
        let start = CallJournalStart(id: id, started: started, app: app, title: title, audio: keeping.choices.audio,
                                     folder: folder, note: places.note, engine: engine)
        let directory = keeping.journal(id)
        let writer: CallJournalWriter
        do {
            writer = try CallJournalWriter(directory: directory, start: start, write: write)
        } catch {
            // The writer has taken its own files away.
            rmdir(directory.path)
            throw error
        }
        keeping.markForSummary(id)
        do {
            let session = CallSession(start: start, microphone: microphone, call: call, clock: clock, writer: writer, keeping: keeping, chosenFolder: chosen,
                                      noteSeconds: noteSeconds)
            try session.begin()
            opened = session
            return session
        } catch {
            // Nothing was recorded into it.
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// What `work` learns from a folder, or nil when it has not by then. It is asked on a thread
    /// that may stay behind with it: a question to a volume that is gone cannot be taken back.
    /// So a folder that has let one go past its limit is asked nothing more until that one is
    /// answered, and is out of reach at once. Within the limit two may ask at a time: Settings
    /// looking is no reason for a call to go without its folder. Nor is the page reading, however
    /// long that takes: what its questions are owed counts for the page alone (`Asker`), and it has
    /// one of each kind with a folder at a time, the next waiting its turn without a thread, so that
    /// however often it is opened over a folder that hangs, two threads are the most it costs.
    nonisolated static func answer<T: Sendable>(of folder: URL, within limit: TimeInterval, for asker: Asker = .call,
                                                _ work: @escaping @Sendable () -> T) async -> T? {
        let questions = asker.questions, end = DispatchTime.now() + limit
        guard !asker.heeds.contains(where: { $0.questions.isOverdue(folder) }) else { return nil }
        if asker != .call {
            guard await questions.turn(folder, by: end) else { return nil }
            // Its page was closed while it waited.
            guard !Task.isCancelled else { questions.isOver(folder); return nil }
        }
        let first = First()
        return await withCheckedContinuation { waiter in
            DispatchQueue.global(qos: .userInitiated).async {
                let answer = work()
                if first.isFirst() { waiter.resume(returning: answer) } else { questions.answered(folder) }
                if asker != .call { questions.isOver(folder) }
            }
            FolderQuestions.limits.asyncAfter(deadline: end) {
                // Overdue before the late answer can take it back.
                if first.isFirst({ questions.overdue(folder) }) { waiter.resume(returning: nil) }
            }
        }
    }

    /// Who asks a folder. Each has its own count of the answers it is owed past their limit, and
    /// asks nothing of a folder that owes it one, or owes one to a call: a folder that let a call
    /// down is not worth the page's question, and one that let the page down may still do for a call.
    enum Asker: Int, CaseIterable {
        case call
        /// The page's own look at whether the folder is there, and at the one note that is open on it.
        case look
        case list

        fileprivate var heeds: Set<Asker> { [.call, self] }
        fileprivate var questions: FolderQuestions { Notetaker.questions[rawValue] }
    }

    private nonisolated static let questions = Asker.allCases.map { _ in FolderQuestions() }

    /// Returns once the folder owes `asker` no answer, so that a list that was given up can be read
    /// again: at once when it owes none, and never when none comes, unless its task is cancelled.
    nonisolated static func listAnswered(by folder: URL, to asker: Asker = .list) async {
        for asker in asker.heeds { await asker.questions.settled(folder) }
    }

    /// Looks at the notes folder for Settings and for a call's closing line: whether it is there,
    /// and the style that follows it. One that does not answer is not there.
    public nonisolated static func look(_ settings: NotetakerSettings) async -> (isThere: Bool, isWritable: Bool, style: NoteStyle) {
        guard let folder = settings.folder else { return (false, false, .markdown) }
        return await answer(of: folder, within: folderPatience) { seen(folder, settings) } ?? (false, false, .markdown)
    }

    /// The same look for the Notetaker page, whose silence costs no call its folder; nil when there
    /// was no answer, which says nothing of the folder.
    public nonisolated static func lookForPage(_ settings: NotetakerSettings) async -> (isThere: Bool, isWritable: Bool, style: NoteStyle)? {
        await lookForPage(settings, patience: folderPatience, asked: {})
    }

    nonisolated static func lookForPage(_ settings: NotetakerSettings, patience: TimeInterval,
                                        asked: @escaping @Sendable () -> Void) async -> (isThere: Bool, isWritable: Bool, style: NoteStyle)? {
        guard let folder = settings.folder else { return (false, false, .markdown) }
        return await answer(of: folder, within: patience, for: .look) {
            asked()
            return seen(folder, settings)
        }
    }

    private nonisolated static func seen(_ folder: URL, _ settings: NotetakerSettings) -> (isThere: Bool, isWritable: Bool, style: NoteStyle) {
        func isDirectory(_ url: URL) -> Bool {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        return (isDirectory(folder), FileManager.default.isWritableFile(atPath: folder.path), settings.folderStyle(isDirectory: isDirectory))
    }

    // MARK: A call's lines

    /// `found` is a journal from before this launch.
    private func queue(_ hearing: CallHearing, for id: UUID, keeping: CallKeeping, session: CallSession? = nil,
                       found: CallJournalReplay? = nil) -> CallTranscriptionQueue {
        let began = (session?.start ?? found?.start)?.started.date
        return CallTranscriptionQueue(keeping.journal(id), hearing: hearing, found: found, waits: lineWaits, journal: { [weak self, weak session] record in
            if let isThere = session?.record(record) { return isThere }
            return await self?.add(record, to: id, keeping: keeping) ?? false
        }, changed: { [weak session] in session?.show($0, settled: $1) }, used: { [ledger] in ledger.add($0, to: id, began: began) }, offline: { [weak self] in await self?.waits(id, for: $0 ? .network : nil) }, isWanted: { [weak self] in
            // While a call is recorded its note is written again whatever became of it.
            guard let self, await isArriving(id) else { return true }
            return await !isForgotten(id, keeping)
        })
    }

    /// Whether the user has deleted the note of a call that still has lines to come
    /// (`CallKeeping.isForgotten`). Looked at twice, a little apart: the lines cannot be had back, and
    /// a program that syncs the folder or saves the note may take it away for a moment.
    private func isForgotten(_ id: UUID, _ keeping: CallKeeping) async -> Bool {
        for look in 1...2 {
            if look == 2 { try? await Task.sleep(for: .seconds(lineWaits.gone)) }
            guard let replay = try? await Self.offMain({ try CallJournal.replay(directory: keeping.journal(id)) }), let folder = replay.start?.folder
            else { return false }
            let end = DispatchTime.now() + folderPatience
            guard await Self.answer(of: folder, within: folderPatience, { keeping.isForgotten(id, replay, by: end) }) == true else { return false }
        }
        return true
    }

    /// Ends such a call: its journal goes, with the audio of the lines nobody has made. Returns what
    /// became of the call; a journal that could not be deleted is the next launch's.
    private func forget(_ id: UUID, _ keeping: CallKeeping) async -> CallOutcome {
        do {
            try await Self.offMain { try keeping.forget(id) }
            return CallOutcome(id: id, state: .final)
        } catch {
            dlog("Notetaker", "the journal of a call whose note was deleted stays for the next launch: \(logged(error))", level: .error)
            return CallOutcome(id: id, state: .leftAlone)
        }
    }

    private func waits(_ id: UUID, for wait: CallWait?) { waits[id] = wait }

    /// What is wrong with the lines of a call being recorded.
    public func linesTrouble(of call: CallSession) -> CallLinesTrouble? { waits[call.start.id] == .network ? .offline : call.linesTrouble }

    /// A journal found at launch that has no stop is heard on from where its lines end, by whoever
    /// may hear it, unless its user has closed its note.
    private func queue(recovering id: UUID, keeping: inout CallKeeping) async -> CallTranscriptionQueue? {
        guard let found = try? await Self.offMain({ [keeping] in try CallJournal.replay(directory: keeping.journal(id)) }),
              let start = found.start, found.stop == .none else { return nil }
        guard let hearing = hearsAgain(start.engine) else {
            keeping.isTranscribed = false
            return nil
        }
        let asked = await finding(id, keeping)
        if (try? await Self.offMain({ asked.isClosed(asked.journal(id), found, recovering: true) })) == true { return nil }
        let queue = queue(hearing, for: id, keeping: keeping, found: found)
        queue.end()
        return queue
    }

    /// Saves a journal. A call is saved as soon as its recording has ended, whatever its lines wait
    /// for; they go on arriving after its outcome, and the journal is saved once more when the last
    /// of them is in, which is when its audio goes.
    private func settle(_ id: UUID, keeping: CallKeeping, queue: CallTranscriptionQueue?, recovering: Bool) async -> CallOutcome? {
        func settle(_ lines: CallKeeping.Lines) async -> CallOutcome? {
            await finding(id, keeping).settle(keeping.journal(id), id: id, recovering: recovering, lines: lines, summarizes: summarizes())
        }
        // Closed by now, so its tracks are as long as the recording, pauses left out.
        if let replay = try? await Self.offMain({ try CallJournal.replay(directory: keeping.journal(id)) }), let start = replay.start,
           let samples = replay.samples.values.max(), samples > 0 {
            ledger.recorded(id, began: start.started.date, seconds: CallTimeline.time(ofFrame: samples))
        }
        guard let queue, await !queue.isFinished else { return await settle(.none) }
        let outcome = await settle(.toCome)
        if await queue.isFinished { return await settle(.allIn) }
        lineWrites[id] = NoteWrites(seconds: lineWaits.note)
        arriving[id] = Task {
            // Where the disk did not take them all, or a track could not be read, the next launch
            // hears the rest again.
            let isWhole = await queue.finished()
            await hold(id)
            defer {
                (arriving[id], lineWrites[id], waits[id]) = (nil, nil, nil)
                release(id)
            }
            var isOver = await queue.isGivenUp
            if !isOver { isOver = await isForgotten(id, keeping) }
            let last = isOver ? await forget(id, keeping) : isWhole ? await settle(.allIn) : nil
            let became = last ?? outcome ?? CallOutcome(id: id, state: .leftAlone)
            dlog("Notetaker", "the last line is in, the call is \(became.state)")
            settled[id] = became.state
            linesCame(became)
            if became.awaitsSummary { awaitsSummary(became) }
            return became
        }
        // For the lines that came while the file was made.
        writeLines(of: id, keeping: keeping)
        return outcome
    }

    /// `keeping` for a call whose note its user may have renamed: where that is now. The folder is
    /// asked as a call asks it, and for no longer.
    private func finding(_ id: UUID, _ keeping: CallKeeping) async -> CallKeeping {
        guard let start = try? await Self.offMain({ try CallJournal.replay(directory: keeping.journal(id)).start }), let folder = start.folder
        else { return keeping }
        var found = keeping
        let end = DispatchTime.now() + folderPatience
        found.noteName = await Self.answer(of: folder, within: folderPatience) { keeping.renamed(start, by: end) } ?? nil
        return found
    }

    /// A line that came once the recording had ended: into the journal, and, once the call has its
    /// outcome, into the note. Until then the note is the save's.
    private func add(_ record: CallJournalRecord, to id: UUID, keeping: CallKeeping) async -> Bool {
        await hold(id)
        defer { release(id) }
        do {
            try await Self.offMain { try CallJournal.append(record, to: keeping.journal(id)) }
        } catch {
            dlog("Notetaker", "a line could not be journaled: \(logged(error))", level: .error)
            return false
        }
        var isSettled = true
        if case .line(let line) = record { isSettled = line.missing != .waiting }
        if isSettled { writeLines(of: id, keeping: keeping) }
        return true
    }

    /// Has the note written for the lines that have come, as often as while the call was recorded.
    /// The last save writes it for the last of them.
    private func writeLines(of id: UUID, keeping: CallKeeping) {
        guard let due = lineWrites[id]?.settled() else { return }
        Task {
            let now = DispatchTime.now()
            if due > now { try? await Task.sleep(nanoseconds: due.uptimeNanoseconds - now.uptimeNanoseconds) }
            await hold(id)
            defer { release(id) }
            // One that was deleted is not written again: whoever asks next ends the call.
            guard lineWrites[id]?.begins(due) == true, await !isForgotten(id, keeping) else { return }
            let keeping = await finding(id, keeping)
            do {
                try await Self.offMain { try keeping.writeLines(keeping.journal(id)) }
                linesCame(nil)
            } catch {
                dlog("Notetaker", "the note could not be written: \(logged(error))", level: .error)
            }
        }
    }

    /// Waits for a call's files and takes them: a line is added to the journal that a move writes
    /// anew, and both write the note.
    private func hold(_ id: UUID) async {
        while !held.insert(id).inserted { await withCheckedContinuation { holds[id, default: []].append($0) } }
    }

    private func release(_ id: UUID) {
        held.remove(id)
        for waiter in holds.removeValue(forKey: id) ?? [] { waiter.resume() }
    }

    /// What became of a call, once its recording has ended and its file and note are written —
    /// or could not be. Returns whoever ended it: the recording stops itself on a full disk. A call
    /// whose lines are still to come is `live` here, and becomes `final` by itself with the last.
    public func outcome(of call: CallSession) async -> CallOutcome {
        await call.outcome?.value ?? CallOutcome(id: call.start.id, state: .leftAlone)
    }

    /// Goes through the journals on the disk, at launch and whenever a call is still owed its
    /// file: each is saved as far as it goes and returned with what became of it. Made twice,
    /// the second time changes nothing.
    ///
    /// No journal is begun on while a call is recorded: it waits for that call's end. A call
    /// started while one is being saved waits for nothing, and the two go on side by side.
    public func recover(choices: NoteChoices) async -> [CallOutcome] {
        let keeping = keeping(choices)
        var found: [CallOutcome] = []
        // Those worked on now are left out of the list: one that is done by the time its turn
        // comes has no journal any more.
        for id in await Self.ids(in: keeping.journals).filter({ !busy.contains($0) && arriving[$0] == nil }) {
            while isRecording {
                await started()
                await call?.waitUntilEnded()
            }
            guard arriving[id] == nil, busy.insert(id).inserted else { continue }
            (settled[id], waits[id]) = (nil, nil)
            if await isForgotten(id, keeping) {
                _ = await forget(id, keeping)
                busy.remove(id)
                continue
            }
            var keeping = keeping
            let queue = await queue(recovering: id, keeping: &keeping)
            let outcome = await settle(id, keeping: keeping, queue: queue, recovering: true)
            if !keeping.isTranscribed, outcome?.state == .live, let journal = try? await Self.offMain({ [keeping] in try CallJournal.replay(directory: keeping.journal(id)) }),
               journal.stop == .none, let engine = journal.start?.engine { waits[id] = .engine(CallEngine.name(of: engine)) }
            busy.remove(id)
            // Settled again, its note may be somewhere else than a move left it.
            movedNotes[id] = nil
            if let outcome { found.append(outcome) }
            if let outcome, outcome.awaitsSummary { awaitsSummary(outcome) }
        }
        // What a crash left of notes that were moved. It may ask a folder that does not answer,
        // and nobody waits for it.
        for id in await Self.ids(in: keeping.waiting).filter({ !busy.contains($0) }) {
            clearing.async { keeping.clearMoved(id) }
        }
        dlog("Notetaker", "recovery: \(found.count) journal(s)")
        return found
    }

    /// Makes a `live` note `final`, as it stands: the journal goes, and with *Delete once the
    /// note is final* the audio. A call that waits for its engine is made to wait no longer: the
    /// lines it has not are ones that could not be transcribed.
    public func finish(_ id: UUID, choices: NoteChoices) async throws {
        if case .engine? = waits[id] { try await letGo(id, finding(id, keeping(choices))) }
        let keeping = await finding(id, keeping(choices))
        try await exclusively(id) {
            guard let replay = try? CallJournal.replay(directory: keeping.journal(id)), replay.start != nil, replay.stop != .none else {
                throw CallError.notStopped
            }
            try keeping.finish(keeping.journal(id), replay)
        }
        waits[id] = nil
    }

    /// Saves a call whole without the lines that wait. Each is journaled as one that failed, as it
    /// would be after its last try, so that a crash in between leaves nothing undecided.
    private func letGo(_ id: UUID, _ keeping: CallKeeping) async throws {
        guard busy.insert(id).inserted else { throw CallError.busy }
        defer { busy.remove(id) }
        try await Self.offMain {
            let directory = keeping.journal(id), replay = try CallJournal.replay(directory: directory)
            guard let start = replay.start, keeping.isInReach(start) else { throw CallError.notStopped }
            var transcript = CallTranscript(replay.lines)
            for line in transcript.lines where line.missing == .waiting {
                if let record = transcript.fail(line.id) { try CallJournal.append(record, to: directory) }
            }
        }
        _ = await settle(id, keeping: keeping, queue: nil, recovering: true)
    }

    // MARK: A call's summary

    /// Whether lines of a call are still to come, its recording being over.
    func isArriving(_ id: UUID) -> Bool { arriving[id] != nil }

    /// A call's note for its summary, wherever it was moved or renamed to since it was seen at `url`.
    func note(of id: UUID, at url: URL) async throws -> (url: URL, text: String) {
        let keeping = keeping(NoteChoices(style: .markdown)), urls = [url, movedNotes[id]].compactMap { $0 }, end = DispatchTime.now() + folderPatience
        return try await Self.offMain { try keeping.read(id, at: urls, by: end) }
    }

    /// Writes a summary into a call's note (`CallKeeping.write`), once nobody else is at its files.
    func write(_ summary: CallSummary, of id: UUID, at url: URL, over before: CallSummary, asked: Bool) async throws -> CallSummary? {
        // Whatever it is: a move, a recovery, the call's own save.
        while busy.contains(id) { try await Task.sleep(for: .milliseconds(100)) }
        let keeping = keeping(NoteChoices(style: .markdown)), urls = [url, movedNotes[id]].compactMap { $0 }, end = DispatchTime.now() + folderPatience
        let written = try await exclusively(id) { try keeping.write(summary, of: id, at: urls, over: before, asked: asked, by: end) }
        // Its last line left it `live` for this, and that is told of it wherever it is still in hand.
        if settled[id] != nil, !FileManager.default.fileExists(atPath: keeping.journal(id).path) { settled[id] = .final }
        return written
    }

    /// A summary that failed is made again when its user asks, and by no launch.
    func gaveUpSummary(of id: UUID, noteIsGone: Bool) async {
        // As `write`: a mark that stayed would have the next launch send it again.
        while busy.contains(id) { try? await Task.sleep(for: .milliseconds(100)) }
        let keeping = keeping(NoteChoices(style: .markdown))
        _ = try? await exclusively(id) { keeping.forgetSummary(of: id) }
        guard noteIsGone else { return }
        // Looked for twice, as by `isForgotten`: it was gone a moment ago, and may have been for that moment.
        try? await Task.sleep(for: .seconds(lineWaits.gone))
        let end = DispatchTime.now() + folderPatience
        _ = try? await exclusively(id) { _ = keeping.dropWithoutNote(id, by: end) }
    }

    /// The notes that wait to be moved, but for the call under way.
    public func waitingNotes() async -> [WaitingNote] {
        // Only its folders are asked for, which no choice moves.
        let keeping = keeping(NoteChoices(style: .markdown))
        return await Self.notes(waitingIn: keeping).filter { !busy.contains($0.id) }
    }

    /// The calls for the Notetaker page: those in the notes folder and those whose notes wait on
    /// this Mac. Nothing is written. Nil once its task is cancelled. `early` is given the ones that
    /// wait before the folder is asked anything, which may take its time.
    ///
    /// A call the app worked on at any moment meanwhile is left out: its note may have been read
    /// as it no longer is. Whoever ends that work asks for the list again.
    public func calls(in folder: URL?, early: (CallListing) -> Void = { _ in }) async -> CallListing? {
        let keeping = keeping(NoteChoices(style: .markdown)), began = DispatchTime.now(), read = UUID()
        workedOn[read] = busy
        defer { workedOn[read] = nil }
        let waiting = await Self.calls(waitingIn: keeping)
        guard !Task.isCancelled else { return nil }
        var scan: CallFolderScan?
        var answer = CallListing.Answer.away
        if let folder {
            early(CallListing(of: folder, waiting: waiting, scan: nil, answer: .reading, atWork: workedOn[read] ?? []))
            (scan, answer) = await Self.scan(folder, patience: listPatience, step: listStep, asked: folderAsked)
        }
        guard !Task.isCancelled else { return nil }
        let listing = CallListing(of: folder, waiting: waiting, scan: scan, answer: answer, atWork: workedOn[read] ?? [])
        dlog("Notetaker", """
            listed \(listing.calls.count) call(s), \(waiting.count) waiting, the folder: \(answer), \
            \((DispatchTime.now().uptimeNanoseconds - began.uptimeNanoseconds) / 1_000_000) ms
            """)
        return listing
    }

    private nonisolated static func calls(waitingIn keeping: CallKeeping) async -> [ListedCall] {
        await notes(waitingIn: keeping).compactMap { note in
            CallFolderScan.head(of: note.url.path).flatMap { ListedCall(head: $0, of: note.url, isWaiting: true) }
        }
    }

    /// What a notes folder holds, one question at a time.
    private nonisolated static func scan(_ folder: URL, patience: TimeInterval, step: TimeInterval,
                                         asked: @escaping @Sendable () -> Void) async -> (CallFolderScan?, CallListing.Answer) {
        let begun = await answer(of: folder, within: patience, for: .list) {
            asked()
            return CallFolderScan(folder)
        }
        guard let begun else { return (nil, .silent) }
        guard var scan = begun else { return (nil, .away) }
        while !scan.isDone, !Task.isCancelled {
            let before = scan
            let next = await answer(of: folder, within: patience, for: .list) {
                asked()
                var after = before
                after.advance(for: step)
                return after
            }
            guard let next else { return (nil, .silent) }
            scan = next
        }
        return (scan, .whole)
    }

    private nonisolated static func notes(waitingIn keeping: CallKeeping) async -> [WaitingNote] {
        await ids(in: keeping.waiting).compactMap { id in keeping.waitingNote(id).map { WaitingNote(id: id, url: $0) } }
    }

    /// What became of the notes that waited when their move was asked for.
    public struct Moved: Equatable, Sendable {
        /// Where each that went is now.
        public var notes: [UUID: URL] = [:]
        /// Those that could not be moved, and wait on.
        public var left: Set<UUID> = []

        public init(notes: [UUID: URL] = [:], left: Set<UUID> = []) {
            (self.notes, self.left) = (notes, left)
        }
    }

    /// Moves every note that waits into the notes folder. One that cannot be moved stays where it
    /// waited and stops none of the others.
    public func moveWaitingNotes(to folder: URL, choices: NoteChoices) async -> Moved {
        var moved = Moved()
        for note in await waitingNotes() {
            if let url = await moveOrLog(note.id, to: folder, choices: choices) {
                moved.notes[note.id] = url
            } else {
                moved.left.insert(note.id)
            }
        }
        dlog("Notetaker", "moved \(moved.notes.count) waiting note(s), \(moved.left.count) left")
        return moved
    }

    private func moveOrLog(_ id: UUID, to folder: URL, choices: NoteChoices) async -> URL? {
        do {
            return try await move(id, to: folder, choices: choices)
        } catch {
            dlog("Notetaker", "a waiting note could not be moved: \(logged(error))", level: .error)
            return nil
        }
    }

    /// Whether a move asked for now waits for another.
    public var isMoving: Bool { movesAhead > 0 }

    /// A call's outcome with its note where it is once the call is saved. One that began with no
    /// folder chosen goes into the one chosen since (`CallOutcome.goes`); `folder` is that.
    public func placed(_ outcome: CallOutcome, of call: CallSession, folder: URL?, choices: NoteChoices) async -> CallOutcome {
        if let folder, outcome.goes(into: folder, chosenAtStart: call.chosenFolder), movedNotes[outcome.id] == nil {
            _ = await moveOrLog(outcome.id, to: folder, choices: choices)
        }
        return asItIs(outcome)
    }

    /// The same for a note that was moved since, by whoever asked for it, or has had its last line.
    public func asItIs(_ outcome: CallOutcome) -> CallOutcome {
        var outcome = outcome
        outcome.state = settled[outcome.id] ?? outcome.state
        guard outcome.waits, let note = movedNotes[outcome.id] else { return outcome }
        (outcome.note, outcome.waits) = (note, false)
        return outcome
    }

    /// Moves a waiting note, with its audio, into the notes folder, and returns where it is now:
    /// for one that was moved while this waited its turn, where that put it. `choices` are the
    /// folder's, so the note's names and links are what they would have been.
    public func move(_ id: UUID, to folder: URL, choices: NoteChoices) async throws -> URL {
        let keeping = keeping(choices), before = lane
        movesAhead += 1
        let turn = Task {
            defer { movesAhead -= 1 }
            await before?.value
            let url = try await exclusively(id) { [movedNotes] in
                if keeping.waitingNote(id) == nil, let moved = movedNotes[id] { return moved }
                return try keeping.move(id, to: folder)
            }
            // Before the next turn begins, which may be for this very note.
            movedNotes[id] = url
            return url
        }
        lane = Task { _ = try? await turn.value }
        return try await turn.value
    }

    private func keeping(_ choices: NoteChoices) -> CallKeeping {
        CallKeeping(support: support, choices: choices, encoder: encoder, reached: reached, beforeClaim: beforeClaim, nameLost: nameLost)
    }

    private func exclusively<T: Sendable>(_ id: UUID, _ work: @Sendable () throws -> T) async throws -> T {
        guard busy.insert(id).inserted else { throw CallError.busy }
        defer { busy.remove(id) }
        await hold(id)
        defer { release(id) }
        return try await Self.offMain(work)
    }

    private nonisolated static func offMain<T: Sendable>(_ work: @Sendable () throws -> T) async throws -> T { try work() }

    /// The calls with a folder in `directory`. Anything else in there is not the app's.
    private nonisolated static func ids(in directory: URL) async -> [UUID] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted().compactMap { UUID(uuidString: $0) }
    }
}

/// What one asker has with each folder: the answers owed past their limit, and, for one that asks
/// a single question at a time, whose turn it is.
private final class FolderQuestions: @unchecked Sendable {
    /// Of its own, so that questions that fill the shared queue's threads do not hold up the
    /// limit they are held to.
    static let limits = DispatchQueue(label: "SpeechText.Notetaker.limits", qos: .userInitiated)

    private struct Turn {
        var id: UUID
        var waiter: CheckedContinuation<Bool, Never>
    }

    /// Guards everything here. No waiter is resumed under it.
    private let lock = NSLock()
    private var owed: [String: Int] = [:]
    private var underWay: Set<String> = []
    private var turns: [String: [Turn]] = [:]
    private var settling: [String: [UUID: CheckedContinuation<Void, Never>]] = [:]

    func isOverdue(_ folder: URL) -> Bool { lock.withLock { owed[folder.path] != nil } }
    func overdue(_ folder: URL) { lock.withLock { owed[folder.path, default: 0] += 1 } }

    /// An overdue answer came after all.
    func answered(_ folder: URL) {
        settle(folder) {
            let left = (owed[folder.path] ?? 0) - 1
            owed[folder.path] = left > 0 ? left : nil
        }
    }

    /// Whether the folder may be asked: once no question to it is under way, or not by `end`.
    func turn(_ folder: URL, by end: DispatchTime) async -> Bool {
        let id = UUID(), path = folder.path
        return await withCheckedContinuation { waiter in
            let isFree = lock.withLock {
                if underWay.insert(path).inserted { return true }
                turns[path, default: []].append(Turn(id: id, waiter: waiter))
                return false
            }
            guard !isFree else { return waiter.resume(returning: true) }
            Self.limits.asyncAfter(deadline: end) { [self] in
                let late = lock.withLock {
                    turns[path]?.firstIndex { $0.id == id }.flatMap { turns[path]?.remove(at: $0) }
                }
                late?.waiter.resume(returning: false)
            }
        }
    }

    /// The question under way is answered, or was not asked: the next has its turn.
    func isOver(_ folder: URL) {
        var next: Turn?
        settle(folder) {
            if turns[folder.path]?.isEmpty == false { next = turns[folder.path]?.removeFirst() } else {
                turns[folder.path] = nil
                underWay.remove(folder.path)
            }
        }
        next?.waiter.resume(returning: true)
    }

    /// Returns once no answer is owed and no question under way, or once its task is cancelled.
    func settled(_ folder: URL) async {
        let id = UUID(), path = folder.path
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                let isSettled = lock.withLock {
                    if isSettled(path) || Task.isCancelled { return true }
                    settling[path, default: [:]][id] = waiter
                    return false
                }
                if isSettled { waiter.resume() }
            }
        } onCancel: {
            lock.withLock { settling[path]?.removeValue(forKey: id) }?.resume()
        }
    }

    private func isSettled(_ path: String) -> Bool { owed[path] == nil && !underWay.contains(path) }

    private func settle(_ folder: URL, _ change: () -> Void) {
        let waiters = lock.withLock {
            change()
            return isSettled(folder.path) ? settling.removeValue(forKey: folder.path) ?? [:] : [:]
        }
        for waiter in waiters.values { waiter.resume() }
    }
}

/// Which of two threads came first.
final class First: @unchecked Sendable {
    private let lock = NSLock()
    private var isTaken = false

    /// `won` runs before the other can learn that it lost.
    func isFirst(_ won: () -> Void = {}) -> Bool {
        lock.withLock {
            guard !isTaken else { return false }
            isTaken = true
            won()
            return true
        }
    }
}

/// A start under way, for a Mac that goes to sleep in the middle of it: the one thing the thread
/// that starts the call and the main thread both hold.
private final class Opening: @unchecked Sendable {
    /// Guards everything here.
    private let lock = NSCondition()
    private var session: CallSession?
    private var isOver = false
    private var endsAtOnce = false

    /// The start's own thread says it is over, with its call or, when it failed, without.
    func isOver(_ session: CallSession?) {
        lock.lock()
        (self.session, isOver) = (session, true)
        let endsAtOnce = endsAtOnce
        lock.broadcast()
        lock.unlock()
        if endsAtOnce { session?.stop(.sleep) }
    }

    /// The call to end, waited for until `limit` is over; nil when there is none by then.
    func end(within limit: TimeInterval) -> CallSession? {
        lock.lock()
        defer { lock.unlock() }
        let until = Date(timeIntervalSinceNow: limit)
        while !isOver, lock.wait(until: until) {}
        endsAtOnce = !isOver
        return session
    }
}
