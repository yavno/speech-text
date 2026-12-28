// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import os

/// What turns a call's audio into lines. It is asked for as a call begins and is that call's to
/// its end, as a dictation's settings are.
public struct CallHearing: Sendable {
    /// Waited for before the first window is judged, since it may be loading still; with none, a
    /// window is judged by its loudness, as a dictation is.
    var detector: @Sendable () async -> (any VoiceActivityDetector)?
    /// Who that is, for the call's journal (`CallEngine.party`).
    var party: String
    /// What leaves this Mac and to whom, said as the call begins; nil when nothing does.
    var sent: String?
    /// Takes an utterance as it takes a recording retried from History.
    var transcriber: any BatchTranscriber
    /// The one language every utterance is in; nil leaves the engine to detect it.
    var language: String?
    /// What its requests are counted by in the calls' ledger; nil counts none.
    var meter: UsageMeter?
    /// The Dictionary's corrections of a line's final text (`RecordingConfiguration.finished`).
    var corrected: @Sendable (String) -> String
}

/// Turns one call into lines: hears both tracks through the voice detector, cuts them into
/// utterances and has them transcribed one at a time, while the call is recorded and after it, or
/// after a crash.
///
/// It reads the audio from the journal's files, where the recording has put it already, and is
/// told only how far they go. So the recording waits for nothing here, whatever the detector or a
/// vendor does; a queue that falls behind holds no audio but the window and the one utterance it
/// works on; and a line's time is its place in the file. And a journal found at launch is the same
/// work, begun where its lines end (docs/decisions.md › A call's lines come from its journal).
actor CallTranscriptionQueue {
    /// How long it waits for what, so that a test need not.
    struct Waits: Sendable {
        var answer = STTTuning.callAnswerSeconds
        var refused = STTTuning.callRefusedSeconds
        var last = STTTuning.callLastTrySeconds
        var note = STTTuning.callNoteSeconds
        var gone = STTTuning.callNoteGoneSeconds
        /// Returns when a line that found no network is to be tried again.
        var network: @Sendable () async -> Void = { await NetworkPath.back(within: STTTuning.callOfflineSeconds) }
    }

    private let directory: URL
    private let hearing: CallHearing
    private let waits: Waits
    /// Puts a record into the journal, and false says that it is not there.
    private let journal: @Sendable (CallJournalRecord) async -> Bool
    /// Told of every change to the transcript, and whether it is one for the note: a line settled.
    private let changed: @Sendable (CallTranscript, _ settled: Bool) -> Void
    /// Told of every request that was made, for the calls' ledger.
    private let used: @Sendable (UsageEvent) async -> Void
    /// Told when a line finds no network, and when one is no longer without.
    private let offline: @Sendable (Bool) async -> Void
    /// Asked before every request; after a no there is never another.
    private let isWanted: @Sendable () async -> Bool
    private(set) var isGivenUp = false

    private(set) var transcript: CallTranscript

    /// `found` is the journal as it was read back at launch; nil for a call that is only starting.
    init(_ directory: URL, hearing: CallHearing, found: CallJournalReplay? = nil, waits: Waits = Waits(),
         journal: @escaping @Sendable (CallJournalRecord) async -> Bool,
         changed: @escaping @Sendable (CallTranscript, _ settled: Bool) -> Void,
         used: @escaping @Sendable (UsageEvent) async -> Void = { _ in },
         offline: @escaping @Sendable (Bool) async -> Void = { _ in },
         isWanted: @escaping @Sendable () async -> Bool = { true }) {
        (self.directory, self.hearing, self.waits, self.journal, self.changed) = (directory, hearing, waits, journal, changed)
        (self.used, self.offline, self.isWanted) = (used, offline, isWanted)
        transcript = CallTranscript(found?.lines ?? [])
        // Of a line that failed before the crash only the last try is left.
        triedAgain = Set(transcript.lines.filter { $0.missing == .failed }.map(\.id))
        for track in CallTrack.allCases {
            let from = CallTimeline.frames(found?.cut[track] ?? 0)
            ears[track] = Ear(file: try? FileHandle(forReadingFrom: CallJournal.url(of: track, in: directory)),
                              cutter: UtteranceCutter(from: from))
        }
        for (track, samples) in found?.samples ?? [:] { wrote(track, upTo: samples) }
        queued.continuation.yield()
        Task(priority: .utility) { await listen() }
        Task(priority: .utility) { await transcribe() }
    }

    // MARK: What the recording tells

    private struct Recording {
        var samples: [CallTrack: Int] = [:]
        /// Where each pause of the user's is in the tracks.
        var pauses: [CallTrack: [Int]] = [:]
        var isOver = false
        /// Where the tracks end when the recording went on past the call: nothing after it is anybody's line.
        var last: [CallTrack: Int]?
        /// What is a line of each track's by now.
        var utterances: [CallTrack: [Range<Int>]] = [:]
    }

    private nonisolated let recording = OSAllocatedUnfairLock(initialState: Recording())
    private nonisolated let written = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))

    /// So many samples are in a track's file. From the capture's own thread, which it costs a
    /// number, and a wake-up for every whole window.
    nonisolated func wrote(_ track: CallTrack, upTo samples: Int) {
        let isWindow = recording.withLock { state in
            defer { state.samples[track] = samples }
            return samples / UtteranceCutter.window != (state.samples[track] ?? 0) / UtteranceCutter.window
        }
        if isWindow { written.continuation.yield() }
    }

    /// What is written of the track ends at a pause the user made: speech on the two sides of it
    /// is not one utterance, however close the file has them.
    nonisolated func pause(_ track: CallTrack) {
        let isNew = recording.withLock { state in
            let samples = state.samples[track] ?? 0
            guard state.pauses[track]?.last != samples else { return false }
            state.pauses[track, default: []].append(samples)
            return true
        }
        if isNew { written.continuation.yield() }
    }

    /// The call ended at `end`, and the recording is to be cut back to what this returns: there, or where
    /// the line that was being said ends. Asked before it is cut, and before `end()`.
    nonisolated func isOver(at end: Int) -> [CallTrack: Int] {
        recording.withLock { state in
            var last: [CallTrack: Int] = [:]
            for track in CallTrack.allCases {
                last[track] = state.utterances[track, default: []].first { $0.contains(end) }?.upperBound ?? end
                state.pauses[track]?.removeAll { $0 >= last[track]! }
            }
            state.last = last
            return last
        }
    }

    /// Nothing more is written.
    nonisolated func end() {
        recording.withLock { $0.isOver = true }
        written.continuation.yield()
    }

    // MARK: From audio to utterances

    private struct Ear {
        var file: FileHandle?
        var cutter: UtteranceCutter
        /// Nil with no detector.
        var stream: (any VoiceActivityStream)?
        /// How many of the track's pauses have ended a stretch: one may be where the next window
        /// begins, and has to end what was heard before it once and not again.
        var pauses = 0
        var isDone = false
    }

    private var ears: [CallTrack: Ear] = [:]
    private var detector: (any VoiceActivityDetector)?
    /// Tells the call's echo in the microphone from its user, as the microphone is heard.
    private var echo = EchoFilter()
    /// Lines with the echo in most of them, whose words are looked for among the call's.
    private var echoed: Set<UUID> = []
    /// Everything that was said is cut.
    private var isHeard = false
    /// A track could not be read to its end, so something in it may never have been heard.
    private var isUnread = false

    private func listen() async {
        detector = await hearing.detector()
        if detector == nil { dlog("Notetaker", "there is no voice detector, the call is cut by its loudness", level: .error) }
        for track in CallTrack.allCases { ears[track]!.stream = detector?.stream() }
        for await _ in written.stream {
            while !isGivenUp, let (track, frames, end) = nextWindow() { await hear(frames, of: track, end: end) }
            if isGivenUp || ears.values.allSatisfy(\.isDone) { break }
        }
        // Lines of what was said after the call, heard before anyone knew that it was over.
        if let last = recording.withLock({ $0.last }) {
            for line in transcript.lines where CallTimeline.frames(line.start) >= last[line.track]! { await change(transcript.remove(line.id)) }
        }
        isHeard = true
        queued.continuation.yield()
    }

    /// What a stretch of a track ends at.
    private enum End { case pause, recording }

    /// The next window there is, of the track that is further behind, so that a journal's lines
    /// come in the order they were said. The last of a stretch may be short, or empty.
    private func nextWindow() -> (CallTrack, Range<Int>, End?)? {
        let state = recording.withLock { $0 }
        let behind = ears.filter { !$0.value.isDone }.sorted {
            ($0.value.cutter.position, $0.key.rawValue) < ($1.value.cutter.position, $1.key.rawValue)
        }
        for (track, ear) in behind {
            let from = ear.cutter.position, samples = min(state.samples[track] ?? 0, state.last?[track] ?? .max)
            let pause = state.pauses[track]?.dropFirst(ear.pauses).first
            if let end = pause ?? (state.isOver ? max(samples, from) : nil), from + UtteranceCutter.window >= end {
                return (track, from..<end, pause == nil ? .recording : .pause)
            }
            let next = from..<from + UtteranceCutter.window
            // What the loudspeakers played has to be there to be known again. Not before a pause, which
            // could then last as long as it likes.
            if track == .microphone, pause == nil, !state.isOver, state.samples[.call] ?? 0 < next.upperBound,
               samples - from < CallTimeline.frames(STTTuning.callEchoWaitSeconds) { continue }
            if next.upperBound <= samples { return (track, next, nil) }
        }
        return nil
    }

    private func hear(_ frames: Range<Int>, of track: CallTrack, end: End?) async {
        if !frames.isEmpty {
            guard let pcm = samples(frames, of: track) else {
                // Cut back under this very window: what is left of it is asked for next.
                if let last = recording.withLock({ $0.last?[track] }), frames.upperBound > last { return }
                // Not for the detector to mend: the audio itself is not there to read. What was not
                // cut yet is left to the next launch, with the rest of the track.
                ears[track]!.isDone = true
                isUnread = true
                return
            }
            let window = Self.floats(pcm)
            // Where nothing says, judged by its loudness alone: nothing is lost to that.
            var probability: Float = AudioBufferWriter.peak(ofPCM16: pcm) >= STTTuning.silencePeakFloor ? 1 : 0
            do {
                if let stream = ears[track]!.stream { probability = try await stream.speechProbability(window) }
            } catch {
                dlog("Notetaker", "the voice detector failed on a window: \(logged(error))", level: .error)
            }
            // The others' voices are lines of their own track already.
            if track == .microphone, echo.take(Self.whole(window), call: played(frames)).isEcho { probability = 0 }
            if let utterance = ears[track]!.cutter.take(window, probability: probability) { await cut(utterance, of: track) }
        }
        guard let end else { return }
        if let utterance = ears[track]!.cutter.end() { await cut(utterance, of: track) }
        if end == .pause {
            ears[track]!.pauses += 1
            ears[track]!.stream = detector?.stream()
        } else {
            ears[track]!.isDone = true
        }
    }

    private func cut(_ whole: Range<Int>, of track: CallTrack) async {
        let frames = recording.withLock { state in
            let frames = whole.clamped(to: 0..<(state.last?[track] ?? .max))
            state.utterances[track, default: []].append(frames)
            return frames
        }
        guard !frames.isEmpty else { return }
        let line = CallLine(track: track, speaker: track == .microphone ? CallLine.user : 1,
                            start: CallTimeline.time(ofFrame: frames.lowerBound), end: CallTimeline.time(ofFrame: frames.upperBound),
                            text: "", missing: .waiting)
        await change(transcript.add(line), settles: false)
        queued.continuation.yield()
    }

    /// A stretch of a track as its file has it; nil when it cannot be read.
    private func samples(_ frames: Range<Int>, of track: CallTrack) -> Data? {
        guard let file = ears[track]!.file else { return nil }
        do {
            try file.seek(toOffset: UInt64(frames.lowerBound * 2))
            let data = try file.read(upToCount: frames.count * 2) ?? Data()
            if data.count == frames.count * 2 { return data }
            dlog("Notetaker", "the \(track.rawValue) track is shorter than it was said to be", level: .error)
        } catch {
            dlog("Notetaker", "the \(track.rawValue) track could not be read: \(logged(error))", level: .error)
        }
        return nil
    }

    private static func whole(_ samples: [Float]) -> [Float] {
        samples + [Float](repeating: 0, count: max(0, EchoFilter.window - samples.count))
    }

    /// A window of the call's track, silent where that has nothing, or not yet.
    private func played(_ frames: Range<Int>) -> [Float] {
        guard let file = ears[.call]!.file, (try? file.seek(toOffset: UInt64(frames.lowerBound * 2))) != nil,
              let pcm = try? file.read(upToCount: frames.count * 2) else { return Self.whole([]) }
        return Self.whole(Self.floats(pcm.prefix(pcm.count / 2 * 2)))
    }

    private static func floats(_ pcm: Data) -> [Float] {
        Data(pcm).withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32_768 } }
    }

    /// What the user said in a line, without what the microphone heard of the call, and whether most of the
    /// line had that in it; nil when none had, and its audio is as good as it is. Worked out from the tracks anew for each request,
    /// so that a line found at a launch is cleaned like any other and no more audio is kept.
    private func cleaned(_ frames: Range<Int>) -> (pcm: Data, isEchoed: Bool)? {
        guard let microphone = ears[.microphone]!.file else { return nil }
        let window = EchoFilter.window
        guard stride(from: frames.lowerBound, to: frames.upperBound, by: window).contains(where: { EchoFilter.isPlaying(played($0..<$0 + window)) }) else { return nil }
        let from = max(0, frames.lowerBound - CallTimeline.frames(STTTuning.callEchoLessonSeconds))
        var filter = EchoFilter(), sound: [Float] = [], windows = 0, echoes = 0
        for at in stride(from: from, to: frames.upperBound + EchoFilter.delay, by: window) {
            let pcm: Data
            do {
                try microphone.seek(toOffset: UInt64(at * 2))
                // Nothing past the end, which the last window may begin at.
                pcm = try microphone.read(upToCount: window * 2) ?? Data()
            } catch { return nil }
            let heard = filter.take(Self.whole(Self.floats(pcm.prefix(pcm.count / 2 * 2))), call: played(at..<at + window), sounding: true)
            if frames.overlaps(at..<at + window) {
                windows += 1
                if heard.hasEcho { echoes += 1 }
            }
            sound += heard.sound
        }
        guard echoes > 0 else { return nil }
        let pcm = sound.dropFirst(EchoFilter.delay + frames.lowerBound - from).prefix(frames.count)
            .map { Int16(max(-1, min(1, $0)) * 32_767) }.withUnsafeBytes { Data($0) }
        // The end of what the others said is in the beginning of any quick answer.
        return (pcm, Double(echoes) >= STTTuning.callEchoFound.most * Double(windows))
    }

    // MARK: From utterances to lines

    private nonisolated let queued = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    /// Lines that failed and are to be sent again now that one has succeeded.
    private var again: [UUID] = []
    private var triedAgain: Set<UUID> = []

    /// One at a time, so that a dictation that comes meanwhile waits for one utterance at most
    /// (decision 29; that it goes before the next is `LocalModelTurns`').
    private func transcribe() async {
        for await _ in queued.stream {
            while !isGivenUp, let line = nextLine() { await transcribe(line) }
            if isHeard || isGivenUp { break }
        }
        let left = transcript.lines.filter { $0.missing == .failed }
        if !left.isEmpty, !isGivenUp {
            // Of time awake, so that a call the sleeping Mac ended tries with its network back.
            try? await Task.sleep(for: .seconds(waits.last), clock: .suspending)
            for line in left where !isGivenUp { await transcribe(line) }
        }
        await write()
        let failed = transcript.lines.count { $0.missing == .failed }
        dlog("Notetaker", "transcript: \(transcript.lines.count) line(s), \(failed) could not be transcribed, \(unwritten.count) not in the journal")
        isDone = true
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume() }
    }

    /// The oldest that waits, so that a line is never later for one that failed; then those that
    /// failed, each once when another has succeeded. The try they have left is `transcribe`'s.
    private func nextLine() -> CallLine? {
        if let line = transcript.lines.first(where: { $0.missing == .waiting }) { return line }
        while !again.isEmpty {
            if let line = transcript[again.removeFirst()], line.missing == .failed { return line }
        }
        return nil
    }

    private func transcribe(_ line: CallLine) async {
        let frames = CallTimeline.frames(line.start)..<CallTimeline.frames(line.end)
        var refusals = 0
        // A person may write the line while its request rests.
        while transcript[line.id]?.missing != nil {
            guard await isWanted() else {
                isGivenUp = true
                return
            }
            do {
                guard var pcm = samples(frames, of: line.track) else { throw CocoaError(.fileReadCorruptFile) }
                if line.track == .microphone, let own = cleaned(frames) {
                    if own.isEchoed { echoed.insert(line.id) }
                    pcm = own.pcm
                }
                // Nothing but echo, now that it is looked at by itself.
                guard AudioBufferWriter.peak(ofPCM16: pcm) > 0 else {
                    await change(transcript.answer(line.id, text: "", language: nil))
                    return
                }
                let answer = try await ask(AudioBufferWriter.writeAudioFile(pcm16: pcm), seconds: line.end - line.start)
                await found(network: true)
                // The order of a dictation's guards; the voice check was the cut's
                // (`UtteranceCutter`). The call's languages will be the filter's, for its rule on
                // scripts, and the line's after it.
                let said = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let rejection = HallucinationFilter.rejection(said, segmentSeconds: line.end - line.start, languages: [])
                if let rejection { dlog("Notetaker", "a line's whole text is \(rejection), dropped") }
                await change(transcript.answer(line.id, text: rejection == nil ? hearing.corrected(said) : "", language: answer.language))
                // The others' line may come before the echo's or after it.
                for record in transcript.dropEcho(among: echoed) { await change(record) }
                let failed = transcript.lines.filter { $0.missing == .failed && !triedAgain.contains($0.id) }.map(\.id)
                again += failed
                triedAgain.formUnion(failed)
                return
            } catch TranscriptionError.httpError(_, 429, _) where refusals < waits.refused.count {
                await found(network: true)
                try? await Task.sleep(for: .seconds(waits.refused[refusals]))
                refusals += 1
            } catch where Self.isUnsent(error) {
                // That was no try, the last one neither: the line waits, with its audio, for as long
                // as there is no network, and the queue with it.
                await found(network: false)
                await waits.network()
            } catch {
                await found(network: true)
                dlog("Notetaker", "an utterance of \(Int(line.end - line.start)) s could not be transcribed: \(logged(error))", level: .error)
                await change(transcript.fail(line.id))
                return
            }
        }
    }

    private var isOffline = false

    private func found(network isThere: Bool) async {
        guard isOffline == isThere else { return }
        isOffline = !isThere
        dlog("Notetaker", isThere ? "there is a network again, the lines go on" : "there is no network, the lines wait for it", level: .notice)
        await offline(isOffline)
    }

    /// Whether a request failed for want of a network. A connection that was lost while there is one
    /// is the vendor's doing, or this one clip's, and a failure with its tries: waited out, it could
    /// hold up every line behind it for ever.
    private static func isUnsent(_ error: Error) -> Bool {
        NetworkFailure.isOffline(error) && !((error as? URLError)?.code == .networkConnectionLost && NetworkPath.isSatisfied)
    }

    /// One request, or no answer once it has taken too long: then it is let go, whether it can be
    /// cancelled or not, and an answer that comes after all is not taken. The file goes either way.
    private func ask(_ file: URL, seconds: TimeInterval) async throws -> Transcription {
        defer { try? FileManager.default.removeItem(at: file) }
        let first = First()
        // Above the rest of the queue's work, since a dictation may come to wait for the model it
        // takes, and has no way to raise it then.
        let request = Task(priority: .userInitiated) { [hearing, used] in
            let began = Date()
            func count(_ billing: SpeechBilling?, succeeded: Bool) async {
                guard let event = hearing.meter?.event(.upload, audioSeconds: seconds, billing: billing, succeeded: succeeded,
                                                       latency: Date().timeIntervalSince(began), date: began) else { return }
                await used(event)
            }
            do {
                let answer = try await hearing.transcriber.transcribeMetered(audioFileURL: file, language: hearing.language)
                // One that comes after all is billed all the same.
                await count(answer.billing, succeeded: true)
                return answer
            } catch {
                // Nothing was sent without a network or a key, or for a line given up before its
                // turn. One given up on its way may be billed, whatever became of it, and counts so.
                if !NetworkFailure.isOffline(error), !(error is CancellationError), !(error is CallEngine.Lack) {
                    await count(nil, succeeded: Task.isCancelled || (error as? URLError)?.code == .timedOut)
                }
                throw error
            }
        }
        let limit = Task { [waits] in try await Task.sleep(for: .seconds(waits.answer)) }
        return try await withCheckedThrowingContinuation { waiter in
            Task {
                let answer = await request.result
                guard first.isFirst() else { return }
                limit.cancel()
                waiter.resume(with: answer)
            }
            Task {
                guard (try? await limit.value) != nil, first.isFirst() else { return }
                request.cancel()
                waiter.resume(throwing: URLError(.timedOut))
            }
        }
    }

    // MARK: Changes

    /// A person's own words for a line, which no answer takes back.
    func edit(_ id: UUID, text: String) async { await change(transcript.edit(id, text: text)) }

    private func change(_ record: CallJournalRecord?, settles: Bool = true) async {
        guard let record else { return }
        changed(transcript, settles)
        unwritten.append(record)
        await write()
    }

    /// The records the journal has not taken yet, in the order they were made. One that a full disk
    /// kept out is tried again with the next.
    private var unwritten: [CallJournalRecord] = []
    private var writing: Task<Void, Never>?

    /// One after the other, so that no record passes an earlier one on its way.
    private func write() async {
        let before = writing
        let turn = Task {
            await before?.value
            while let record = unwritten.first, await journal(record) { unwritten.removeFirst() }
        }
        writing = turn
        await turn.value
    }

    // MARK: The end

    private var isDone = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Whether every track was heard to its end, and every line has its text, or had its last try,
    /// and is in the journal.
    var isFinished: Bool { isDone && unwritten.isEmpty && !isUnread }

    /// `isFinished`, once nothing more is to come.
    func finished() async -> Bool {
        if !isDone { await withCheckedContinuation { waiters.append($0) } }
        return isFinished
    }
}
