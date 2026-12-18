// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import SpeechTextCore

// MARK: - Where a track is cut (UtteranceCutter.swift)

final class UtteranceCutterTests: XCTestCase {

    private let window = UtteranceCutter.window

    /// Hands a track over window by window, its sound one of `sounds` in each.
    private func cut(_ probabilities: [Float], last: Int? = nil, from start: Int = 0,
                     sounds: [[Float]]? = nil) -> [Range<Int>] {
        var cutter = UtteranceCutter(from: start), cuts: [Range<Int>] = []
        let sounds = sounds ?? [Array(repeating: 0.5, count: window)]
        for (index, probability) in probabilities.enumerated() {
            let samples = Array(sounds[index % sounds.count].prefix(index == probabilities.count - 1 ? last ?? window : window))
            if let cut = cutter.take(samples, probability: probability) { cuts.append(cut) }
        }
        return cuts + [cutter.end()].compactMap { $0 }
    }

    private func windows(_ ranges: [Range<Int>]) -> [ClosedRange<Int>] { ranges.map { $0.lowerBound / window...$0.upperBound / window } }

    func testOneWindowIsKeptOnEitherSide() {
        XCTAssertEqual(windows(cut([0, 0, 0, 1, 1, 0.1, 0.1, 0.1, 0.1])), [2...6])
        XCTAssertEqual(windows(cut([1, 0, 0, 0])), [0...2], "nothing before the track's first sample")
        XCTAssertEqual(windows(cut([0, 1])), [0...2], "nothing after its last")
        XCTAssertEqual(cut([1, 1, 0.1], last: 10), [0..<2 * window + 10])
        XCTAssertEqual(windows(cut([0, 1, 0, 0, 0], from: 5 * window)), [5...8], "begun where another left off")
        XCTAssertEqual(windows(cut([1, 0, 0, 0], from: 5 * window)), [5...7], "and never before it")
    }

    func testAPauseEndsAnUtteranceAndAShorterOneDoesNot() {
        XCTAssertEqual(windows(cut([0, 1, 0, 0, 1, 0, 0, 0])), [0...6])
        XCTAssertEqual(windows(cut([0, 1, 0, 0, 0, 1, 0, 0, 0])), [0...3, 4...7])
    }

    /// What is neither a voice nor quiet goes on with speech and begins none.
    func testAHalfHeardWindow() {
        XCTAssertEqual(cut([0, 0.8, 0.8, 0.8, 0]), [])
        XCTAssertEqual(windows(cut([0, 1, 0.8, 0.8, 0, 0, 0])), [0...5])
        XCTAssertEqual(cut([0, STTTuning.voiceProbabilityThreshold, 0]), [], "the threshold itself is no voice, as for a dictation")
    }

    /// Speech with no pause is cut where it is quietest, and goes on from that sample.
    func testALongSpeechIsCutAtItsQuietest() {
        let breaths = [160_000..<161_600, 340_000..<341_600, 520_000..<521_600]
        let sounds = (0..<160).map { index in (index * window..<(index + 1) * window).map { sample in breaths.contains { $0.contains(sample) } ? Float(0.01) : 0.5 } }
        let pieces = cut(Array(repeating: 1, count: 160), sounds: sounds)
        XCTAssertEqual(pieces.first?.lowerBound, 0)
        XCTAssertEqual(pieces.last?.upperBound, 160 * window)
        for (piece, next) in zip(pieces, pieces.dropFirst()) { XCTAssertEqual(piece.upperBound, next.lowerBound) }
        XCTAssertEqual(pieces.count, 4)
        for (breath, piece) in zip(breaths, pieces) {
            XCTAssertTrue(breath.contains(piece.upperBound), "cut at \(piece.upperBound), the breath is at \(breath)")
        }
        XCTAssertTrue(pieces.allSatisfy { $0.count <= UtteranceCutter.longest })
    }

    /// An utterance passes a dictation's own check, no more and no less: one window with a voice in
    /// it is a word as long as it is short, and noise past 2.5 s.
    func testAnUtteranceIsHeldToADictationsCheck() {
        XCTAssertEqual(windows(cut([0, 0, 1, 0, 0, 0])), [1...4], "a word of one window is sent")
        // The voice and what goes on after it, with a window on either side: 2.5 s is under ten.
        for goesOn in 0...12 {
            let pieces = cut([0, 1] + Array(repeating: 0.8, count: goesOn) + [0, 0, 0])
            let seconds = Double((goesOn + 3) * window) / 16_000
            XCTAssertEqual(pieces.count, seconds <= STTTuning.voiceShortSegmentSeconds ? 1 : 0, "\(seconds) s")
            XCTAssertEqual(cut([0, 1] + Array(repeating: 0.8, count: goesOn) + [1, 0, 0, 0]).count, 1, "a second one makes it speech")
        }
    }

    /// Over tracks made at random, every sample of a window with a voice in it is in exactly one
    /// utterance, none is longer than it may be, and none has a pause in it or fails a dictation's
    /// check. Where much is neither a voice nor quiet, what is left out is what that check refuses.
    func testEveryVoicedSampleIsInExactlyOneUtterance() {
        var random = SeededNumbers(seed: 20_261_217), longest = 0, forced = 0
        // Of other lengths than the tracks' own, so that no two are alike.
        let sounds = (0..<37).map { _ in (0..<window / 64).flatMap { _ in Array(repeating: Float.random(in: 0...1, using: &random), count: 64) } }
        for round in 0..<200 {
            let isClear = round % 2 == 0
            var probabilities: [Float] = []
            while probabilities.count < 250 {
                let length = Int.random(in: 1...(Int.random(in: 0..<6, using: &random) == 0 ? 130 : 7), using: &random)
                let kind = Int.random(in: 0..<5, using: &random)
                probabilities += (0..<length).map { _ in
                    switch kind {
                    case 0, 1: Float.random(in: 0.851...1, using: &random)
                    case 2 where !isClear: Float.random(in: 0.7...0.85, using: &random)
                    case 4 where !isClear: Float.random(in: 0...1, using: &random)
                    default: Float.random(in: 0..<0.7, using: &random)
                    }
                }
            }
            let last = Int.random(in: 1...window, using: &random), start = Int.random(in: 0...3, using: &random) * 1_000
            let pieces = cut(probabilities, last: last, from: start, sounds: sounds)
            let end = start + (probabilities.count - 1) * window + last

            for (piece, next) in zip(pieces, pieces.dropFirst()) {
                XCTAssertLessThanOrEqual(piece.upperBound, next.lowerBound, "round \(round)")
                if piece.upperBound == next.lowerBound { forced += 1 }
            }
            XCTAssertTrue(pieces.allSatisfy { !$0.isEmpty && $0.count <= UtteranceCutter.longest && $0.lowerBound >= start && $0.upperBound <= end }, "round \(round)")
            longest = max(longest, pieces.map(\.count).max() ?? 0)
            let frames = probabilities.indices.map { (start + $0 * window)..<min(start + ($0 + 1) * window, end) }
            let isVoice = probabilities.map { $0 > STTTuning.voiceProbabilityThreshold }, isQuiet = probabilities.map { $0 < STTTuning.callQuietProbability }
            // The pieces are in order and apart, so as many samples inside them as a window has is once each.
            let isInside = frames.map { window in pieces.reduce(0) { $0 + $1.clamped(to: window).count } == window.count }
            var alone = 0, quietRun = 0
            for index in frames.indices {
                quietRun = isQuiet[index] ? quietRun + 1 : 0
                if isInside[index] || quietRun == STTTuning.callPauseWindows { alone = 0 }
                guard isVoice[index], !isInside[index] else { continue }
                alone += 1
                XCTAssertFalse(isClear, "round \(round), window \(index)")
                XCTAssertEqual(alone, 1, "round \(round): two windows with a voice are left out at \(index)")
            }
            for piece in pieces {
                let inside = frames.indices.filter { piece.overlaps(frames[$0]) }
                let short = Double(piece.count) / 16_000 <= STTTuning.voiceShortSegmentSeconds
                XCTAssertGreaterThanOrEqual(inside.count { isVoice[$0] }, short ? 1 : 2, "round \(round): no voice in \(piece)")
                var quiet = 0
                for index in inside where piece.lowerBound <= frames[index].lowerBound && frames[index].upperBound <= piece.upperBound {
                    quiet = probabilities[index] < STTTuning.callQuietProbability ? quiet + 1 : 0
                    XCTAssertLessThan(quiet, STTTuning.callPauseWindows, "round \(round): a pause in \(piece)")
                }
            }
        }
        XCTAssertGreaterThan(longest, UtteranceCutter.longest - window)
        XCTAssertGreaterThan(forced, 200)
    }
}

