// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - A call being recorded

public enum CallPhase: Equatable, Sendable {
    case recording
    case paused
    /// The journal is closed: nothing more is recorded, and a quit loses nothing.
    case ended
}

/// Who ended a recording.
public enum CallEnding: Equatable, Sendable {
    /// The user: a stop, or a quit or an update they agreed to.
    case asked
    /// The call itself, which had ended by then (`CallEndWatch`).
    case callEnded
    /// The Mac going to sleep.
    case sleep
    /// A write that failed (`CallSession.trouble`).
    case trouble(CallTrouble)
}

/// One call while it is recorded: its two captures go through the timeline into the journal,
/// and its note is written as `recording`, with the lines a `CallTranscriptionQueue` makes of the
/// journal, where there is one. It ends by closing the journal and no more; what becomes of the
/// journal is `CallKeeping`'s, the same after a stop as after a crash.
///
/// Every call is synchronous and may come from any thread, so that a quit or the Mac going to
/// sleep can close the journal before it lets go. `Notetaker` makes it and keeps it.
///
/// `@unchecked Sendable`: `lock` guards every `var` but `shown`, which has a lock of its own;
/// `stopping` is held through a whole stop, so that a second one returns only once the first has
/// closed the journal. `stopping` is taken before `lock` and `lock` before `showing`, and no
/// capture is stopped under `lock`, since it delivers its last buffers then.
///
/// `lock` is held while a buffer is placed and written, which is what keeps a track's writes in
/// the order the timeline placed them, and while the journal is flushed. So whoever only asks —
/// the menu, the banner, a quit on the main thread — reads `shown`, which no disk holds up.
public final class CallSession: @unchecked Sendable {
    /// What the journal opened with; `start.id` is the note's id.
    public let start: CallJournalStart
    /// The notes folder that was chosen when the call began. `start.folder` is nil where this is
    /// not when the folder did not answer in time: the call then goes on as with one away.
    public let chosenFolder: URL?
    /// Whether the call began without the folder chosen for it. Its note waits as with a folder
    /// that is away, but nothing was written to that folder, so nothing is said to have failed
    /// there.
    public var beganWithoutItsFolder: Bool { start.folder == nil && chosenFolder != nil }

    private let sources: [(track: CallTrack, source: CallAudioSource)]
    private let clock: CallClock
    private let writer: CallJournalWriter
    let keeping: CallKeeping
    /// The note's writes, in order and off the audio's way: a notes folder on a slow volume
    /// holds up neither a buffer nor a pause.
    private let notes = DispatchQueue(label: "SpeechText.CallSession.notes", qos: .utility)

    private let stopping = NSLock()
    private let lock = NSLock()
    private var timeline: CallTimeline
    private var stopAsked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// What the timeline placed and the journal took, which after a failed write is less.
    private var journaled: [CallTrack: Int] = [:]
    private var queue: CallTranscriptionQueue?
    /// When the call seemed to end, while that is asked about: no line is made of what comes after.
    private var seemsOver: TimeInterval?

    /// What the session shows of itself.
    private struct Shown {
        var phase = CallPhase.recording
        var trouble: CallTrouble?
        var missing: Set<CallTrack> = []
        var ending: CallEnding?
        /// The timeline as it was at the last pause, resume or end, all that a time is read from.
        var timeline: CallTimeline
        /// What becomes of the call (`Notetaker.outcome(of:)`), kept here so that it lasts as long
        /// as someone can ask.
        var outcome: Task<CallOutcome, Never>?
        var transcript = CallTranscript()
        var writes: NoteWrites
        var engineLack: CallEngine.Lack?
        var sent: String?
    }

    private let showing = NSLock()
    private var shown: Shown

    init(start: CallJournalStart, microphone: CallAudioSource, call: CallAudioSource, clock: CallClock,
         writer: CallJournalWriter, keeping: CallKeeping, chosenFolder: URL?, noteSeconds: TimeInterval = STTTuning.callNoteSeconds) {
        self.start = start
        self.chosenFolder = chosenFolder
        sources = [(.microphone, microphone), (.call, call)]
        self.clock = clock
        self.writer = writer
        self.keeping = keeping
        timeline = CallTimeline(start: clock.hostTime())
        shown = Shown(timeline: timeline, writes: NoteWrites(seconds: noteSeconds))
    }

    /// The call's title, or its app when no calendar named it.
    public var name: String { start.title ?? start.app }

