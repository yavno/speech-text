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

/// One call while it is recorded: its two captures go through the timeline into the journal,
/// and its note is written as `recording`. It ends by closing the journal and no more; what
/// becomes of the journal is `CallKeeping`'s, the same after a stop as after a crash.
///
/// Every call is synchronous and may come from any thread, so that a quit or the Mac going to
/// sleep can close the journal before it lets go. `Notetaker` makes it and keeps it.
///
/// `@unchecked Sendable`: `lock` guards every `var`; `stopping` is held through a whole stop, so
/// that a second one returns only once the first has closed the journal. `stopping` is taken
/// before `lock`, and no capture is stopped under `lock`, since it delivers its last buffers then.
public final class CallSession: @unchecked Sendable {
    /// What the journal opened with; `start.id` is the note's id.
    public let start: CallJournalStart

    private let sources: [(track: CallTrack, source: CallAudioSource)]
    private let clock: CallClock
    private let writer: CallJournalWriter
    private let keeping: CallKeeping
    /// The note's writes, in order and off the audio's way: a notes folder on a slow volume
    /// holds up neither a buffer nor a pause.
    private let notes = DispatchQueue(label: "SpeechText.CallSession.notes", qos: .utility)

    private let stopping = NSLock()
    private let lock = NSLock()
    private var timeline: CallTimeline
    private var state = CallPhase.recording
    private var stopAsked = false
    private var failure: CallTrouble?
    private var silent: Set<CallTrack> = []
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(start: CallJournalStart, microphone: CallAudioSource, call: CallAudioSource, clock: CallClock,
         writer: CallJournalWriter, keeping: CallKeeping) {
        self.start = start
        sources = [(.microphone, microphone), (.call, call)]
        self.clock = clock
        self.writer = writer
        self.keeping = keeping
        timeline = CallTimeline(start: clock.hostTime())
    }

    public var phase: CallPhase { lock.withLock { state } }

    /// What stopped the recording, when it was not asked to stop.
    public var trouble: CallTrouble? { lock.withLock { failure } }

    /// The tracks whose capture could not start: the call is recorded without them.
    public var missing: Set<CallTrack> { lock.withLock { silent } }

    /// How long the recording is, pauses cut out.
    public var recorded: TimeInterval {
        let now = clock.hostTime()
        return lock.withLock { timeline.time(at: now, now: now) }
    }

    /// Starts both captures. One that cannot start leaves the call to the other; with neither
    /// there is nothing to record, and it throws with the journal closed.
    func begin() throws {
        for (track, source) in sources {
            do {
                try source.start { [weak self] in self?.take($0, for: track) }
            } catch {
                dlog("Notetaker", "the \(track.rawValue) track could not start: \(logged(error))", level: .error)
                lock.withLock { _ = silent.insert(track) }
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
        guard state != .ended, failure == nil else { return }
        let writes = timeline.place(track, hostTime: buffer.hostTime, frameCount: buffer.samples.count, now: now)
        do {
            try buffer.samples.withUnsafeBufferPointer { try writer.append(writes, of: $0, to: track) }
        } catch {
            // Nothing more is written after the first failure: the timeline counts samples the
            // file does not hold, so what came next would be placed early. The stop waits for
            // this very delivery to return, so it is made from another thread.
            failure = CallTrouble(writing: error)
            dlog("Notetaker", "the journal could not be written, stopping: \(logged(error))", level: .error)
            DispatchQueue.global(qos: .userInitiated).async { self.stop() }
        }
    }

    /// Nothing is recorded from this moment until `resume`.
    public func pause() {
        let now = clock.hostTime()
        let paused = lock.withLock {
            guard state == .recording, !stopAsked else { return false }
            timeline.pause(at: now, now: now)
            state = .paused
            return true
        }
        if paused { writeNote() }
    }

    public func resume() {
        let now = clock.hostTime()
        lock.withLock {
            guard state == .paused, !stopAsked else { return }
            timeline.resume(at: now, now: now)
            state = .recording
        }
    }

    /// Ends the recording and returns once its journal is closed and on the disk: the user's
    /// stop, the Mac about to sleep, and a quit, logout or shutdown that goes ahead are all
    /// this. The file and the note come after it (`Notetaker.outcome(of:)`), and a process that
    /// ends before they do leaves them to the next launch.
    public func stop() {
        let asked = clock.hostTime(), date = clock.date()
        stopping.lock()
        defer { stopping.unlock() }
        guard phase != .ended else { return }
        lock.withLock { stopAsked = true }
        for (track, source) in sources where !missing.contains(track) { source.stop() }

        lock.lock()
        // After a failed write the timeline and the files disagree, so the shorter track is left
        // as a crash would leave it, and the encoder fills it (`CallTracks.samples`).
        let owed = timeline.end(at: asked, now: clock.hostTime())
        if failure == nil {
            do {
                for (track, count) in owed { try writer.appendSilence(count, to: track) }
            } catch {
                failure = CallTrouble(writing: error)
            }
        }
        // Without this record the end is read off the files' times (`CallKeeping.ended`).
        do { try writer.record(.ended(date)) } catch { failure = failure ?? CallTrouble(writing: error) }
        do { try writer.synchronize() } catch { dlog("Notetaker", "the journal was not flushed: \(logged(error))", level: .error) }
        writer.close()
        state = .ended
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
                if state != .ended { waiters.append(waiter) }
                return state == .ended
            }
            if ended { waiter.resume() }
        }
        await withCheckedContinuation { waiter in notes.async { waiter.resume() } }
    }

    /// The note while the call runs: at the start and at every pause, and the stop's writes come
    /// after. The write every 15 s is for lines that have settled, and there are none yet.
    private func writeNote() {
        notes.async { [keeping, start] in
            do {
                _ = try keeping.write(CallJournalReplay(start: start), status: .recording, audio: false)
            } catch {
                // The journal holds the call; the note is written again at the next pause or stop.
                dlog("Notetaker", "the note could not be written: \(logged(error))", level: .error)
            }
        }
    }
}