/// The same numbers every run.
private struct SeededNumbers: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: - The lines of both tracks (CallTranscript.swift)

final class CallTranscriptTests: XCTestCase {

    private func line(_ track: CallTrack, _ start: TimeInterval, _ missing: CallLine.Missing? = .waiting) -> CallLine {
        CallLine(track: track, speaker: track == .microphone ? 0 : 1, start: start, end: start + 1, text: missing == nil ? "said" : "", missing: missing)
    }

    /// In the order they were said, whichever came first and whichever was answered first.
    func testLinesAreInOneOrder() {
        let lines = [line(.call, 9), line(.microphone, 4), line(.call, 4), line(.microphone, 20), line(.call, 1)]
        var transcript = CallTranscript()
        for line in lines { transcript.add(line) }
        let order = [lines[4], lines[1], lines[2], lines[0], lines[3]].map(\.id)
        XCTAssertEqual(transcript.lines.map(\.id), order)
        XCTAssertEqual(CallTranscript(lines.reversed()).lines.map(\.id), order)
        for line in lines { _ = transcript.answer(line.id, text: "\(Int(line.start))", language: nil) }
        XCTAssertEqual(transcript.lines.map(\.text), ["1", "4", "4", "9", "20"])
    }

    func testALineAndItsAnswer() {
        let one = line(.microphone, 0), two = line(.microphone, 5), three = line(.microphone, 9)
        var transcript = CallTranscript([one, two, three])
        guard case .line(let said) = transcript.answer(one.id, text: "Привіт", language: "uk") else { return XCTFail("no record") }
        XCTAssertEqual([said.text, said.language], ["Привіт", "uk"])
        XCTAssertNil(said.missing)
        XCTAssertEqual(transcript[one.id], said)
        XCTAssertNil(transcript.answer(one.id, text: "twice", language: nil), "a line with its text is left alone")
        XCTAssertNil(transcript.fail(one.id))

        guard case .line(let failed) = transcript.fail(two.id) else { return XCTFail("no record") }
        XCTAssertEqual(failed.missing, .failed)
        XCTAssertNil(transcript.fail(two.id), "it has failed already")
        XCTAssertNotNil(transcript.answer(two.id, text: "after all", language: nil))

        XCTAssertEqual(transcript.answer(three.id, text: "", language: nil), .lineRemoved(three.id), "nothing said is no line")
        XCTAssertNil(transcript.answer(three.id, text: "late", language: nil))
        XCTAssertEqual(transcript.lines.map(\.text), ["Привіт", "after all"])
    }

    func testAnEditedLineIsLeftAlone() {
        for missing in [CallLine.Missing.waiting, .failed, nil] {
            let line = line(.call, 3, missing)
            var transcript = CallTranscript([line])
            guard case .line(let edited) = transcript.edit(line.id, text: "mine") else { return XCTFail("no record") }
            XCTAssertTrue(edited.isEdited && edited.missing == nil)
            XCTAssertNil(transcript.answer(line.id, text: "theirs", language: "en"))
            XCTAssertNil(transcript.fail(line.id))
            XCTAssertEqual(transcript.lines.map(\.text), ["mine"])
        }
    }

    /// A journal from before a line could lack its text has none of it, and reads.
    func testALineWithoutTheField() throws {
        let data = Data(#"{"id":"00000000-0000-0000-0000-000000000001","track":"call","speaker":1,"start":1,"end":2,"text":"Hi","isEdited":false}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(CallLine.self, from: data).missing)
        XCTAssertFalse(String(decoding: try CallJournal.encode(.line(line(.call, 1, nil))), as: UTF8.self).contains("missing"))
    }

    /// A record added after the writer has closed, over what a crash left of the last one.
    @MainActor func testARecordAddedLater() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let start = CallJournalStart(id: UUID(), started: ScriptedClock.began, app: "Zoom", audio: .besideNote)
        try CallJournalWriter(directory: root, start: start).close()
        let first = line(.call, 1), second = line(.microphone, 2)
        try CallJournal.append(.line(first), to: root)
        let torn = try FileHandle(forWritingTo: CallJournal.recordsURL(in: root))
        try torn.seekToEnd()
        try torn.write(contentsOf: Data("{\"kind\":\"li".utf8))
        try torn.close()
        try CallJournal.append(.line(second), to: root)
        try CallJournal.append(.lineRemoved(second.id), to: root)
        let replay = try CallJournal.replay(directory: root)
        XCTAssertEqual(replay.start, start)
        XCTAssertEqual(replay.lines, [first])
        XCTAssertEqual(replay.unread, 0)
        XCTAssertEqual(replay.cut, [.call: 2, .microphone: 3], "a line taken out was cut all the same")
    }
}

// MARK: - When the note is written for them (CallSession.swift)

final class NoteWritesTests: XCTestCase {

    /// Lines that settle close together share a write, the last of them has one, and no write for
    /// lines comes sooner than it may after any other.
    func testNoWriteForLinesComesTooSoon() {
        let start = DispatchTime.now()
        var writes = NoteWrites(seconds: 15, now: start)
        let first = writes.settled()
        XCTAssertEqual(first, start + 15)
        XCTAssertNil(writes.settled(), "the write on its way will have it")
        // A pause has the note written at 10 s, and a line settles at 11.
        XCTAssertTrue(writes.begins(now: start + 10))
        let second = writes.settled()
        XCTAssertEqual(second, start + 25)
        XCTAssertFalse(writes.begins(first, now: start + 15), "five seconds after the pause's")
        XCTAssertTrue(writes.begins(second, now: start + 25))
        XCTAssertFalse(writes.begins(second, now: start + 25), "once")
        // Long after, a line is written for at once: its time is past.
        XCTAssertEqual(writes.settled(), start + 40)
        // And a write that another made needless is not made at all.
        XCTAssertTrue(writes.begins(now: start + 41))
        XCTAssertFalse(writes.begins(start + 40, now: start + 42))
    }
}

// MARK: - A call and its lines (CallTranscriptionQueue.swift)

/// Hears a voice wherever there is any sound.
private final class FakeDetector: VoiceActivityDetector, @unchecked Sendable {
    /// Set before the call begins, as is who may pass at all.
    var fails = false
    var hangs = false
    let door = Door(open: true)
    private let lock = NSLock()
    private var count = 0
    /// How many windows were judged.
    var heard: Int { lock.withLock { count } }
    func speechProbabilities(_ samples: [Float]) async throws -> [Float] { [] }
    func stream() -> any VoiceActivityStream { Stream(detector: self) }

    private struct Stream: VoiceActivityStream {
        let detector: FakeDetector
        func speechProbability(_ window: [Float]) async throws -> Float {
            if detector.hangs { await Door().pass() }
            await detector.door.pass()
            detector.lock.withLock { detector.count += 1 }
            if detector.fails { throw URLError(.cannotDecodeContentData) }
            return window.contains { $0 != 0 } ? 1 : 0
        }
    }
}

/// Keeps whoever comes until it is opened.
private final class Door: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen: Bool
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(open: Bool = false) { isOpen = open }

    func pass() async {
        await withCheckedContinuation { waiter in
            let passes = lock.withLock {
                if !isOpen { waiting.append(waiter) }
                return isOpen
            }
            if passes { waiter.resume() }
        }
    }

    func open() {
        let waiting = lock.withLock {
            defer { self.waiting = [] }
            isOpen = true
            return self.waiting
        }
        for waiter in waiting { waiter.resume() }
    }

    func shut() { lock.withLock { isOpen = false } }
}

/// Answers with the seconds it hears, `m` for the microphone's and `c` for the call's: in a
/// scripted call each sample says which second it is of, so a line's text is the audio it had.
private final class FakeTranscriber: BatchTranscriber, @unchecked Sendable {
    struct Request: Sendable {
        var number: Int
        var said: String
        var samples: [Int16]
        var url: URL
        var made = ContinuousClock.now
    }