    public var phase: CallPhase { showing.withLock { shown.phase } }

    /// What went wrong with the recording: the write that failed and stopped it, or, once it has
    /// ended, an end or a flush the disk did not take, after which a loss of power may cost some
    /// of what was recorded last.
    public var trouble: CallTrouble? { showing.withLock { shown.trouble } }

    /// Who ended the recording; nil until a stop begins.
    public var ending: CallEnding? { showing.withLock { shown.ending } }

    /// The tracks whose capture could not start: the call is recorded without them.
    public var missing: Set<CallTrack> { showing.withLock { shown.missing } }

    /// What was said so far: every line, those that still wait for their text included. It goes on
    /// changing after the recording has ended, until the last line is in.
    public var transcript: CallTranscript { showing.withLock { shown.transcript } }

    /// Why the call has no transcript at all; nil for one that has an engine to make it.
    public internal(set) var engineLack: CallEngine.Lack? {
        get { showing.withLock { shown.engineLack } }
        set { showing.withLock { shown.engineLack = newValue } }
    }

    /// Where what is said is sent, for the call's first seconds (`STTTuning.callSentSeconds`): the
    /// engine may be another than the one its user last read about.
    public internal(set) var sent: String? {
        get { recorded < STTTuning.callSentSeconds ? showing.withLock { shown.sent } : nil }
        set { showing.withLock { shown.sent = newValue } }
    }

    /// What is wrong with the call's lines at this moment.
    public var linesTrouble: CallLinesTrouble? { engineLack.map { .noEngine($0) } ?? transcript.trouble(at: recorded) }

    /// How long the recording is, pauses cut out.
    public var recorded: TimeInterval {
        let now = clock.hostTime()
        return showing.withLock { shown.timeline.time(at: now, now: now) }
    }

    var outcome: Task<CallOutcome, Never>? {
        get { showing.withLock { shown.outcome } }
        set { showing.withLock { shown.outcome = newValue } }
    }

    /// Called under `lock`, so that what is shown changes in the order it happened.
    private func show(_ phase: CallPhase) {
        showing.withLock { (shown.phase, shown.timeline) = (phase, timeline) }
    }

    /// The first trouble is the one that ended the recording.
    private func fail(_ error: Error) {
        showing.withLock { shown.trouble = shown.trouble ?? CallTrouble(writing: error) }
    }

    /// Starts both captures. One that cannot start leaves the call to the other; with neither
    /// there is nothing to record, and it throws with the journal closed.
    func begin() throws {
        for (track, source) in sources {
            do {
                try source.start { [weak self] in self?.take($0, for: track) }
            } catch {
                dlog("Notetaker", "the \(track.rawValue) track could not start: \(logged(error))", level: .error)
                showing.withLock { _ = shown.missing.insert(track) }
            }
        }
        guard missing.count < sources.count else {
            writer.close()
            throw CallStartError.nothingToRecord
        }
        writeNote()
    }

    private func take(_ buffer: CallAudioBuffer, for track: CallTrack) {
        let now = clock.hostTime()
        lock.lock()
        defer { lock.unlock() }
        guard phase != .ended, trouble == nil else { return }
        let writes = timeline.place(track, hostTime: buffer.hostTime, frameCount: buffer.samples.count, now: now)
        do {
            try buffer.samples.withUnsafeBufferPointer { try writer.append(writes, of: $0, to: track) }
            journaled[track] = timeline.written[track]
            // A buffer left out for a pause says that everything before the pause has come.
            if phase == .paused, writes.isEmpty { queue?.pause(track) } else if let samples = journaled[track], seemsOver == nil { queue?.wrote(track, upTo: samples) }
        } catch {
            // The recording ends here (`CallTimeline.place`): nothing more goes to either track.
            // The stop waits for this very delivery to return, so it is made from another thread.
            fail(error)
            dlog("Notetaker", "the journal could not be written, stopping: \(logged(error))", level: .error)
            // Not the shared queue's, which questions to a folder that hangs may hold.
            DispatchQueue(label: "SpeechText.CallSession.stop", qos: .userInitiated).async { self.stop() }
        }
    }