    private let lock = NSLock()
    private var made: [Request] = []
    private var answer: @Sendable (Request) async throws -> String? = { _ in nil }
    /// What to answer instead; nil is what was said. Set before the call it is for, when a request
    /// of the call before may still be on its way.
    var behave: @Sendable (Request) async throws -> String? {
        get { lock.withLock { answer } }
        set { lock.withLock { answer = newValue } }
    }

    var requests: [Request] { lock.withLock { made } }
    var said: [String] { requests.map(\.said) }

    func transcribe(audioFileURL: URL, language: String?) async throws -> String {
        let reader = try CallAudioReader(audioFileURL)
        var samples: [Int16] = []
        while let heard = try reader.next(1 << 16) { samples += heard[0] }
        var seconds: [Int16] = []
        for sample in samples where sample != 0 && seconds.last != sample { seconds.append(sample) }
        let said = seconds.map { $0 > 0 ? "m\($0)" : "c\(-$0)" }.joined(separator: " ")
        let request = lock.withLock {
            made.append(Request(number: made.count + 1, said: said, samples: samples, url: audioFileURL))
            return made.last!
        }
        return try await behave(request) ?? said
    }
}

@MainActor
final class CallTranscriptionTests: XCTestCase {

    private var root: URL!
    private let detector = FakeDetector()
    private let transcriber = FakeTranscriber()
    private let failed = NoteWords(language: NoteWords.appLanguage).notTranscribed

    override func setUp() async throws { root = temporaryRoot() }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func hears(_ transcriber: FakeTranscriber? = nil, corrected: @escaping @Sendable (String) -> String = { $0 }) -> @MainActor () -> CallHearing? {
        { [detector, transcriber = transcriber ?? self.transcriber] in CallHearing(detector: detector, transcriber: transcriber, corrected: corrected) }
    }

    /// No test but the one it is for waits for a request's limit, which a Mac asleep runs out too.
    private static func waits(answer: TimeInterval = 86_400, refused: [TimeInterval] = STTTuning.callRefusedSeconds,
                              last: TimeInterval = 0, note: TimeInterval = 0) -> CallTranscriptionQueue.Waits {
        CallTranscriptionQueue.Waits(answer: answer, refused: refused, last: last, note: note)
    }

    private func mac(_ name: String = "mac", audio: NoteAudio = .attachmentsFolder, waits: CallTranscriptionQueue.Waits = waits()) throws -> Mac {
        let mac = try Mac(root.appendingPathComponent(name), audio: audio, hears: hears())
        mac.notetaker.lineWaits = waits
        return mac
    }

    /// The user for two seconds, the others for three, the user for two, a second between, two of nothing.
    private static let said = ["m1 m2", "c4 c5 c6", "m8 m9"]
    private func talk(_ mac: Mac) {
        mac.play(1, [.microphone], quiet: true)
        // A buffer with nothing in it is no pause.
        mac.microphone.play(CallAudioBuffer(hostTime: 5_000 + mac.clock.elapsed, samples: []))
        mac.play(1, [.microphone], quiet: true)
        mac.play(1, [], quiet: true)
        mac.play(3, [.call], quiet: true)
        mac.play(1, [], quiet: true)
        mac.play(2, [.microphone], quiet: true)
        mac.play(2, [], quiet: true)
    }

    /// A minute is for a Mac with other builds under way, and of its time awake: the lid may close.
    private func until(_ what: String, line: UInt = #line, _ isSo: () throws -> Bool) async rethrows {
        let end = SuspendingClock.now + .seconds(60)
        while SuspendingClock.now < end {
            if try isSo() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("never came: \(what)", line: line)
    }

    private func texts(_ mac: Mac) -> [String] { mac.session.transcript.lines.map { $0.missing?.rawValue ?? $0.text } }
    private func journal(_ mac: Mac) throws -> CallJournalReplay { try CallJournal.replay(directory: mac.journal) }

    /// The call's last state, once every line is in.
    private func ended(_ mac: Mac, _ outcome: CallOutcome) async -> CallOutcome { await mac.notetaker.arriving[outcome.id]?.value ?? outcome }

    /// A whole call: its lines come while it is recorded, in the order they were said, each from
    /// exactly its own audio and one request at a time, and its final note has them.
    func testACallGetsItsLines() async throws {
        let mac = try mac()
        try await mac.start(folder: mac.folder)
        talk(mac)
        await until("the lines") { texts(mac) == Self.said }
        try await until("the journal has what is shown") { try journal(mac).lines == mac.session.transcript.lines }
        XCTAssertTrue(transcriber.requests.allSatisfy { !FileManager.default.fileExists(atPath: $0.url.path) }, "no utterance's file is left")
        XCTAssertEqual(transcriber.said, Self.said)
        for (request, line) in zip(transcriber.requests, mac.session.transcript.lines) {
            let file = CallJournal.url(of: line.track, in: mac.journal)
            let frames = Int(line.start * 16_000) * 2..<Int(line.end * 16_000) * 2
            XCTAssertEqual(request.samples.withUnsafeBytes { Data($0) }, try Data(contentsOf: file)[frames])
        }
        let outcome = await ended(mac, await mac.stop())
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
        let note = try mac.note(outcome.note)
        XCTAssertEqual(note.status, .final)
        let words = NoteWords(language: NoteWords.appLanguage)
        XCTAssertEqual(note.lines, [NoteLine(time: 0, speaker: words.me, text: "m1 m2"), NoteLine(time: 2, speaker: words.speaker(1), text: "c4 c5 c6"),
                                    NoteLine(time: 6, speaker: words.me, text: "m8 m9")])
        XCTAssertEqual(note.note?.participants, [words.me, words.speaker(1)])
        XCTAssertTrue(try XCTUnwrap(note.sections[.transcript]).hasPrefix("![[2026-11-25 14.02 Zoom.m4a]]\n\n[00:00:00]"))
        XCTAssertEqual(try mac.files(".pcm") + mac.files(".jsonl"), [])
    }

    /// A call nobody speaks in sends nothing and is the note it always was.
    func testNothingIsSentForSilence() async throws {
        let mac = try mac()
        try await mac.start(folder: mac.folder)
        mac.play(30, [], quiet: true)
        let outcome = await ended(mac, await mac.stop())
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(transcriber.said, [])
        XCTAssertEqual(try mac.note(outcome.note).lines, [])
        XCTAssertNil(try mac.note(outcome.note).note?.participants)
    }

    /// Forty seconds without a breath come in pieces no longer than they may be, with every
    /// sample in one of them.
    func testALongSpeechLosesNothing() async throws {
        let mac = try mac()
        try await mac.start(folder: mac.folder)
        mac.play(40, [.call], quiet: true)
        _ = await ended(mac, await mac.stop())
        XCTAssertGreaterThan(transcriber.requests.count, 2)
        XCTAssertTrue(transcriber.requests.allSatisfy { $0.samples.count <= UtteranceCutter.longest })
        var heard: [Int16: Int] = [:]
        for sample in transcriber.requests.flatMap(\.samples) { heard[sample, default: 0] += 1 }
        for second in 1...40 { XCTAssertEqual(heard[Int16(-second)], 16_000, "second \(second)") }
    }

    /// Speech up to a pause and speech right after it are two lines, though the file has them end
    /// to end, and the first is there while the call is still paused.
    func testAPauseOfTheUsersIsAnEnd() async throws {
        let mac = try mac()
        try await mac.start(folder: mac.folder)
        mac.play(2, [.microphone], quiet: true)
        mac.session.pause()
        mac.play(30, [.microphone], recorded: false, quiet: true)
        await until("the line before the pause") { texts(mac) == ["m1 m2"] }
        try await until("the note has it") { try mac.note(mac.folder.appendingPathComponent("2026/11/2026-11-25 14.02 Zoom.md")).lines.map(\.text) == ["m1 m2"] }
        mac.session.resume()
        mac.play(2, [.microphone], quiet: true)
        let outcome = await ended(mac, await mac.stop())
        XCTAssertEqual(try mac.note(outcome.note).lines.map(\.text), ["m1 m2", "m33 m34"])
        XCTAssertEqual(try mac.note(outcome.note).lines.map(\.time), [0, 2])
    }

    /// A track of which nothing is recorded yet has nothing to be heard: one whose first buffer is
    /// empty, or comes after a pause and is from inside it, as a call's is that only just began to play.
    func testAFirstBufferThatIsLeftOut() async throws {
        let mac = try mac()
        try await mac.start(folder: mac.folder)
        for source in [mac.microphone, mac.call] { source.play(CallAudioBuffer(hostTime: 5_000, samples: [])) }
        mac.clock.advance(1)
        mac.session.pause()
        let inside = 5_000 + mac.clock.elapsed + 0.5
        mac.clock.advance(1)
        mac.session.resume()
        mac.call.play(CallAudioBuffer(hostTime: inside, samples: Array(repeating: 7, count: 1_600)))
        mac.play(2, [.microphone], quiet: true)
        let outcome = await ended(mac, await mac.stop())
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(try mac.note(outcome.note).lines.map(\.text), ["m3 m4"])
    }

    /// A pause where a window of the detector's ends, with everything before it heard already, is an
    /// end like any other: at every length of a buffer, after as much speech as puts it there.
    func testAPauseOnTheEdgeOfAWindow() async throws {
        let window = UtteranceCutter.window
        for length in [160, 256, 441, 480, 512, 800, 1_024, 1_600, 2_048, 4_096] {
            let detector = FakeDetector(), transcriber = FakeTranscriber(), name = "buffers of \(length)"
            let mac = try Mac(root.appendingPathComponent(name), hears: { CallHearing(detector: detector, transcriber: transcriber, corrected: { $0 }) })
            mac.notetaker.lineWaits = Self.waits()
            try await mac.start(folder: mac.folder)
            func speak(_ value: Int16, _ samples: Int) {
                for _ in 0..<samples / length {
                    mac.clock.advance(Double(length) / 16_000)
                    for source in [mac.microphone, mac.call] {
                        source.play(CallAudioBuffer(hostTime: .nan, samples: Array(repeating: source === mac.microphone ? value : 0, count: length)))
                    }
                }
            }
            // The shortest that is whole buffers and whole windows, or so many times that.
            var together = length
            while !together.isMultiple(of: window) { together += length }
            let samples = together * max(1, 4 * window / together), windows = samples / window
            speak(1, samples)
            await until("\(name): all of it is heard") { detector.heard == 2 * windows }
            mac.session.pause()
            speak(9, 3 * window)
            mac.session.resume()
            speak(2, samples)
            _ = await ended(mac, await mac.stop())
            XCTAssertEqual(transcriber.said.first, "m1", name)
            XCTAssertEqual(transcriber.said.last, "m2", name)
            XCTAssertFalse(transcriber.said.contains { $0.contains(" ") }, "\(name): \(transcriber.said)")
            XCTAssertEqual(transcriber.requests.filter { $0.said == "m1" }.reduce(0) { $0 + $1.samples.count }, samples, name)
        }
    }

    /// Lines go into the note no more often than they may, and at a pause whenever it comes.
    func testTheNoteIsNotWrittenForEveryLine() async throws {
        let mac = try mac(waits: Self.waits(note: 3_600))
        try await mac.start(folder: mac.folder)
        let url = mac.folder.appendingPathComponent("2026/11/2026-11-25 14.02 Zoom.md")
        talk(mac)
        await until("the lines") { texts(mac) == Self.said }
        try await mac.noteWritten(url)
        XCTAssertEqual(try mac.note(url).lines, [])
        mac.session.pause()
        try await mac.noteWritten(url)
        XCTAssertEqual(try mac.note(url).lines.map(\.text), Self.said)
        _ = await mac.stop()
    }

    /// A request that fails leaves a line that says so, sent again once the next has succeeded.
    func testALineThatFailsIsSentAgain() async throws {
        let mac = try mac(), gone = Door()
        transcriber.behave = { request in
            if request.number == 1 { throw URLError(.notConnectedToInternet) }
            if request.number == 2 { await gone.pass() }
            return nil
        }
        try await mac.start(folder: mac.folder)
        talk(mac)
        await until("the second request") { transcriber.requests.count == 2 && texts(mac) == ["failed", "waiting", "waiting"] }
        let url = mac.folder.appendingPathComponent("2026/11/2026-11-25 14.02 Zoom.md")
        try await until("the note says so") { try mac.note(url).lines.map(\.text) == [failed] }
        gone.open()
        await until("the lines") { texts(mac) == Self.said }
        XCTAssertEqual(transcriber.said, ["m1 m2", "c4 c5 c6", "m8 m9", "m1 m2"], "new lines go before one that failed")
        let outcome = await ended(mac, await mac.stop())
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(try mac.note(outcome.note).lines.map(\.text), Self.said)
    }

    /// One that fails every time is sent once, once more after another's success and once at the
    /// stop. Its call is kept whole, with a `live` note that says what is missing and a journal
    /// that says where, and the next launch changes none of it.
    func testALineThatNeverComes() async throws {
        for audio in [NoteAudio.attachmentsFolder, .doNotKeep] {
            let mac = try mac("\(audio)", audio: audio), transcriber = transcriber, before = transcriber.requests.count
            transcriber.behave = { if $0.said == "c4 c5 c6" { throw URLError(.badServerResponse) } else { nil } }
            try await mac.start(folder: mac.folder)
            talk(mac)
            await until("the second try") { transcriber.requests.count == before + 4 }
            let outcome = await ended(mac, await mac.stop())
            XCTAssertEqual(Array(transcriber.said.dropFirst(before)), ["m1 m2", "c4 c5 c6", "m8 m9", "c4 c5 c6", "c4 c5 c6"])
            XCTAssertEqual(outcome.state, audio == .doNotKeep ? .final : .live)
            let note = try mac.note(outcome.note)
            XCTAssertEqual(note.status, audio == .doNotKeep ? .final : .live)
            XCTAssertEqual(note.lines.map(\.text), ["m1 m2", failed, "m8 m9"])
            XCTAssertEqual(try mac.files(".pcm"), [])
            guard audio != .doNotKeep else {
                XCTAssertEqual(try mac.files(".jsonl"), [])
                continue
            }
            XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
            XCTAssertEqual(try journal(mac).lines.map(\.missing), [nil, .failed, nil])
            let after = try Mac.tree(mac.root)
            let again = try mac.relaunched(hears: hears())
            let found = await again.recover(choices: mac.choices)
            XCTAssertEqual(found.map(\.state), [.live])
            XCTAssertEqual(try Mac.tree(mac.root), after)
            XCTAssertEqual(transcriber.requests.count, before + 5)
        }
    }

    /// A vendor's "too many requests" is waited out, and is a failure only when it goes on.
    func testTooManyRequests() async throws {
        for refusals in [2, 4] {
            let mac = try mac("\(refusals)", waits: Self.waits(refused: [0.01, 0.01, 0.01])), transcriber = FakeTranscriber(), left = Countdown(refusals)
            transcriber.behave = { _ in
                if left.counts() { throw TranscriptionError.httpError(.groq, 429, "") }
                return nil
            }
            let notetaker = Notetaker(support: mac.support, encoder: mac.encoder, clock: mac.clock.clock, hears: hears(transcriber))
            notetaker.lineWaits = mac.notetaker.lineWaits
            let session = try await notetaker.start(app: "Zoom", folder: mac.folder, choices: mac.choices, microphone: mac.microphone, call: mac.call)
            talk(mac)
            await until("the lines") { session.transcript.lines.map(\.text) == Self.said }
            XCTAssertEqual(transcriber.said, refusals == 2 ? ["m1 m2", "m1 m2"] + Self.said
                : Array(repeating: "m1 m2", count: 4) + ["c4 c5 c6", "m8 m9", "m1 m2"])
            session.stop()
            _ = await notetaker.outcome(of: session)
        }
    }

    /// A request that never ends, and does not heed being cancelled, costs its line and no other;
    /// an answer that comes after all is not taken.
    func testARequestThatHangs() async throws {
        // Long enough for a busy Mac to answer the others in, and one of those let go all the same
        // is sent again as this one is.
        let mac = try mac(waits: Self.waits(answer: 3)), never = Door(), came = Countdown(0)
        transcriber.behave = { request in
            guard request.number == 1 else { return nil }
            await never.pass()
            came.isOn = true
            return "late"
        }
        try await mac.start(folder: mac.folder)
        talk(mac)
        await until("it is let go and sent again") { transcriber.said.count { $0 == "m1 m2" } > 1 }
        await until("the lines, its own at the second try") { texts(mac) == Self.said }
        never.open()
        await until("its answer") { came.isOn }
        let outcome = await ended(mac, await mac.stop())
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(texts(mac), Self.said)
        XCTAssertEqual(try mac.note(outcome.note).lines.map(\.text), Self.said)
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
    }

    /// A call that stops with its lines still to come is saved at once: its file is kept, its note
    /// is `live`, another call can begin, and what is not in yet goes on arriving, the note becoming
    /// `final` by itself and the journal going with the last line.
    func testAnswersAfterTheStop() async throws {
        for audio in [NoteAudio.attachmentsFolder, .besideNote, .doNotKeep] {
            let mac = try mac("\(audio)", audio: audio), door = Door()
            transcriber.behave = { _ in await door.pass(); return nil }
            try await mac.start(folder: mac.folder)
            talk(mac)
            let outcome = await mac.stop()
            XCTAssertEqual(outcome.state, .live)
            XCTAssertFalse(mac.notetaker.isRecording)
            XCTAssertNil(mac.notetaker.call)
            XCTAssertEqual(try mac.note(outcome.note).status, .live)
            XCTAssertEqual(try mac.note(outcome.note).lines, [])
            await until("the cuts") { texts(mac) == ["waiting", "waiting", "waiting"] }
            XCTAssertEqual(try journal(mac).stop, .none, "the stop is the journal's last record")
            XCTAssertEqual(try mac.files(".pcm").count, 2, "what the lines are made of stays until they are")
            if audio != .doNotKeep { XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded) }
            let meanwhile = await mac.notetaker.recover(choices: mac.choices)
            XCTAssertEqual(meanwhile, [], "a call whose lines are coming is left to them")
            do {
                try await mac.notetaker.finish(outcome.id, choices: mac.choices)
                XCTFail("finished with its lines still to come")
            } catch { XCTAssertEqual(error as? CallError, .notStopped) }

            let arriving = try XCTUnwrap(mac.notetaker.arriving[outcome.id])
            door.open()
            let last = await arriving.value
            XCTAssertEqual(last.state, .final)
            XCTAssertEqual(last.note, outcome.note)
            XCTAssertEqual(try mac.note(last.note).status, .final)
            XCTAssertEqual(try mac.note(last.note).lines.map(\.text), Self.said)
            XCTAssertEqual(try mac.note(last.note).frontMatter.text("ended"), "2026-11-25T14:02:28+02:00")
            XCTAssertEqual(try mac.files(".pcm") + mac.files(".jsonl") + mac.files("encoded.m4a"), [])
            XCTAssertEqual(try mac.files(".m4a").count, audio == .doNotKeep ? 0 : 1)
            XCTAssertTrue(mac.notetaker.arriving.isEmpty)
        }
    }