    /// Nothing is recorded from this moment until `resume`: the moment of the call, however long
    /// it then takes. It waits for a write to the journal that is under way, so on a slow disk it
    /// can hold up whoever calls it, as no property here does. Call it off the main thread, and
    /// show the pause once `phase` says it; one call after the other, since a pause and a resume
    /// on two threads come in either order.
    public func pause() {
        let now = clock.hostTime()
        let paused = lock.withLock {
            guard phase == .recording, !stopAsked else { return false }
            timeline.pause(at: now, now: now)
            show(.paused)
            return true
        }
        if paused { writeNote() }
    }

    /// Recording goes on from this moment. It waits for the journal as `pause` does.
    public func resume() {
        let now = clock.hostTime()
        lock.withLock {
            guard phase == .paused, !stopAsked else { return }
            timeline.resume(at: now, now: now)
            for track in CallTrack.allCases { queue?.pause(track) }
            show(.recording)
        }
    }

    /// The call seems to have ended at `time`, on the clock's host time. It is recorded on, since that is
    /// only asked, and what comes now is not transcribed until it is known: the user may be speaking to
    /// somebody in the room.
    public func seemsOver(since time: TimeInterval) {
        lock.withLock {
            guard phase != .ended, seemsOver == nil else { return }
            seemsOver = time
            let now = clock.hostTime()
            do { try writer.record(.mark(CallMark(.endSuspected, at: timeline.time(at: time, now: now)))) } catch {
                dlog("Notetaker", "a mark could not be journaled: \(logged(error))", level: .error)
            }
        }
    }

    /// It goes on after all, and so do its lines.
    public func goesOn() {
        lock.withLock {
            guard seemsOver != nil, phase != .ended else { return }
            seemsOver = nil
            queue.map(tell)
        }
    }

    /// Ends the recording and returns once its journal is closed and flushed, `trouble` saying so
    /// when it was not: the user's
    /// stop, the Mac about to sleep, and a quit, logout or shutdown that goes ahead are all
    /// this. The file and the note come after it (`Notetaker.outcome(of:)`), and a process that
    /// ends before they do leaves them to the next launch.
    ///
    /// `ending` is who asks. A write that failed before they did has ended the recording already,
    /// and its own stop may come second.
    ///
    /// One that comes while the call seems to be over (`seemsOver`), whoever asks, ends the recording there
    /// and not now: what was recorded since is taken back, and the lines that began after it with it. A line
    /// that was being said then stays whole.
    public func stop(_ ending: CallEnding = .asked) {
        let asked = clock.hostTime(), date = clock.date()
        stopping.lock()
        defer { stopping.unlock() }
        guard phase != .ended else { return }
        showing.withLock { shown.ending = shown.trouble.map { .trouble($0) } ?? ending }
        lock.withLock { stopAsked = true }
        for (track, source) in sources where !missing.contains(track) { source.stop() }

        lock.lock()
        // After a failed write the silence owed is counted from samples that never reached the
        // file, so it is dropped and the shorter track left as a crash would leave it, for the
        // encoder to fill (`CallTracks.samples`).
        let over = seemsOver
        let owed = timeline.end(at: over ?? asked, now: clock.hostTime())
        if trouble == nil {
            do {
                for (track, count) in owed {
                    try writer.appendSilence(count, to: track)
                    journaled[track] = timeline.written[track]
                }
            } catch {
                fail(error)
            }
        }
        if let over, trouble == nil {
            let end = timeline.time(at: over, now: over)
            let last = queue?.isOver(at: CallTimeline.frames(end)) ?? [:]
            do {
                for track in CallTrack.allCases {
                    let last = last[track] ?? CallTimeline.frames(end)
                    // The queue takes them out too, but a quit does not wait for it, and the next launch
                    // would look for their audio.
                    for line in transcript.lines where line.track == track && !line.isEdited && CallTimeline.frames(line.start) >= last {
                        try writer.record(.lineRemoved(line.id))
                    }
                    try writer.cut(track, to: last)
                    journaled[track] = journaled[track].map { min($0, last) }
                }
            } catch { fail(error) }
        }
        // Without this record the end is read off the files' times (`CallKeeping.ended`).
        do { try writer.record(.ended(over.map { date.addingTimeInterval($0 - asked) } ?? date)) } catch { fail(error) }
        do {
            try writer.synchronize()
        } catch {
            fail(error)
            dlog("Notetaker", "the journal was not flushed: \(logged(error))", level: .error)
        }
        writer.close()
        // A write that failed may have left sound in the file that nobody was told of. The files say how
        // much; the timeline's counts are ahead of them by then.
        if trouble != nil {
            for track in CallTrack.allCases {
                let file = CallJournal.url(of: track, in: keeping.journal(start.id))
                if let bytes = try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int { journaled[track] = bytes / 2 }
            }
        }
        show(.ended)
        queue.map(endLines)
        let waiting = waiters
        waiters = []
        lock.unlock()
        dlog("Notetaker", "recording ended at \(Int(recorded)) s")
        for waiter in waiting { waiter.resume() }
    }