    /// After the stop the last of the lines that came gets into the note too, though the next hangs.
    func testTheNoteAfterTheStopHasTheLastLineThatCame() async throws {
        let mac = try mac(waits: Self.waits(note: 0.5)), first = Door(), never = Door()
        transcriber.behave = { await ($0.number <= 2 ? first : never).pass(); return nil }
        try await mac.start(folder: mac.folder)
        talk(mac)
        let outcome = await mac.stop()
        first.open()
        try await until("both lines are in the note") { try mac.note(outcome.note).lines.map(\.text) == ["m1 m2", "c4 c5 c6"] }
        XCTAssertNotNil(mac.notetaker.arriving[outcome.id])
        never.open()
        _ = await ended(mac, outcome)
    }

    /// The last try of a line that failed is not made on the heels of the others.
    func testTheLastTryRestsFirst() async throws {
        let mac = try mac(waits: Self.waits(last: 0.5)), transcriber = transcriber
        transcriber.behave = { _ in throw URLError(.notConnectedToInternet) }
        try await mac.start(folder: mac.folder)
        talk(mac)
        let outcome = await ended(mac, await mac.stop())
        XCTAssertEqual(transcriber.said, Self.said + Self.said)
        XCTAssertGreaterThanOrEqual(transcriber.requests[3].made - transcriber.requests[2].made, .seconds(0.5))
        XCTAssertEqual(outcome.state, .live)
    }

    // MARK: Between the two saves

    /// What a person does to the note while its lines are coming.
    private func saved(_ name: String, audio: NoteAudio = .attachmentsFolder, reached: @escaping @Sendable (CallKeeping.Step) -> Void = { _ in },
                       _ edit: (Mac, URL) throws -> Void) async throws -> (mac: Mac, note: URL, last: CallOutcome) {
        let mac = try mac(name, audio: audio), door = Door()
        mac.notetaker.reached = reached
        transcriber.behave = { _ in await door.pass(); return nil }
        try await mac.start(folder: mac.folder)
        talk(mac)
        try await until("the cuts") { try journal(mac).lines.count == 3 }
        let outcome = await mac.stop()
        XCTAssertEqual(outcome.state, .live, name)
        let note = try XCTUnwrap(outcome.note)
        try edit(mac, note)
        let arriving = try XCTUnwrap(mac.notetaker.arriving[outcome.id])
        door.open()
        return (mac, note, await arriving.value)
    }

    private func write(_ url: URL, _ change: (String) -> String) throws {
        try Data(change(String(contentsOf: url, encoding: .utf8)).utf8).write(to: url)
    }

    /// A note renamed in its folder, with the user's words in it, is the note the lines go into,
    /// whatever has its old name by then; the audio stays where the note says it is, and is put
    /// back under its own name where it is gone.
    func testANoteRenamedWhileLinesCome() async throws {
        for (audio, taken) in [(NoteAudio.attachmentsFolder, false), (.besideNote, true), (.doNotKeep, false), (.deleteWhenFinal, true)] {
            let name = "\(audio) \(taken)"
            var renamed: URL!
            let other = "---\nschema: 1\nid: \(UUID().uuidString.lowercased())\ntype: call\nstatus: live\n---\n\nAnother call.\n"
            let (mac, note, last) = try await saved(name, audio: audio) { _, note in
                renamed = note.deletingLastPathComponent().appendingPathComponent("Про проєкт.md")
                try write(note) { $0.replacingOccurrences(of: "tags: [call]", with: "tags: [call, проєкт]") + "\nMine.\n" }
                try FileManager.default.moveItem(at: note, to: renamed)
                if taken { try Data(other.utf8).write(to: note) }
                if audio == .besideNote { try FileManager.default.removeItem(at: note.deletingPathExtension().appendingPathExtension("m4a")) }
            }
            XCTAssertEqual(last.note, renamed, name)
            XCTAssertEqual(last.state, audio == .deleteWhenFinal ? .live : .final, name)
            XCTAssertFalse(last.waits, name)
            let text = try String(contentsOf: renamed, encoding: .utf8)
            XCTAssertTrue(text.contains("tags: [call, проєкт]") && text.hasSuffix("\nMine.\n"), name)
            XCTAssertEqual(NoteReading(text).lines.map(\.text), Self.said, name)
            XCTAssertEqual(try mac.files(".md").count, taken ? 2 : 1, name)
            if taken { XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), other, name) }
            XCTAssertEqual(try mac.files(".m4a").count, audio == .doNotKeep ? 0 : 1, name)
            if [.attachmentsFolder, .besideNote].contains(audio) {
                XCTAssertEqual(last.audio?.lastPathComponent, "2026-11-25 14.02 Zoom.m4a", name)
                XCTAssertTrue(text.contains("![[2026-11-25 14.02 Zoom.m4a]]"), name)
            }
        }
    }

    /// The same where nothing makes lines: a note renamed while the call runs is the one a pause
    /// writes, and the one its stop makes final. What no file of words is, is not opened.
    func testANoteRenamedWhileTheCallRuns() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: mac.folder)
        let note = mac.folder.appendingPathComponent("2026/11/2026-11-25 14.02 Zoom.md"), renamed = note.deletingLastPathComponent().appendingPathComponent("Mine.md")
        try await mac.noteWritten(note)
        try FileManager.default.moveItem(at: note, to: renamed)
        let pipe = note.deletingLastPathComponent().appendingPathComponent("A pipe.md")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        mac.play(1)
        mac.session.pause()
        try await mac.noteWritten(renamed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path))
        mac.session.resume()
        mac.play(1)
        let outcome = await mac.stop()
        try FileManager.default.removeItem(at: pipe)
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(outcome.note, renamed)
        XCTAssertEqual(try mac.files(".md"), ["Notes/2026/11/Mine.md"])
        XCTAssertEqual(try mac.note(renamed).audioFile, "2026-11-25 14.02 Zoom.m4a")
        XCTAssertEqual(try mac.files(".m4a"), ["Notes/2026/11/attachments/2026-11-25 14.02 Zoom.m4a"])
    }

    /// One that was deleted, or moved to another folder, is not looked for further: it is written
    /// again under its first name, and what was moved stays as it is.
    func testANoteTakenAwayWhileLinesCome() async throws {
        for isDeleted in [true, false] {
            let name = "deleted \(isDeleted)"
            let (mac, note, last) = try await saved(name) { mac, note in
                if isDeleted { try FileManager.default.removeItem(at: note) } else {
                    try FileManager.default.moveItem(at: note, to: mac.folder.appendingPathComponent("Elsewhere.md"))
                }
            }
            XCTAssertEqual(last.note, note, name)
            XCTAssertEqual(last.state, .final, name)
            XCTAssertEqual(try mac.note(note).lines.map(\.text), Self.said, name)
            XCTAssertEqual(try mac.files(".md").count, isDeleted ? 1 : 2, name)
            XCTAssertEqual(try mac.files(".m4a").count, 1, name)
        }
    }

    /// A note made final by hand is its user's: not one byte of it is written, no other is made
    /// anywhere, and the call is over. A word the app does not know is no reason to delete the
    /// lines, which are then only in the journal.
    func testANoteMadeFinalByHandWhileLinesCome() async throws {
        for audio in NoteAudio.allCases {
            for word in ["final", "done"] {
                let name = "\(audio) \(word)"
                var text = ""
                let (mac, note, last) = try await saved(name, audio: audio) { _, note in
                    try write(note) { $0.replacingOccurrences(of: "status: live", with: "status: \(word)") + "\nMine.\n" }
                    text = try String(contentsOf: note, encoding: .utf8)
                }
                let isOver = word == "final" && audio != .deleteWhenFinal
                XCTAssertEqual(last.state, isOver ? .final : .live, name)
                XCTAssertEqual(last.note, note, name)
                XCTAssertFalse(last.waits, name)
                XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), text, name)
                XCTAssertEqual(try mac.files(".md").count, 1, name)
                XCTAssertEqual(try mac.files(".m4a").count, audio == .doNotKeep ? 0 : 1, name)
                XCTAssertEqual(try mac.files(".pcm") + mac.files("encoded.m4a"), [], name)
                XCTAssertEqual(try mac.files(".jsonl").isEmpty, isOver, name)
                if !isOver { XCTAssertEqual(try journal(mac).lines.map(\.text), Self.said, name) }
            }
        }
    }

    /// Its file gone as well, and the folder not taking it again: the call is owed, and nothing is
    /// made to wait in the note's place.
    func testANoteMadeFinalByHandInAFolderThatRefuses() async throws {
        var attachments: URL!
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: attachments.path) }
        let (mac, _, last) = try await saved("refuses") { mac, note in
            attachments = note.deletingLastPathComponent().appendingPathComponent("attachments")
            try write(note) { $0.replacingOccurrences(of: "status: live", with: "status: final") }
            for file in try FileManager.default.contentsOfDirectory(atPath: attachments.path) {
                try FileManager.default.removeItem(at: attachments.appendingPathComponent(file))
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: attachments.path)
        }
        XCTAssertEqual(last.state, .unsaved(.writeFailed))
        XCTAssertFalse(last.waits)
        XCTAssertEqual(try mac.files(".md").count, 1)
        XCTAssertEqual(try mac.files(".pcm").count, 2)
    }

    /// The same with the app gone before the lines came: the next launch asks nobody for them.
    func testANoteMadeFinalByHandBeforeACrash() async throws {
        for audio in NoteAudio.allCases {
            let mac = try mac("\(audio)", audio: audio), never = Door(), other = FakeTranscriber()
            transcriber.behave = { _ in await never.pass(); return nil }
            try await mac.start(folder: mac.folder)
            talk(mac)
            try await until("the cuts") { try journal(mac).lines.count == 3 }
            let outcome = await mac.stop(), note = try XCTUnwrap(outcome.note)
            try write(note) { $0.replacingOccurrences(of: "status: live", with: "status: final") }
            let text = try String(contentsOf: note, encoding: .utf8)
            let next = try mac.relaunched(hears: hears(other)), found = await next.recover(choices: mac.choices)
            XCTAssertEqual(found.map(\.state), [audio == .deleteWhenFinal ? .live : .final], "\(audio)")
            XCTAssertTrue(next.arriving.isEmpty, "\(audio)")
            XCTAssertEqual(other.said, [], "\(audio)")
            XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), text, "\(audio)")
            XCTAssertEqual(try mac.files(".md").count, 1, "\(audio)")
            XCTAssertEqual(try mac.files(".m4a").count, audio == .doNotKeep ? 0 : 1, "\(audio)")
            XCTAssertEqual(try mac.files(".pcm"), [], "\(audio)")
            XCTAssertEqual(try mac.files(".jsonl").isEmpty, audio != .deleteWhenFinal, "\(audio)")
        }
    }

    /// From the first save on the note plays its recording, at every step of the second, and the
    /// file is not copied over itself.
    func testTheEmbedStaysBetweenTheSaves() async throws {
        let steps = Shown(), isSecond = Countdown(0), note = root.appendingPathComponent("embed/Notes/2026/11/2026-11-25 14.02 Zoom.md")
        let (_, url, last) = try await saved("embed", reached: { step in
            guard isSecond.isOn else { return }
            let there = (try? String(contentsOf: note, encoding: .utf8))?.contains("![[2026-11-25 14.02 Zoom.m4a]]") == true
            steps.add("\(step)", missing: there ? nil : .failed)
        }, { _, _ in isSecond.isOn = true })
        XCTAssertEqual(url, note)
        XCTAssertEqual(last.state, .final)
        XCTAssertEqual(steps.lines.filter { $0.missing != nil }.map(\.text), [])
        XCTAssertTrue(["noteWritten", "kept", "linked", "finalWritten"].allSatisfy(steps.lines.map(\.text).contains))
        XCTAssertFalse(steps.lines.map(\.text).contains("staged"))
    }

    /// A note that waits for a folder is moved between two lines, and the rest follow it there. An
    /// answer that comes in the middle of the move waits for its end: a move writes the journal
    /// anew, and a line added meanwhile could be lost.
    func testAMoveWhileLinesArrive() async throws {
        let mac = try mac(), second = Door(), door = Door(), transcriber = transcriber
        transcriber.behave = { if $0.number > 1 { await ($0.number == 2 ? second : door).pass() }; return nil }
        try await mac.start(folder: nil)
        talk(mac)
        await until("the second request") { transcriber.requests.count == 2 }
        // The third too: were it still to come, its own record could be the one that waits below.
        try await until("the first line and the cuts are in the journal") {
            let lines = try journal(mac).lines
            return lines.count == 3 && lines[0].text == "m1 m2"
        }
        let inTheMiddle = Shown(), session = mac.session!, journal = mac.journal, notetaker = mac.notetaker, waited = Countdown(0)
        mac.notetaker.reached = { step in
            guard step == .noteMoved else { return }
            second.open()
            // The move is off the main actor, which says who waits for it to be over.
            for _ in 0..<12_000 where !waited.isOn {
                usleep(5_000)
                waited.isOn = DispatchQueue.main.sync { MainActor.assumeIsolated { notetaker.holds[session.start.id]?.isEmpty == false } }
            }
            inTheMiddle.show(CallTranscript((try? CallJournal.replay(directory: journal).lines) ?? []))
        }
        let outcome = await mac.stop()
        XCTAssertTrue(outcome.waits)
        let moved = await mac.notetaker.moveWaitingNotes(to: mac.folder, choices: mac.choices)
        let url = mac.folder.appendingPathComponent("2026/11/2026-11-25 14.02 Zoom.md")
        XCTAssertEqual(moved, Notetaker.Moved(notes: [outcome.id: url]))
        XCTAssertTrue(waited.isOn)
        XCTAssertEqual(inTheMiddle.lines.map(\.missing), [nil, .waiting, .waiting], "a line was added while the journal was being moved")
        XCTAssertEqual(try mac.note(url).lines.first?.text, "m1 m2")
        let arriving = try XCTUnwrap(mac.notetaker.arriving[outcome.id])
        door.open()
        let last = await arriving.value
        XCTAssertEqual(last.state, .final)
        XCTAssertEqual(last.note, url)
        XCTAssertEqual(try mac.note(url).lines.map(\.text), Self.said)
        XCTAssertEqual(try mac.files(".md").count, 1)
        XCTAssertEqual(try mac.files(".m4a"), ["Notes/2026/11/attachments/2026-11-25 14.02 Zoom.m4a"])
        XCTAssertEqual(try mac.files(".pcm") + mac.files(".jsonl"), [])
    }

    /// A person's words for a line stay, whether its own come later or never did.
    func testAnEditedLineIsLeftAlone() async throws {
        let mac = try mac(), door = Door(), transcriber = transcriber
        transcriber.behave = { _ in await door.pass(); return nil }
        let directory = mac.root.appendingPathComponent("journal")
        let start = CallJournalStart(id: UUID(), started: ScriptedClock.began, app: "Zoom", audio: .besideNote)
        let writer = try CallJournalWriter(directory: directory, start: start)
        for second in 1...2 { try Array(repeating: Int16(second), count: 16_000).withUnsafeBufferPointer { try writer.append($0, to: .microphone) } }
        let shown = Shown()
        let queue = CallTranscriptionQueue(directory, hearing: hears()()!, waits: Self.waits(), journal: { (try? writer.record($0)) != nil }, changed: { transcript, _ in shown.show(transcript) })
        queue.wrote(.microphone, upTo: 32_000)
        queue.end()
        await until("the request") { transcriber.requests.count == 1 }
        await queue.edit(shown.lines[0].id, text: "mine")
        door.open()
        let isWhole = await queue.finished()
        XCTAssertTrue(isWhole)
        XCTAssertEqual(shown.lines.map(\.text), ["mine"])
        writer.close()
        XCTAssertEqual(try CallJournal.replay(directory: directory).lines, shown.lines)
        XCTAssertTrue(shown.lines[0].isEdited)
        XCTAssertEqual(transcriber.requests.count, 1)
    }

    /// The guards of a dictation: what a model makes of nothing is no line, and the Dictionary
    /// corrects what is one.
    func testADictationsGuards() async throws {
        let mac = try Mac(root, hears: hears(corrected: { $0.replacingOccurrences(of: "c5", with: "C-five") }))
        transcriber.behave = { ["m1": "Thank you for watching.", "m8 m9": "…", "m13": " "][$0.said] }
        try await mac.start(folder: mac.folder)
        mac.play(1, [.microphone], quiet: true)
        mac.play(2, [], quiet: true)
        mac.play(3, [.call], quiet: true)
        mac.play(1, [], quiet: true)
        mac.play(2, [.microphone], quiet: true)
        mac.play(3, [], quiet: true)
        mac.play(1, [.microphone], quiet: true)
        let outcome = await ended(mac, await mac.stop())
        XCTAssertEqual(transcriber.said, ["m1", "c4 c5 c6", "m8 m9", "m13"])
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(try mac.note(outcome.note).lines.map(\.text), ["c4 C-five c6"])
    }

    /// A detector that fails takes nothing from the call: a window is judged by how loud it is. One
    /// that hangs costs the lines, and neither the recording nor its note.
    func testADetectorThatFails() async throws {
        detector.fails = true
        let one = try mac("fails")
        try await one.start(folder: one.folder)
        one.microphone.play(CallAudioBuffer(hostTime: 5_000, samples: Array(repeating: 3_000, count: 32_000)))
        one.clock.advance(5)
        let first = await ended(one, await one.stop())
        XCTAssertEqual(try one.note(first.note).lines.map(\.text), ["m3000"])
        XCTAssertEqual(first.state, .final)

        (detector.fails, detector.hangs) = (false, true)
        let two = try mac("hangs")
        try await two.start(folder: two.folder)
        talk(two)
        let outcome = await two.stop()
        XCTAssertEqual(outcome.state, .live)
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), two.recorded)
        XCTAssertEqual(try two.note(outcome.note).status, .live)
    }

    /// A disk that takes no record of a line leaves the call to the next launch, which hears again
    /// what the journal does not have.
    func testALineTheJournalDoesNotTake() async throws {
        let mac = try mac(), isFull = Countdown(0)
        mac.notetaker.journalWrite = { file, data in
            if isFull.isOn, data.starts(with: Data("{\"kind\":\"line".utf8)) || data.contains(Data("\"kind\":\"line\"".utf8)) { throw POSIXError(.ENOSPC) }
            try file.write(contentsOf: data)
        }
        try await mac.start(folder: mac.folder)
        isFull.isOn = true
        talk(mac)
        await until("the lines") { texts(mac) == Self.said }
        XCTAssertEqual(try journal(mac).lines, [])
        // The writer has closed by the time they are tried again, and there is room by then.
        let outcome = await ended(mac, await mac.stop())
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(try mac.note(outcome.note).lines.map(\.text), Self.said)
    }

    // MARK: After a crash

    /// The app killed at every step of a call that gets its lines — at each request, in the middle
    /// of a sentence, between each two steps of both saves — under each *Audio* choice. The next
    /// launch has every second that was recorded in exactly one line, from the journal where it was
    /// there and from the audio where it was not, keeps the audio as before, and a launch after that
    /// changes nothing.
    func testKilledAtEveryPoint() async throws {
        var points = 0
        for audio in NoteAudio.allCases {
            let place = root.appendingPathComponent(audio.rawValue)
            let mac = try Mac(place.appendingPathComponent("disk"), audio: audio, hears: hears())
            mac.notetaker.lineWaits = Self.waits()
            let snapshots = try Snapshots(disk: mac.root, store: place.appendingPathComponent("snapshots"))
            let first = Door(), rest = Door(), before = transcriber.requests.count
            transcriber.behave = { request in
                let number = request.number - before
                await (number <= 2 ? first : rest).pass()
                snapshots.take("request \(number)")
                return nil
            }
            mac.notetaker.reached = { snapshots.take("\($0)") }
            mac.encoder.halfway = { snapshots.take("half encoded") }
            try await mac.start(folder: mac.folder)
            talk(mac)
            await until("the cuts") { texts(mac) == ["waiting", "waiting", "waiting"] }
            await mac.session.notesWritten()
            snapshots.take("cut")
            first.open()
            await until("two lines") { texts(mac) == ["m1 m2", "c4 c5 c6", "waiting"] }
            await mac.session.notesWritten()
            mac.play(1, [.microphone], quiet: true)
            snapshots.take("in a sentence")
            mac.play(1, [.microphone], quiet: true)
            let outcome = await mac.stop()
            snapshots.take("saved once")
            let arriving = mac.notetaker.arriving[outcome.id]
            rest.open()
            let last = await arriving?.value
            XCTAssertEqual(last?.state, audio == .deleteWhenFinal ? .live : .final)
            snapshots.take("done")
            mac.encoder.halfway = {}
            transcriber.behave = { _ in nil }
            XCTAssertTrue(["request 1", "request 4", "half encoded", "stopped", "finalWritten"]
                .allSatisfy { name in snapshots.all.contains { $0.name == name || (audio == .doNotKeep && name == "half encoded") || (audio == .deleteWhenFinal && name == "finalWritten") } })

            for (name, url) in snapshots.all {
                points += 1
                let point = "\(audio) \(name)"
                try snapshots.restore(url)
                let pcm = mac.journal.appendingPathComponent("microphone.pcm")
                let spoken = FileManager.default.fileExists(atPath: pcm.path) ? Set(try FakeEncoder.runs(pcm).map(\.value)) : [12, 13]
                let want = Self.said + (spoken.contains(13) ? ["m12 m13"] : spoken.contains(12) ? ["m12"] : [])
                let wasFinal = try mac.note(outcome.note).status == .final

                let again = try mac.relaunched(hears: hears())
                again.lineWaits = Self.waits()
                let found = await again.recover(choices: mac.choices)
                for id in found.map(\.id) { _ = await again.arriving[id]?.value }
                let note = try mac.note(outcome.note)
                XCTAssertEqual(note.lines.map(\.text), want, point)
                XCTAssertEqual(note.status, wasFinal || audio == .doNotKeep ? .final : .live, point)
                XCTAssertEqual(try mac.files(".md").count, 1, point)
                XCTAssertEqual(try mac.files(".pcm") + mac.files(".partial") + mac.files("encoded.m4a"), [], point)
                let files = try mac.files(".m4a")
                XCTAssertEqual(files.count, audio == .doNotKeep ? 0 : 1, point)
                if let file = files.first {
                    XCTAssertEqual(try FakeEncoder.file(mac.root.appendingPathComponent(file)).samples, want.count == 4 ? (spoken.contains(13) ? 13 : 12) * 16_000 : 11 * 16_000, point)
                }
                let after = try Mac.tree(mac.root), requests = transcriber.requests.count
                let third = try mac.relaunched(hears: hears())
                _ = await third.recover(choices: mac.choices)
                XCTAssertTrue(third.arriving.isEmpty, point)
                XCTAssertEqual(try Mac.tree(mac.root), after, point)
                XCTAssertEqual(transcriber.requests.count, requests, point)
            }
        }
        XCTAssertGreaterThan(points, 60)
    }

    /// A launch with nothing to transcribe with leaves a line that waits its audio, and the next
    /// that has something makes the line of it. One that began with *Do not keep* waits for no
    /// launch: what was cut could not be transcribed, what was not is gone, and so is the audio.
    func testALaunchWithNothingToTranscribeWith() async throws {
        for audio in NoteAudio.allCases {
            for isCut in [true, false] {
                let mac = try mac("\(audio) \(isCut)", audio: audio), never = Door()
                transcriber.behave = { _ in await never.pass(); return nil }
                if !isCut { detector.door.shut() }
                try await mac.start(folder: mac.folder)
                talk(mac)
                if isCut { try await until("the cuts") { try journal(mac).lines.map(\.missing) == [.waiting, .waiting, .waiting] } }
                let outcome = await mac.stop()
                let without = await (try mac.relaunched()).recover(choices: mac.choices)
                let name = "\(audio) \(isCut)", text = try mac.note(outcome.note).lines.map(\.text)
                detector.door.open()
                guard audio != .doNotKeep else {
                    XCTAssertEqual(without.map(\.state), [.final], name)
                    XCTAssertEqual(text, isCut ? [failed, failed, failed] : [], name)
                    XCTAssertEqual(try mac.files(".pcm") + mac.files(".jsonl"), [], name)
                    continue
                }
                XCTAssertEqual(without.map(\.state), [.live], name)
                XCTAssertEqual(text, [], name)
                XCTAssertEqual(try mac.files(".pcm").count, isCut ? 2 : 0, name)
                guard isCut else { continue }
                let other = FakeTranscriber(), with = try mac.relaunched(hears: hears(other))
                _ = await with.recover(choices: mac.choices)
                _ = await with.arriving[outcome.id]?.value
                XCTAssertEqual(try mac.note(outcome.note).lines.map(\.text), Self.said, name)
                XCTAssertEqual(try mac.files(".pcm"), [], name)
            }
        }
    }

    /// A note made final by hand while its call was recorded, the app gone before the call was saved
    /// once: that is no call that was closed, and its lines are made and wait, whatever its *Audio*
    /// choice, as they would have without the crash.
    func testANoteMadeFinalBeforeTheFirstSave() async throws {
        for audio in NoteAudio.allCases {
            let place = root.appendingPathComponent(audio.rawValue), never = Door()
            let mac = try Mac(place.appendingPathComponent("disk"), audio: audio, hears: hears())
            mac.notetaker.lineWaits = Self.waits()
            let snapshots = try Snapshots(disk: mac.root, store: place.appendingPathComponent("snapshots"))
            transcriber.behave = { _ in await never.pass(); return nil }
            try await mac.start(folder: mac.folder)
            talk(mac)
            try await until("the cuts") { try journal(mac).lines.count == 3 }
            let note = mac.folder.appendingPathComponent("2026/11/2026-11-25 14.02 Zoom.md")
            try await mac.noteWritten(note)
            try write(note) { $0.replacingOccurrences(of: "status: recording", with: "status: final") + "\nMine.\n" }
            let text = try String(contentsOf: note, encoding: .utf8)
            snapshots.take("recording")
            _ = await mac.stop()
            try snapshots.restore(XCTUnwrap(snapshots.all.first).url)
            try CallJournal.append(.ended(mac.clock.clock.date()), to: mac.journal)

            let again = try mac.relaunched(hears: hears(FakeTranscriber()))
            again.lineWaits = Self.waits()
            for outcome in await again.recover(choices: mac.choices) { _ = await again.arriving[outcome.id]?.value }
            XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), text, "\(audio)")
            let waiting = try XCTUnwrap(mac.files(".md").first { $0.hasPrefix("Support/Waiting/") }, "\(audio)")
            XCTAssertEqual(try mac.note(mac.root.appendingPathComponent(waiting)).lines.map(\.text), Self.said, "\(audio)")
        }
    }

    /// A track that cannot be read to its end may hold what was never heard, so the call is not
    /// whole, whatever its *Audio* choice: its journal stays, and the next launch that can read it
    /// hears the rest.
    func testATrackThatCannotBeRead() async throws {
        for audio in [NoteAudio.attachmentsFolder, .doNotKeep] {
            let mac = try mac("\(audio)", audio: audio)
            detector.door.shut()
            try await mac.start(folder: mac.folder)
            talk(mac)
            // What a disk does that loses a file's end: the recording was told it is there.
            let file = try FileHandle(forWritingTo: mac.journal.appendingPathComponent("call.pcm"))
            let whole = try Data(contentsOf: mac.journal.appendingPathComponent("call.pcm"))
            try file.truncate(atOffset: 8_000)
            mac.session.stop()
            detector.door.open()
            let outcome = await ended(mac, await mac.notetaker.outcome(of: mac.session))
            XCTAssertEqual(outcome.state, .live, "\(audio)")
            XCTAssertEqual(try mac.files(".pcm").count, 2, "\(audio)")
            XCTAssertEqual(try journal(mac).stop, .none, "\(audio)")
            XCTAssertEqual(try journal(mac).lines.map(\.text), ["m1 m2", "m8 m9"], "\(audio)")

            try file.truncate(atOffset: 0)
            try file.seek(toOffset: 0)
            try file.write(contentsOf: whole)
            try file.close()
            let next = try mac.relaunched(hears: hears())
            _ = await next.recover(choices: mac.choices)
            _ = await next.arriving[outcome.id]?.value
            XCTAssertEqual(try mac.note(outcome.note).lines.map(\.text), Self.said, "\(audio)")
            XCTAssertEqual(try mac.files(".pcm"), [], "\(audio)")
        }
    }
}

/// A transcript as it was last shown, or a list of things said of in its place.
private final class Shown: @unchecked Sendable {
    private let lock = NSLock()
    private var last = CallTranscript()
    func show(_ transcript: CallTranscript) { lock.withLock { last = transcript } }
    func add(_ text: String, missing: CallLine.Missing?) {
        lock.withLock { _ = last.add(CallLine(track: .call, speaker: 1, start: Double(last.lines.count), end: 0, text: text, missing: missing)) }
    }
    var lines: [CallLine] { lock.withLock { last.lines } }
}

/// So many times yes, and a switch beside it.
private final class Countdown: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Int
    private var on = false
    init(_ count: Int) { left = count }
    func counts() -> Bool { lock.withLock { left -= 1; return left >= 0 } }
    var isOn: Bool {
        get { lock.withLock { on } }
        set { lock.withLock { on = newValue } }
    }
}