    /// Returns once the recording has ended, whoever ended it, and its own writes of the note
    /// are done, so that none lands after the ones the stop makes.
    func waitUntilEnded() async {
        await withCheckedContinuation { waiter in
            let ended = lock.withLock {
                if phase != .ended { waiters.append(waiter) }
                return phase == .ended
            }
            if ended { waiter.resume() }
        }
        await notesWritten()
    }

    /// Returns once every write of the note asked for so far is done.
    public func notesWritten() async {
        await withCheckedContinuation { waiter in notes.async { waiter.resume() } }
    }

    // MARK: Its lines

    /// Has `queue` make the call's lines, from its first second on whenever this is called: it reads
    /// the journal, and has only to be told how far that goes.
    func transcribe(with queue: CallTranscriptionQueue) {
        lock.withLock {
            self.queue = queue
            if phase == .ended { endLines(queue) } else if seemsOver == nil { tell(queue) }
        }
    }

    private func tell(_ queue: CallTranscriptionQueue) {
        for (track, samples) in journaled { queue.wrote(track, upTo: samples) }
    }

    private func endLines(_ queue: CallTranscriptionQueue) {
        tell(queue)
        queue.end()
    }

    /// A line's record for the journal; nil once the recording has ended and its writer is closed,
    /// and false when the disk did not take it.
    func record(_ record: CallJournalRecord) -> Bool? {
        do {
            try writer.record(record)
            return true
        } catch CallJournalError.stopped {
            return nil
        } catch {
            dlog("Notetaker", "a line could not be journaled: \(logged(error))", level: .error)
            return false
        }
    }

    /// The transcript has changed, with a line settled or not: the note is written for those that
    /// have.
    func show(_ transcript: CallTranscript, settled: Bool) {
        let due = showing.withLock {
            shown.transcript = transcript
            return settled ? shown.writes.settled() : nil
        }
        if let due { writeNote(at: due) }
    }

    /// The note while the call runs: at the start, at every pause and for the lines that come, and
    /// the stop's writes come after. `due` is a write for lines, at its time.
    func writeNote(at due: DispatchTime? = nil) {
        notes.asyncAfter(deadline: due ?? .now()) { [self] in
            // A pause held up past the stop asks for its write too late: the note is the stop's
            // from then on. One that began before waits its turn in `waitUntilEnded`.
            guard phase != .ended else { return }
            let lines = showing.withLock { shown.writes.begins(due) ? shown.transcript.lines : nil }
            guard let lines else { return }
            // Its user may have renamed it since the last time.
            var keeping = keeping
            keeping.noteName = keeping.renamed(start, by: .now() + Notetaker.folderPatience)
            do {
                _ = try keeping.write(CallJournalReplay(start: start, lines: lines), status: .recording, audio: false)
            } catch {
                // The journal holds the call; the note is written again at the next pause or stop.
                dlog("Notetaker", "the note could not be written: \(logged(error))", level: .error)
            }
        }
    }
}

/// When a call's note is written for the lines that come, while it is recorded and after: no more
/// often than every `seconds`, whatever else has it written, and always for the last of them.
struct NoteWrites {
    let seconds: TimeInterval
    private var last: DispatchTime
    private var due: DispatchTime?

    init(seconds: TimeInterval, now: DispatchTime = .now()) { (self.seconds, last) = (seconds, now) }

    /// A line has settled: when to write for it, or nil when a write on its way will have it.
    mutating func settled() -> DispatchTime? {
        guard due == nil else { return nil }
        due = last + seconds
        return due
    }

    /// Whether the write that was due then, or that is for something else, is to be made now. One
    /// that another came before is not: the lines since have a later one of their own.
    mutating func begins(_ due: DispatchTime? = nil, now: DispatchTime = .now()) -> Bool {
        guard due == nil || due == self.due else { return false }
        (last, self.due) = (now, nil)
        return true
    }
}
