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

    /// What the strip is told of the lines: late once the oldest that waits is too far behind, failing
    /// while the last one sent failed, and nothing once they come.
    func testWhenLinesAreInTrouble() {
        let late = STTTuning.callLateSeconds, first = line(.microphone, 10), second = line(.call, 30), third = line(.microphone, 50)
        var transcript = CallTranscript([first, second])
        XCTAssertNil(CallTranscript().trouble(at: 3_600), "nobody spoke")
        XCTAssertNil(transcript.trouble(at: 11 + late))
        XCTAssertEqual(transcript.trouble(at: 11.1 + late), .late)
        _ = transcript.answer(first.id, text: "said", language: nil)
        XCTAssertNil(transcript.trouble(at: 11.1 + late), "the next is not late yet")
        _ = transcript.fail(second.id)
        XCTAssertNil(transcript.trouble(at: 900), "one that failed may be a clip no vendor takes")
        transcript.add(third)
        XCTAssertEqual(transcript.trouble(at: 90), .late)
        _ = transcript.fail(third.id)
        XCTAssertEqual(transcript.trouble(at: 90), .failing, "two in a row")
        _ = transcript.answer(third.id, text: "said", language: nil)
        XCTAssertNil(transcript.trouble(at: 90), "one that failed earlier is the transcript's to say")
        XCTAssertNil(CallTranscript([line(.call, 1, .failed), line(.call, 3, .failed), line(.call, 5, nil)]).trouble(at: 900))
        XCTAssertNil(CallTranscript([line(.call, 1, .failed)]).trouble(at: 900))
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
    private var languages: [String?] = []
    var asked: [String?] { lock.withLock { languages } }

    var requests: [Request] { lock.withLock { made } }
    var said: [String] { requests.map(\.said) }

    func transcribe(audioFileURL: URL, language: String?) async throws -> String {
        lock.withLock { languages.append(language) }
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

    private func hears(_ transcriber: FakeTranscriber? = nil, corrected: @escaping @Sendable (String) -> String = { $0 }) -> @MainActor () -> Result<CallHearing, CallEngine.Lack> {
        { [detector, transcriber = transcriber ?? self.transcriber] in
            .success(CallHearing(detector: { detector }, party: "fake", transcriber: transcriber, corrected: corrected))
        }
    }

    /// No test but the one it is for waits for a request's limit, which a Mac asleep runs out too.
    private static func waits(answer: TimeInterval = 86_400, refused: [TimeInterval] = STTTuning.callRefusedSeconds,
                              last: TimeInterval = 0, note: TimeInterval = 0) -> CallTranscriptionQueue.Waits {
        CallTranscriptionQueue.Waits(answer: answer, refused: refused, last: last, note: note, gone: 0)
    }

    /// For a call whose app is gone before its lines are in: in a test it is still here, and is not to
    /// write the note beside the one that comes after it.
    private static var gone: CallTranscriptionQueue.Waits { waits(note: 3_600) }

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
        var problem: Error?
        while SuspendingClock.now < end {
            // A note that is not written yet, or is just being replaced, cannot be read.
            do { if try isSo() { return } } catch { problem = error }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("never came: \(what)\(problem.map { ", \($0)" } ?? "")", line: line)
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
            let mac = try Mac(root.appendingPathComponent(name), hears: hearing(transcriber, detector: { detector }))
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

    /// A buffer across a short pause is two writes. When the second fails the first is in the file, and
    /// what was said in it is transcribed as the rest is.
    func testWhatAFailedWriteLeftIsHeard() async throws {
        let mac = try mac(), writes = Countdown(1)
        let isFull = Countdown(0)
        mac.notetaker.journalWrite = { handle, data in
            if isFull.isOn, data.first == 7, !writes.counts() { throw CocoaError(.fileWriteOutOfSpace) }
            try handle.write(contentsOf: data)
        }
        try await mac.start(folder: mac.folder)
        mac.play(1, [], quiet: true)
        isFull.isOn = true
        let start = 5_000 + mac.clock.elapsed
        mac.clock.advance(1)
        mac.session.pause()
        mac.clock.advance(0.2)
        mac.session.resume()
        mac.clock.advance(1)
        mac.microphone.play(CallAudioBuffer(hostTime: start, samples: Array(repeating: 7, count: 2 * 16_000)))
        let outcome = await ended(mac, await mac.notetaker.outcome(of: mac.session))
        XCTAssertEqual(outcome.trouble ?? mac.session.trouble, .diskFull)
        XCTAssertEqual(transcriber.said, ["m7"])
        XCTAssertEqual(transcriber.requests.first?.samples.count { $0 == 7 }, 16_000)
    }

    /// A call out of the loudspeakers: what the microphone hears of it is no line and is not sent, and what
    /// its user says afterwards is one.
    func testTheCallInTheMicrophoneIsNoLine() async throws {
        transcriber.behave = { _ in "said" }
        let mac = try mac()
        try await mac.start(folder: mac.folder)
        var room = Room(seed: 4)
        let quiet = [Float](repeating: 0, count: 32_000), theirs = room.voice(8), call = theirs + quiet + quiet + quiet
        let user = zip(Room.heard(theirs) + quiet + room.voice(2) + quiet, 0...).map { $0.0 }
        for from in stride(from: 0, to: call.count, by: 1_600) {
            let time = 5_000 + mac.clock.elapsed
            mac.clock.advance(0.1)
            for (source, sound) in [(mac.call, call), (mac.microphone, user)] {
                source.play(CallAudioBuffer(hostTime: time, samples: sound[from..<from + 1_600].map { Int16(max(-1, min(1, $0)) * 32_767) }))
            }
        }
        _ = await ended(mac, await mac.stop())
        let lines = mac.session.transcript.lines, mine = lines.filter { $0.track == .microphone }
        XCTAssertTrue(lines.contains { $0.track == .call })
        // The first second may pass, before the room is known.
        XCTAssertLessThanOrEqual(mine.filter { $0.start < 9 }.reduce(0) { $0 + $1.end - $1.start }, 2, "\(mine.map(\.start))")
        XCTAssertEqual(mine.count { $0.start > 9 }, 1)
    }

    /// Said again right after the loudspeakers, with the end of what they said in the line's beginning, the
    /// same words are the user's. The call may end in any place of a window.
    func testWordsSaidAfterTheCallAreKept() async throws {
        transcriber.behave = { _ in "we ship on Friday" }
        for (name, last) in [("whole", 1_600), ("past the end", 1_000)] {
            let mac = try mac(name)
            try await mac.start(folder: mac.folder)
            var room = Room(seed: 5)
            let theirs = room.voice(4), user = [Float](repeating: 0, count: 60_800) + room.voice(3, level: 0.2)
            let call = theirs + [Float](repeating: 0, count: user.count - theirs.count)
            let heard = zip(Room.heard(call), user).map { $0 + $1 }
            for from in stride(from: 0, to: call.count, by: 1_600) {
                let time = 5_000 + mac.clock.elapsed
                mac.clock.advance(0.1)
                let count = from + 1_600 < call.count ? 1_600 : last
                for (source, sound) in [(mac.call, call), (mac.microphone, heard)] {
                    source.play(CallAudioBuffer(hostTime: time, samples: sound[from..<from + count].map { Int16(max(-1, min(1, $0)) * 32_767) }))
                }
            }
            _ = await ended(mac, await mac.stop())
            let mine = mac.session.transcript.lines.filter { $0.track == .microphone }
            XCTAssertTrue(mine.contains { $0.end > 6 && $0.text == "we ship on Friday" }, "\(name): \(mine.map { ($0.start, $0.end) })")
        }
    }

    /// Over at 6 s, recorded until 14 s: what came since is in neither the recording nor the lines, also what
    /// was sent before anyone knew; the line being said as it ended stays whole. Asked about and gone on
    /// with, all of it is there.
    func testARecordingThatEndsWithItsCall() async throws {
        for goesOn in [false, true] {
            let mac = try mac("\(goesOn)")
            try await mac.start(folder: mac.folder)
            let begun = 5_000 + mac.clock.elapsed
            talk(mac)
            // `m8 m9` was said by then, after the end.
            await until("the lines") { texts(mac) == Self.said }
            mac.session.seemsOver(since: begun + 6)
            mac.play(2, [.microphone], quiet: true)
            mac.play(1, [], quiet: true)
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(texts(mac), Self.said, "nothing more is heard while it is asked")
            if goesOn { mac.session.goesOn() }
            await mac.notetaker.stop(goesOn ? .asked : .callEnded)
            let outcome = await ended(mac, await mac.notetaker.outcome(of: mac.session)), note = try mac.note(outcome.note)
            XCTAssertEqual(outcome.state, .final)
            XCTAssertEqual(mac.session.ending, goesOn ? .asked : .callEnded)
            XCTAssertEqual(note.lines.map(\.text), goesOn ? Self.said + ["m12 m13"] : ["m1 m2", "c4 c5 c6"])
            let file = try FakeEncoder.file(XCTUnwrap(outcome.audio))
            // The line of the call's last words goes on for a window past them.
            XCTAssertEqual(Double(file.samples) / 16_000, goesOn ? 14 : 6, accuracy: 0.6)
            XCTAssertEqual(note.frontMatter.text("ended"), goesOn ? "2026-11-25T14:02:31+02:00" : "2026-11-25T14:02:23+02:00")
        }
    }

    /// A line of one track that goes on past the end keeps its audio, and does not keep one that the other
    /// track begins meanwhile. Any stop is a yes to the question, and what it takes out is out of the
    /// journal by the time it returns, for a quit that waits for no more.
    func testALineAcrossTheEnd() async throws {
        let mac = try mac(waits: Self.gone)
        try await mac.start(folder: mac.folder)
        let begun = 5_000 + mac.clock.elapsed
        talk(mac)
        await until("the lines") { texts(mac) == Self.said }
        // In the middle of `m1 m2`: the call's line begins after it, and so does the user's next.
        mac.session.seemsOver(since: begun + 1)
        await mac.notetaker.stop()
        let found = try journal(mac)
        XCTAssertEqual(found.lines.map(\.text), ["m1 m2"])
        XCTAssertEqual(found.samples[.microphone], CallTimeline.frames(try XCTUnwrap(found.lines.first).end))
        XCTAssertEqual(found.samples[.call], 16_000)
        let outcome = await ended(mac, await mac.notetaker.outcome(of: mac.session))
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(try mac.note(outcome.note).lines.map(\.text), ["m1 m2"])
    }

    /// The same when the end comes in a pause, and when a crash comes instead of the answer: then all of it
    /// is kept.
    func testAnEndInAPauseAndAnEndNobodyAnswered() async throws {
        let mac = try mac("paused")
        try await mac.start(folder: mac.folder)
        let begun = 5_000 + mac.clock.elapsed
        mac.play(3, [.microphone], quiet: true)
        mac.session.pause()
        mac.play(5, [], recorded: false, quiet: true)
        mac.session.seemsOver(since: begun + 5)
        mac.play(2, [], recorded: false, quiet: true)
        await mac.notetaker.stop(.callEnded)
        let outcome = await ended(mac, await mac.notetaker.outcome(of: mac.session))
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(try mac.note(outcome.note).lines.map(\.text), ["m1 m2 m3"])
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)).samples, 48_000)

        let gone = try self.mac("gone", waits: Self.gone)
        try await gone.start(folder: gone.folder)
        gone.play(2, [.microphone], quiet: true)
        gone.session.seemsOver(since: 5_000 + gone.clock.elapsed - 1)
        gone.play(2, [], quiet: true)
        XCTAssertEqual(try journal(gone).marks.map(\.kind), [.endSuspected])
        XCTAssertEqual(try journal(gone).samples[.call], 64_000)
    }

    /// A tap that delivers nothing is not waited for by the microphone.
    func testAMicrophoneWithoutTheCallIsHeard() async throws {
        let mac = try mac()
        try await mac.start(folder: mac.folder)
        mac.play(1, [.microphone])
        for _ in 0..<60 {
            mac.clock.advance(0.1)
            mac.microphone.play(CallAudioBuffer(hostTime: 5_000 + mac.clock.elapsed - 0.1, samples: Array(repeating: 0, count: 1_600)))
        }
        await until("its line") { texts(mac) == ["m1"] }
        _ = await ended(mac, await mac.stop())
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
            if request.number == 1 { throw URLError(.badServerResponse) }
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
            let mac = try mac("\(audio)", audio: audio, waits: Self.gone), transcriber = transcriber, before = transcriber.requests.count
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
            let mac = try mac("\(refusals)", waits: Self.waits(refused: [0.01, 0.01, 0.01])), transcriber = FakeTranscriber(), left = Countdown(refusals), cut = Door()
            transcriber.behave = { _ in
                await cut.pass()
                if left.counts() { throw TranscriptionError.httpError(.groq, 429, "") }
                return nil
            }
            let notetaker = Notetaker(support: mac.support, encoder: mac.encoder, clock: mac.clock.clock, hears: hears(transcriber))
            notetaker.lineWaits = mac.notetaker.lineWaits
            let session = try await notetaker.start(app: "Zoom", folder: mac.folder, choices: mac.choices, microphone: mac.microphone, call: mac.call)
            talk(mac)
            // Answers do not wait for the cuts, and a failed line goes after the ones there are.
            await until("the cuts") { session.transcript.lines.count == 3 }
            cut.open()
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
        transcriber.behave = { _ in throw URLError(.badServerResponse) }
        try await mac.start(folder: mac.folder)
        talk(mac)
        let outcome = await ended(mac, await mac.stop())
        XCTAssertEqual(transcriber.said, Self.said + Self.said)
        XCTAssertGreaterThanOrEqual(transcriber.requests[3].made - transcriber.requests[2].made, .seconds(0.5))
        XCTAssertEqual(outcome.state, .live)
    }

    // MARK: Without a network

    /// A network that can be cut and brought back, for a transcriber and for who waits for it.
    private final class Network: @unchecked Sendable {
        private let up = Countdown(0), back = Door()
        var isUp: Bool { up.isOn }
        func comes() { up.isOn = true; back.open() }
        func goes() { up.isOn = false; back.shut() }
        func returned() async { await back.pass() }
    }

    /// Two calls recorded whole without a network, under each kind of *Audio* choice: each is saved at
    /// its stop with a `live` note, nothing of either is a line that failed, its audio waits, and once
    /// there is a network both get every line and are whole.
    func testCallsWithoutANetwork() async throws {
        for audio in [NoteAudio.attachmentsFolder, .doNotKeep] {
            let mac = try mac("\(audio)", audio: audio), network = Network(), before = transcriber.requests.count
            mac.notetaker.lineWaits.network = { await network.returned() }
            transcriber.behave = { _ in if network.isUp { nil } else { throw URLError(.notConnectedToInternet) } }
            var outcomes: [CallOutcome] = []
            for number in 1...2 {
                try await mac.start(folder: mac.folder)
                talk(mac)
                let session = mac.session!
                await until("the cuts") { texts(mac) == ["waiting", "waiting", "waiting"] && mac.notetaker.waits[session.start.id] == .network }
                XCTAssertEqual(mac.notetaker.linesTrouble(of: session), .offline)
                outcomes.append(await mac.stop())
                XCTAssertEqual(outcomes.last?.state, .live, "\(audio)")
                XCTAssertEqual(try mac.files(".pcm").count, 2 * number, "\(audio)")
            }
            XCTAssertEqual(transcriber.requests.count, before + 2, "each asks once, and then waits")
            XCTAssertEqual(try outcomes.map { try mac.note($0.note).lines }, [[], []])
            XCTAssertEqual(try mac.files(".m4a").count { $0.hasPrefix("Notes/") }, audio == .doNotKeep ? 0 : 2)
            XCTAssertEqual(mac.notetaker.waits.count, 2)
            network.comes()
            for outcome in outcomes {
                // The other may have been whole first.
                let last = mac.notetaker.asItIs(await ended(mac, outcome))
                XCTAssertEqual(last.state, .final, "\(audio)")
                XCTAssertEqual(try mac.note(last.note).status, .final, "\(audio)")
            }
            XCTAssertEqual(try outcomes.map { try mac.note($0.note).lines.map(\.text) }, [Self.said, ["m12 m13", "c15 c16 c17", "m19 m20"]])
            XCTAssertEqual(mac.notetaker.waits, [:])
            XCTAssertEqual(try mac.files(".pcm") + mac.files(".jsonl"), [], "\(audio)")
        }
    }

    /// The app gone while a call waits for a network, opened again without one and gone once more: the
    /// lines and their audio wait through it all, *Do not keep* or not, and the launch that has one
    /// makes every line.
    func testALaunchWithoutANetwork() async throws {
        for audio in [NoteAudio.attachmentsFolder, .doNotKeep] {
            let mac = try mac("\(audio)", audio: audio, waits: Self.gone), network = Network()
            mac.notetaker.lineWaits.network = { await network.returned() }
            transcriber.behave = { _ in throw URLError(.cannotFindHost) }
            try await mac.start(folder: mac.folder)
            talk(mac)
            try await until("the cuts") { try journal(mac).lines.count == 3 }
            let outcome = await mac.stop()
            let without = try mac.relaunched(hears: hears())
            without.lineWaits = mac.notetaker.lineWaits
            let found = await without.recover(choices: mac.choices)
            XCTAssertEqual(found.map(\.state), [.live], "\(audio)")
            await until("it waits") { without.waits == [outcome.id: .network] }
            XCTAssertEqual(try journal(mac).lines.map(\.missing), [.waiting, .waiting, .waiting], "\(audio)")
            XCTAssertEqual(try mac.files(".pcm").count, 2, "\(audio)")

            let other = FakeTranscriber(), with = try mac.relaunched(hears: hears(other))
            with.lineWaits = Self.waits()
            _ = await with.recover(choices: mac.choices)
            let last = await with.arriving[outcome.id]?.value
            XCTAssertEqual(last?.state, audio == .doNotKeep ? .final : .live)
            XCTAssertEqual(try mac.note(outcome.note).lines.map(\.text), Self.said, "\(audio)")
            XCTAssertEqual(try mac.files(".pcm"), [], "\(audio)")
        }
    }

    /// A vendor that answers with an error has answered: that is a failure with its tries. Only the
    /// last try that finds no network is none, and is made when there is one.
    func testTheLastTryWithoutANetwork() async throws {
        let mac = try mac(), network = Network()
        mac.notetaker.lineWaits.network = { await network.returned() }
        transcriber.behave = { request in
            // The last two are the user's own server, not running and kept from by macOS.
            if request.number <= 3 { throw [TranscriptionError.httpError(.groq, 500, ""), .serverNoAnswer, .localNetworkDenied][request.number - 1] }
            if !network.isUp { throw URLError(.notConnectedToInternet) }
            return nil
        }
        try await mac.start(folder: mac.folder)
        talk(mac)
        await until("the failures") { texts(mac) == ["failed", "failed", "failed"] }
        XCTAssertNil(mac.notetaker.waits[mac.session.start.id])
        XCTAssertEqual(mac.notetaker.linesTrouble(of: mac.session), .failing)
        let outcome = await mac.stop()
        await until("it waits") { mac.notetaker.waits == [outcome.id: .network] }
        XCTAssertEqual(try mac.files(".pcm").count, 2)
        network.comes()
        let last = await ended(mac, outcome)
        XCTAssertEqual(last.state, .final)
        XCTAssertEqual(try mac.note(last.note).lines.map(\.text), Self.said)
    }

    /// A connection lost while the Mac is on its network is the vendor's doing, or that clip's: it is
    /// a failure, or one line could hold up the rest for ever. Lost with the network, it is none.
    func testAConnectionLostWithTheNetworkThere() async throws {
        defer { NetworkPath.update(isSatisfied: false) }
        for isThere in [true, false] {
            NetworkPath.update(isSatisfied: isThere)
            let mac = try mac("\(isThere)"), network = Network(), before = transcriber.requests.count
            mac.notetaker.lineWaits.network = { await network.returned() }
            transcriber.behave = { if $0.number == before + 1 { throw URLError(.networkConnectionLost) } else { nil } }
            try await mac.start(folder: mac.folder)
            talk(mac)
            if isThere {
                await until("the lines") { texts(mac) == Self.said }
                XCTAssertEqual(transcriber.said.dropFirst(before).sorted(), (Self.said + ["m1 m2"]).sorted())
                XCTAssertEqual(mac.notetaker.waits, [:])
            } else {
                await until("it waits") { mac.notetaker.waits[mac.session.start.id] == .network && texts(mac).count == 3 }
                XCTAssertEqual(texts(mac), ["waiting", "waiting", "waiting"])
                network.comes()
                await until("the lines") { texts(mac) == Self.said }
                XCTAssertEqual(Array(transcriber.said.dropFirst(before)), ["m1 m2"] + Self.said)
                XCTAssertNil(mac.notetaker.waits[mac.session.start.id])
                XCTAssertNil(mac.notetaker.linesTrouble(of: mac.session), "still recorded, and nothing is wrong any more")
            }
            _ = await ended(mac, await mac.stop())
        }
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

    /// One moved to another folder is not looked for further: it is written again under its first name,
    /// and what was moved stays as it is.
    func testANoteTakenAwayWhileLinesCome() async throws {
        let (mac, note, last) = try await saved("moved") { mac, note in
            try FileManager.default.moveItem(at: note, to: mac.folder.appendingPathComponent("Elsewhere.md"))
        }
        XCTAssertEqual(last.note, note)
        XCTAssertEqual(last.state, .final)
        XCTAssertEqual(try mac.note(note).lines.map(\.text), Self.said)
        XCTAssertEqual(try mac.files(".md").count, 2)
        XCTAssertEqual(try mac.files(".m4a").count, 1)
    }

    /// One that was deleted ends the call: the answer under way is the last, nothing more is sent, not
    /// for a summary either, no note is written, and the journal goes. The recording stays.
    func testANoteDeletedWhileLinesCome() async throws {
        for audio in [NoteAudio.attachmentsFolder, .besideNote, .doNotKeep] {
            let before = transcriber.requests.count
            let (mac, _, last) = try await saved("\(audio)", audio: audio) { mac, note in
                mac.notetaker.summarizes = { true }
                mac.notetaker.awaitsSummary = { _ in XCTFail("a summary is asked for") }
                try FileManager.default.removeItem(at: note)
            }
            XCTAssertEqual(last, CallOutcome(id: last.id, state: .final), "\(audio)")
            XCTAssertEqual(transcriber.requests.count, before + 1, "\(audio)")
            XCTAssertEqual(try mac.files(".md") + mac.files(".pcm") + mac.files(".jsonl"), [], "\(audio)")
            XCTAssertEqual(try mac.files(".m4a").count, audio == .doNotKeep ? 0 : 1, "\(audio)")
        }
    }

    /// A note that is missing before the call was saved ends nothing: until the recording is in the notes
    /// folder the journal has the only one. Nor does one missing with its whole folder, or with all there
    /// was in the notes folder, where that is the note's own.
    func testANoteMissingBeforeTheSaveEndsNothing() async throws {
        for audio in [NoteAudio.attachmentsFolder, .doNotKeep] {
            for (isSaved, isEmptied) in [(false, false), (true, false), (true, true)] {
                let name = "\(audio) \(isSaved) \(isEmptied)", mac = try mac(name, audio: audio, waits: Self.gone), never = Door(), other = FakeTranscriber()
                transcriber.behave = { _ in await never.pass(); return nil }
                if isEmptied { mac.choices.layout = .oneFolder }
                try await mac.start(folder: mac.folder)
                talk(mac)
                try await until("the cuts") { try journal(mac).lines.count == 3 }
                let outcome = await mac.stop(), note = try XCTUnwrap(outcome.note), mark = mac.journal.appendingPathComponent("saved")
                XCTAssertTrue(FileManager.default.fileExists(atPath: mark.path), name)
                let folder = note.deletingLastPathComponent()
                if isSaved {
                    XCTAssertEqual(folder.path == mac.folder.path, isEmptied, name)
                    try FileManager.default.removeItem(at: folder)
                    if isEmptied { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
                } else {
                    // As a crash leaves it once the file is made and before it is in the folder.
                    try FileManager.default.removeItem(at: mark)
                    try FileManager.default.removeItem(at: note)
                    if let audio = outcome.audio { try FileManager.default.removeItem(at: audio) }
                }
                let next = try mac.relaunched(hears: hears(other))
                next.lineWaits = Self.waits()
                let found = await next.recover(choices: mac.choices)
                XCTAssertEqual(found.map(\.id), [outcome.id], name)
                _ = await next.arriving[outcome.id]?.value
                XCTAssertEqual(try mac.note(note).lines.map(\.text), Self.said, name)
                XCTAssertEqual(try mac.files(".m4a").count, audio == .doNotKeep ? 0 : 1, name)
            }
        }
    }

    /// A call that began with no notes folder and went into one afterwards is saved there as any other: its
    /// note deleted, nothing more of it is sent.
    func testANoteDeletedAfterItsMove() async throws {
        for audio in [NoteAudio.attachmentsFolder, .doNotKeep] {
            let mac = try mac("\(audio)", audio: audio), network = Network(), before = transcriber.requests.count
            mac.notetaker.lineWaits.network = { await network.returned() }
            transcriber.behave = { _ in if network.isUp { nil } else { throw URLError(.notConnectedToInternet) } }
            try await mac.start(folder: nil)
            talk(mac)
            try await until("the cuts") { try journal(mac).lines.count == 3 }
            let outcome = await mac.stop()
            await until("it waits") { mac.notetaker.waits == [outcome.id: .network] }
            XCTAssertTrue(outcome.waits)
            let note = try await mac.notetaker.move(outcome.id, to: mac.folder, choices: mac.choices)
            try FileManager.default.removeItem(at: note)
            network.comes()
            _ = await ended(mac, outcome)
            XCTAssertEqual(transcriber.requests.count, before + 1, "\(audio): the one that found no network")
            XCTAssertEqual(try mac.files(".md") + mac.files(".pcm") + mac.files(".jsonl"), [], "\(audio)")
            XCTAssertEqual(try mac.files(".m4a").count, audio == .doNotKeep ? 0 : 1, "\(audio)")
        }
    }

    /// The same for a call that waits for a network, when that is back and at the next launch. With the
    /// notes folder away, or one in it that cannot be read, nothing is known of the note, and the call
    /// gets its lines.
    func testANoteDeletedWhileTheNetworkIsGone() async throws {
        enum How: CaseIterable { case deleted, deletedBeforeALaunch, away, outOfSight }
        for how in How.allCases {
            let name = "\(how)", mac = try mac(name, waits: Self.gone), network = Network(), other = FakeTranscriber()
            mac.notetaker.lineWaits.network = { await network.returned() }
            transcriber.behave = { _ in if network.isUp { nil } else { throw URLError(.notConnectedToInternet) } }
            try await mac.start(folder: mac.folder)
            talk(mac)
            try await until("the cuts") { try journal(mac).lines.count == 3 }
            let outcome = await mac.stop()
            await until("it waits") { mac.notetaker.waits == [outcome.id: .network] }
            let before = transcriber.requests.count
            let locked = mac.folder.appendingPathComponent("Locked"), goesOn = how == .away || how == .outOfSight
            defer { _ = chmod(locked.path, 0o755) }
            if how == .away { try FileManager.default.moveItem(at: mac.folder, to: mac.folder.appendingPathExtension("away")) }
            else if how == .outOfSight {
                // Moved deep into a folder that cannot be listed, which was there before the call was.
                let inside = locked.appendingPathComponent("Inside")
                try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: XCTUnwrap(outcome.note), to: inside.appendingPathComponent("Mine.md"))
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: locked.path)
                XCTAssertEqual(chmod(locked.path, 0o000), 0)
            } else { try FileManager.default.removeItem(at: XCTUnwrap(outcome.note)) }
            if how == .deletedBeforeALaunch {
                let next = try mac.relaunched(hears: hears(other))
                next.lineWaits = Self.waits()
                let found = await next.recover(choices: mac.choices)
                XCTAssertEqual(found, [])
                XCTAssertTrue(next.arriving.isEmpty)
                XCTAssertEqual(other.said, [])
            } else {
                network.comes()
                _ = await ended(mac, outcome)
                XCTAssertEqual(transcriber.requests.count, before + (goesOn ? 3 : 0), name)
                XCTAssertEqual(mac.notetaker.waits, [:], name)
            }
            guard !goesOn else { continue }
            XCTAssertEqual(try mac.files(".md") + mac.files(".pcm") + mac.files(".jsonl"), [], name)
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
            let mac = try mac("\(audio)", audio: audio, waits: Self.gone), never = Door(), other = FakeTranscriber()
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
        let queue = try CallTranscriptionQueue(directory, hearing: hears()().get(), waits: Self.waits(), journal: { (try? writer.record($0)) != nil }, changed: { transcript, _ in shown.show(transcript) })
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

    // MARK: The calls engine

    private func hearing(_ transcriber: any BatchTranscriber, detector: @escaping @Sendable () async -> (any VoiceActivityDetector)?, language: String? = nil,
                         meter: UsageMeter? = nil) -> @MainActor () -> Result<CallHearing, CallEngine.Lack> {
        { .success(CallHearing(detector: detector, party: "fake", transcriber: transcriber, language: language, meter: meter, corrected: { $0 })) }
    }

    /// The one model on this Mac, and who waits for it: a dictation goes before every line of every
    /// call that waits, so it waits for the one line being transcribed and for no other; and a line
    /// that was given up while it waited takes none of the model's time.
    func testADictationGoesFirst() async throws {
        let model = FakeTranscriber(), turns = LocalModelTurns(), doors = (1...3).map { _ in Door() }
        model.behave = { if $0.number <= 3 { await doors[$0.number - 1].pass() }; return nil }
        let ofACall = TakingTurns(transcriber: model, isCall: true, turns: turns), detector = detector
        let macs = try (1...3).map { try Mac(root.appendingPathComponent("\($0)"), hears: hearing(ofACall, detector: { detector })) }
        // Three calls at once, as one recorded while the two before it are still owed lines.
        for (index, mac) in macs.enumerated() {
            mac.notetaker.lineWaits.answer = index == 2 ? 0.2 : 60
            try await mac.start(folder: mac.folder)
            talk(mac)
            await until("the cuts") { mac.session.transcript.lines.count == 3 }
        }
        await until("the first line") { model.requests.count == 1 }
        // The third call has given up each of its lines by now, one after the other.
        await until("the third call's lines") { texts(macs[2]) == ["failed", "failed", "failed"] }

        func dictate(_ second: Int16) -> Task<String, Error> {
            let dictation = TakingTurns(transcriber: model, isCall: false, turns: turns)
            return Task { try await dictation.transcribe(audioFileURL: AudioBufferWriter.writeAudioFile(pcm16: Array(repeating: second, count: 16_000).withUnsafeBytes { Data($0) }), language: nil) }
        }
        let first = dictate(101)
        await until("it waits") { turns.dictationsWaiting == 1 }
        XCTAssertEqual(model.requests.count, 1, "one at a time")
        doors[0].open()
        await until("the dictation") { model.requests.count == 2 }
        XCTAssertEqual(model.said[1], "m101", "behind the one line, before the five that waited longer")
        // Pressed again while the first is transcribed: the same.
        let second = dictate(102)
        await until("it waits") { turns.dictationsWaiting == 1 }
        doors[1].open()
        await until("the second dictation") { model.requests.count == 3 }
        XCTAssertEqual(model.said[2], "m102")
        doors[2].open()
        let texts = [try await first.value, try await second.value]
        XCTAssertEqual(texts, ["m101", "m102"])
        for mac in macs.prefix(2) { await until("the calls' own") { self.texts(mac) == Self.said } }
        XCTAssertEqual(model.said.filter { $0.hasPrefix("m1 ") }.count, 2)
        XCTAssertEqual(model.asked.count, model.requests.count, "what was given up was never handed to the model")
        for mac in macs { _ = await mac.stop() }
    }

    /// A call may begin before the detector has loaded: its lines wait for that, and nothing of it
    /// is lost. With none to load, it is cut by its loudness.
    func testTheDetectorIsWaitedFor() async throws {
        let loaded = Door(), detector = detector
        let mac = try Mac(root.appendingPathComponent("late"), hears: hearing(transcriber, detector: { await loaded.pass(); return detector }))
        try await mac.start(folder: mac.folder)
        talk(mac)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(mac.session.transcript.lines, [])
        // Each pause made meanwhile ends what was said before it, though nothing has heard that yet.
        for _ in 1...2 {
            mac.play(2, [.microphone], quiet: true)
            mac.session.pause()
            mac.session.resume()
        }
        mac.play(2, [.microphone], quiet: true)
        mac.play(2, [], quiet: true)
        loaded.open()
        await until("the lines") { texts(mac) == Self.said + ["m12 m13", "m14 m15", "m16 m17"] }
        _ = await ended(mac, await mac.stop())

        let without = try Mac(root.appendingPathComponent("none"), hears: hearing(transcriber, detector: { nil }))
        try await without.start(folder: without.folder)
        for level in [Int16(3_000), 100, 4_000] {
            without.microphone.play(CallAudioBuffer(hostTime: 5_000 + without.clock.elapsed, samples: Array(repeating: level, count: 48_000)))
            without.clock.advance(3)
        }
        let outcome = await ended(without, await without.stop())
        XCTAssertEqual(try without.note(outcome.note).lines.map(\.text), ["m3000 m100", "m100 m4000"], "the quiet between them is an end")
    }

    /// Every request a vendor answered or refused is in the calls' ledger, with the one language and
    /// the call's length; one that never left this Mac is not, and one that was given up on its way,
    /// which its vendor may bill, counts as one that is.
    func testWhatACallComesTo() async throws {
        let late = Door(), detector = detector, meter = UsageMeter(vendor: .groq, model: "whisper-large-v3-turbo", minimumBilledSeconds: 10)
        let mac = try Mac(root, hears: hearing(transcriber, detector: { detector }, language: "uk", meter: meter))
        mac.notetaker.lineWaits = Self.waits(answer: 1, refused: [0.01])
        mac.notetaker.lineWaits.network = {}
        transcriber.behave = { request in
            switch request.number {
            case 1: throw TranscriptionError.httpError(.groq, 429, "")
            case 3: throw URLError(.notConnectedToInternet)
            case 4: throw URLError(.cannotParseResponse)
            case 5: await late.pass()
            // As a URL session ends a request whose task is cancelled, and one it has waited for too long itself.
            case 6: do { try await Task.sleep(for: .seconds(60)) } catch { throw URLError(.cancelled) }
            case 7: throw URLError(.timedOut)
            case 8: throw CallEngine.Lack.batch(.key(.groq))
            default: break
            }
            return nil
        }
        try await mac.start(folder: mac.folder)
        talk(mac)
        // Refused and answered; without a network, and then refused for good; and given up, its answer
        // coming after all.
        await until("the lines") { texts(mac) == ["m1 m2", "failed", "failed"] }
        late.open()
        mac.play(1, [.call], quiet: true)
        mac.play(2, [], quiet: true)
        await until("the fourth line") { texts(mac).count == 4 && texts(mac)[3] == "failed" }
        // Given up on its way, by this Mac and then by the system; with the key gone, nothing sent; and
        // the fourth line through with its last try.
        let outcome = await ended(mac, await mac.stop())
        XCTAssertEqual(outcome.state, .live)
        XCTAssertEqual(transcriber.requests.count, 9)
        XCTAssertEqual(transcriber.asked, Array(repeating: "uk", count: transcriber.requests.count))
        var calls: [CallUse] = []
        await until("the count") {
            calls = mac.notetaker.ledger.calls(kept: .forever)
            return calls.first?.requests.first?.count == 7
        }
        XCTAssertEqual(calls.map(\.id), [outcome.id])
        XCTAssertEqual(calls[0].date, ScriptedClock.began.date)
        XCTAssertEqual(calls[0].seconds, 14, accuracy: 0.01)
        XCTAssertEqual(calls[0].requests.map(\.failed), [2], "the one that was refused and the one that failed")
        XCTAssertEqual(calls[0].requests.map(\.billed), [50], "ten seconds each, as Groq bills")
    }

    /// With the key taken out in the middle of a call nothing of it is sent, the strip says that its
    /// lines fail, and what it says of them holds: put back before the last try, it mends them all.
    func testAKeyTakenOutAndPutBack() async throws {
        let detector = detector, meter = UsageMeter(vendor: .groq, model: "whisper-large-v3-turbo")
        let mac = try Mac(root, hears: hearing(transcriber, detector: { detector }, meter: meter))
        mac.notetaker.lineWaits = Self.waits()
        transcriber.behave = { if $0.number <= 3 { throw CallEngine.Lack.batch(.key(.groq)) } else { nil } }
        try await mac.start(folder: mac.folder)
        talk(mac)
        await until("the failures") { texts(mac) == ["failed", "failed", "failed"] }
        XCTAssertEqual(mac.session.linesTrouble, .failing)
        XCTAssertEqual(mac.notetaker.ledger.calls(kept: .forever).flatMap(\.requests), [])
        let outcome = await ended(mac, await mac.stop())
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(try mac.note(outcome.note).lines.map(\.text), Self.said)
        XCTAssertNil(mac.session.linesTrouble)
        var requests: [CallUse.Requests] = []
        await until("the count") {
            requests = mac.notetaker.ledger.calls(kept: .forever).flatMap(\.requests)
            return requests.first?.count == 3
        }
        XCTAssertEqual(requests.map(\.failed), [0])
    }

    /// The page is told when a call that was saved gets more lines, and when it is whole; and an
    /// outcome from before the last line says what became of it since.
    func testLinesAfterTheStopAreToldOf() async throws {
        let mac = try mac(), doors = (1...3).map { _ in Door() }
        transcriber.behave = { await doors[$0.number - 1].pass(); return nil }
        let url = mac.folder.appendingPathComponent("2026/11/2026-11-25 14.02 Zoom.md")
        var told: [(state: CallOutcome.State?, lines: [String]?)] = []
        mac.notetaker.linesCame = { told.append(($0?.state, (try? mac.note(url))?.lines.map(\.text))) }
        try await mac.start(folder: mac.folder)
        talk(mac)
        let outcome = await mac.stop()
        await until("the cuts") { texts(mac).count == 3 }
        XCTAssertEqual(outcome.state, .live)
        XCTAssertEqual(mac.notetaker.asItIs(outcome).state, .live)
        doors[0].open()
        await until("told once the note has the first line") { told.last?.lines == ["m1 m2"] }
        doors[1].open()
        doors[2].open()
        let last = await ended(mac, outcome)
        XCTAssertEqual(told.last?.state, .final)
        XCTAssertEqual(told.last?.lines, Self.said)
        XCTAssertTrue(told.dropLast().allSatisfy { $0.state == nil })
        XCTAssertEqual(mac.notetaker.asItIs(outcome), last)
    }

    /// The page open on a call goes on from its saved note to the lines that come after, each as the
    /// note is written for it, and to the last; wired as the app wires it (`NotetakerController`).
    /// With the note renamed under it meanwhile it finds that and goes on.
    func testThePageFollowsTheLinesAfterTheStop() async throws {
        for isRenamed in [false, true] {
            let mac = try mac("renamed \(isRenamed)"), doors = (1...3).map { _ in Door() }, folder = mac.folder, before = transcriber.requests.count
            transcriber.behave = { await doors[$0.number - before - 1].pass(); return nil }
            let list = NotetakerPageModel(mac.notetaker, folder: { folder })
            let page = CallPageModel(list, folder: { folder }, yourName: { "" }, player: CallPlayer(output: .memory(device: { 1 })), disk: CallPageDisk(), patience: 30)
            func read() { list.read(); page.read() }
            mac.notetaker.linesCame = { outcome in
                if let outcome { list.saved(mac.notetaker.asItIs(outcome)) }
                read()
            }
            var lines: [String]? { if case .note(let note, _)? = page.page?.body { note.lines.map(\.said.text) } else { nil } }
            list.isOpen = true
            try await mac.start(folder: folder)
            list.took(mac.session)
            page.open(try XCTUnwrap(list.callsInHand.first))
            talk(mac)
            await until("the cuts") { texts(mac).count == 3 }
            XCTAssertEqual(page.page?.body, .atWork)
            let outcome = await mac.stop()
            list.saved(mac.notetaker.asItIs(outcome))
            read()
            await until("the note") { lines == [] }
            var note = try XCTUnwrap(outcome.note)
            if isRenamed {
                let renamed = note.deletingLastPathComponent().appendingPathComponent("Mine.md")
                try FileManager.default.moveItem(at: note, to: renamed)
                note = renamed
            }
            for (door, said) in zip(doors, [["m1 m2"], ["m1 m2", "c4 c5 c6"], Self.said]) {
                XCTAssertEqual(page.page?.state, .draft)
                door.open()
                await until("\(said.count) line(s), renamed \(isRenamed)") { lines == said && page.page?.notice == nil }
            }
            await until("it is whole") { page.page?.state == .final }
            XCTAssertEqual(lines, Self.said)
            XCTAssertEqual(page.note, note)
            page.close()
        }
    }

    /// With nothing to transcribe with the call is recorded and saved all the same, and says why it
    /// has no lines; its note says that it was not transcribed, and not that nobody spoke.
    func testACallWithNothingToTranscribeWith() async throws {
        let lack = CallEngine.Lack.batch(.key(.groq))
        let mac = try Mac(root.appendingPathComponent("without"), hears: { .failure(lack) })
        try await mac.start(folder: mac.folder)
        talk(mac)
        XCTAssertEqual(mac.session.linesTrouble, .noEngine(lack))
        let outcome = await mac.stop()
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
        let note = try mac.note(outcome.note)
        XCTAssertEqual(note.sections[.transcript], "![[2026-11-25 14.02 Zoom.m4a]]\n\n\(NoteWords(language: NoteWords.appLanguage).noTranscript)")
        XCTAssertEqual(note.lines, [])
        XCTAssertNil(note.note?.participants)
        let calls = mac.notetaker.ledger.calls(kept: .forever)
        XCTAssertEqual(calls.map(\.seconds), [11])
        XCTAssertEqual(calls.map(\.requests), [[]])

        // Where one was there to hear it, a call nobody spoke in does not say so.
        let silent = try self.mac("silent")
        try await silent.start(folder: silent.folder)
        XCTAssertNil(silent.session.linesTrouble)
        silent.play(5, [], quiet: true)
        let heard = await ended(silent, await silent.stop())
        XCTAssertFalse(try String(contentsOf: XCTUnwrap(heard.note), encoding: .utf8).contains(NoteWords(language: NoteWords.appLanguage).noTranscript))

        // Killed in the middle, and found by a launch that has nothing either.
        let killed = try Mac(root.appendingPathComponent("killed"), hears: { .failure(lack) })
        try await killed.start(folder: killed.folder)
        talk(killed)
        // A killed app writes no more, and this one's session is still there.
        await killed.session.notesWritten()
        let found = await (try killed.relaunched(hears: { .failure(lack) })).recover(choices: killed.choices)
        XCTAssertEqual(found.map(\.state), [.live])
        XCTAssertTrue(try String(contentsOf: XCTUnwrap(found[0].note), encoding: .utf8).contains(NoteWords(language: NoteWords.appLanguage).noTranscript))
    }

    /// A launch that finds the call with the engines in `now` to be used, and each a transcriber that
    /// counts in its place: what became of the call, and what each was asked.
    private func launch(_ mac: Mac, with now: Set<String>) async throws -> (found: [CallOutcome], said: [String: [String]], notetaker: Notetaker) {
        let detector = FakeDetector(), keys = Provider.allCases.filter { now.contains($0.rawValue.lowercased()) }
        let asked = Dictionary(uniqueKeysWithValues: ["groq", "elevenlabs", "openai", "local"].map { ($0, FakeTranscriber()) })
        let again = try mac.relaunched { party in
            CallEngine.heir(of: party) {
                CallEngine(settings($0, keys: Dictionary(uniqueKeysWithValues: keys.map { ($0, "key") })), modelInstalled: { _ in now.contains("local") })
            }.map { CallHearing(detector: { detector }, party: $0.party, transcriber: asked[$0.party]!, corrected: { $0 }) }
        }
        again.lineWaits = Self.waits()
        var found = await again.recover(choices: mac.choices)
        for index in found.indices { found[index] = await again.arriving[found[index].id]?.value ?? found[index] }
        return (found, asked.mapValues(\.said).filter { !$0.value.isEmpty }, again)
    }

    /// What the user was told as a call began holds at the next launch: its lines go to the engine it
    /// began with or to a model on this Mac, whatever is picked by then, and those of a call that began
    /// with none, or whose engine is gone, go nowhere and its note says so.
    func testWhoHearsACallFoundAtLaunch() async throws {
        let detector = detector
        for (began, now, hears) in [("groq", ["groq", "elevenlabs"], "groq"), ("groq", ["elevenlabs", "local"], "local"), ("groq", ["elevenlabs"], nil),
                                    ("local", ["groq"], nil), ("local", ["groq", "local"], "local"), (nil, ["groq", "elevenlabs", "local"], nil)] as [(String?, Set<String>, String?)] {
            let place = "\(began ?? "none") \(now.sorted())", mute = FakeTranscriber(), never = Door()
            mute.behave = { _ in await never.pass(); return nil }
            let mac = try Mac(root.appendingPathComponent(place), hears: {
                began.map { .success(CallHearing(detector: { detector }, party: $0, transcriber: mute, corrected: { $0 })) } ?? .failure(.appleRecognizer)
            })
            try await mac.start(folder: mac.folder)
            // Killed before anything was cut, so all of it is still to be heard.
            mac.play(2, [.microphone], quiet: true)
            await mac.session.notesWritten()
            XCTAssertEqual(try journal(mac).start?.engine, began, place)

            let (found, said, _) = try await launch(mac, with: now)
            XCTAssertEqual(said, hears.map { [$0: ["m1 m2"]] } ?? [:], place)
            let note = try mac.note(try XCTUnwrap(found.first?.note))
            XCTAssertEqual(note.lines.map(\.text), hears == nil ? [] : ["m1 m2"], place)
            XCTAssertEqual(note.sections[.transcript]?.contains(NoteWords(language: NoteWords.appLanguage).noTranscript), hears == nil, place)
        }
    }

    /// A launch that finds a call whose engine cannot be used, and only another that its user was
    /// never told of: nothing of it is sent, and it fares as with nothing at all to transcribe with.
    /// Its note, found where its user has put it, says so where it has no line, and one they made
    /// final is left alone. What still has its audio gets its lines once its own engine is back.
    func testACallThatMayGoNowhere() async throws {
        enum Found: CaseIterable { case cut, notCut, unread, madeFinal }
        let notTranscribed = NoteWords(language: NoteWords.appLanguage).noTranscript
        for audio in [NoteAudio.attachmentsFolder, .doNotKeep] {
            for how in Found.allCases {
                let name = "\(audio) \(how)", detector = FakeDetector(), transcriber = FakeTranscriber(), never = Door()
                let mac = try Mac(root.appendingPathComponent(name), audio: audio, hears: {
                    .success(CallHearing(detector: { detector }, party: "groq", transcriber: transcriber, corrected: { $0 }))
                })
                mac.notetaker.lineWaits = Self.waits()
                if how != .unread { transcriber.behave = { _ in await never.pass(); return nil } }
                if how == .notCut || how == .unread { detector.door.shut() }
                try await mac.start(folder: mac.folder)
                talk(mac)
                let track = mac.journal.appendingPathComponent("call.pcm"), whole = try Data(contentsOf: track)
                if how == .cut || how == .madeFinal { try await until("the cuts") { try journal(mac).lines.count == 3 } }
                if how == .unread { XCTAssertEqual(truncate(track.path, 8_000), 0) }
                mac.session.stop()
                if how == .unread { detector.door.open() }
                var outcome = await mac.notetaker.outcome(of: mac.session)
                if how == .unread {
                    outcome = await ended(mac, outcome)
                    try whole.write(to: track)
                }
                XCTAssertEqual(outcome.state, .live, name)
                XCTAssertEqual(try mac.files(".pcm").count, 2, name)

                let note = try XCTUnwrap(outcome.note), renamed = note.deletingLastPathComponent().appendingPathComponent("Mine.md")
                try FileManager.default.moveItem(at: note, to: renamed)
                if how == .madeFinal { try write(renamed) { $0.replacingOccurrences(of: "status: live", with: "status: final") } }
                let before = try String(contentsOf: renamed, encoding: .utf8)

                let (found, said, notetaker) = try await launch(mac, with: ["elevenlabs"])
                XCTAssertEqual(said, [:], name)
                XCTAssertEqual(found.map(\.note), [renamed], name)
                XCTAssertEqual(found.map(\.state), [how == .madeFinal || audio == .doNotKeep ? .final : .live], name)
                XCTAssertEqual(try mac.files(".md").count, 1, name)
                let text = try String(contentsOf: renamed, encoding: .utf8), waits = how == .cut && audio != .doNotKeep
                let lines = switch how {
                case .cut: waits ? [] : [failed, failed, failed]
                case .unread: ["m1 m2", "m8 m9"]
                case .notCut, .madeFinal: [String]()
                }
                XCTAssertEqual(NoteReading(text).lines.map(\.text), lines, name)
                XCTAssertEqual(text.contains(notTranscribed), lines.isEmpty && how != .madeFinal, name)
                if how == .madeFinal { XCTAssertEqual(text, before, name) }
                XCTAssertEqual(try mac.files(".pcm").count, waits ? 2 : 0, name)
                XCTAssertEqual(notetaker.waits, waits ? [outcome.id: .engine("Groq")] : [:], name)

                let later = try await launch(mac, with: ["groq", "elevenlabs"]).said
                XCTAssertEqual(later, waits ? ["groq": Self.said] : [:], name)
                guard waits else { continue }
                let last = try String(contentsOf: renamed, encoding: .utf8)
                XCTAssertEqual(NoteReading(last).lines.map(\.text), Self.said, name)
                XCTAssertFalse(last.contains(notTranscribed), name)
                XCTAssertEqual(try mac.files(".pcm"), [], name)
            }
        }
    }

    /// Its user ends the wait of such a call: it is `final`, with every line it has not said to be
    /// missing and nothing left in the journal, though its recording stays; nobody was asked for
    /// them. A folder that is away keeps it waiting, and the next time it is done.
    func testAWaitForAnEngineIsEnded() async throws {
        let detector = detector, never = Door()
        transcriber.behave = { if $0.number > 1 { await never.pass() }; return nil }
        let mac = try Mac(root, hears: { [transcriber] in .success(CallHearing(detector: { detector }, party: "groq", transcriber: transcriber, corrected: { $0 })) })
        mac.notetaker.lineWaits = Self.waits()
        try await mac.start(folder: mac.folder)
        talk(mac)
        await until("the first line") { texts(mac) == ["m1 m2", "waiting", "waiting"] }
        let outcome = await mac.stop(), notetaker = try await launch(mac, with: ["elevenlabs"]).notetaker
        XCTAssertEqual(notetaker.waits, [outcome.id: .engine("Groq")])
        XCTAssertEqual(try mac.files(".pcm").count, 2)

        let away = mac.folder.appendingPathExtension("away")
        try FileManager.default.moveItem(at: mac.folder, to: away)
        do {
            try await notetaker.finish(outcome.id, choices: mac.choices)
            XCTFail("finished without its folder")
        } catch { XCTAssertEqual(error as? CallError, .notStopped) }
        XCTAssertEqual(notetaker.waits.count, 1)
        XCTAssertEqual(try mac.files(".pcm").count, 2)
        XCTAssertEqual(try mac.files(".md").count, 1, "no second note to wait on this Mac")
        try FileManager.default.moveItem(at: away, to: mac.folder)
        // Its user has thrown the note away, which is no reason to keep the audio for ever.
        try FileManager.default.removeItem(at: XCTUnwrap(outcome.note))

        try await notetaker.finish(outcome.id, choices: mac.choices)
        XCTAssertEqual(notetaker.waits, [:])
        let note = try mac.note(outcome.note)
        XCTAssertEqual(note.status, .final)
        XCTAssertEqual(note.lines.map(\.text), ["m1 m2", failed, failed])
        XCTAssertEqual(try mac.files(".pcm") + mac.files(".jsonl"), [])
        XCTAssertEqual(try mac.files(".m4a").count, 1)
        let later = try await launch(mac, with: ["groq"])
        XCTAssertEqual(later.said, [:])
        XCTAssertEqual(later.found, [])
    }

    /// Where what is said is sent is said as every call begins, however it was begun, and then no more;
    /// of a model on this Mac, nothing.
    func testTheStripSaysWhereACallGoes() async throws {
        let detector = detector
        for sent in ["Speech is sent to Groq.", nil] {
            let mac = try Mac(root.appendingPathComponent(sent ?? "none"), hears: { [transcriber] in
                .success(CallHearing(detector: { detector }, party: "x", sent: sent, transcriber: transcriber, corrected: { $0 }))
            })
            mac.notetaker.lineWaits = Self.waits()
            for _ in 1...2 {
                try await mac.start(folder: mac.folder)
                XCTAssertEqual(mac.session.sent, sent)
                mac.play(Int(STTTuning.callSentSeconds) - 1, [], quiet: true)
                XCTAssertEqual(mac.session.sent, sent)
                mac.play(1, [], quiet: true)
                XCTAssertNil(mac.session.sent)
                _ = await ended(mac, await mac.stop())
            }
        }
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
                let mac = try mac("\(audio) \(isCut)", audio: audio, waits: Self.gone), never = Door()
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
            let mac = try mac("\(audio)", audio: audio, waits: Self.gone)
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

// MARK: - The call in the microphone (EchoFilter.swift)

/// Voices made of noise in syllables, a loudspeaker and a room.
private struct Room {
    var random: SeededNumbers
    init(seed: UInt64) { random = SeededNumbers(seed: seed) }

    /// `seconds` of a voice: noise through one resonance, a syllable of 0.2 s after another.
    mutating func voice(_ seconds: Double, level: Float = 0.1) -> [Float] {
        var before: (Float, Float) = (0, 0), pitch: Float = 0, loud: Float = 0
        return (0..<Int(seconds * 16_000)).map { at in
            if at % 3_200 == 0 { (pitch, loud) = (Float.random(in: 0.2...1.2, using: &random), Float.random(in: 0.3...1, using: &random)) }
            let next = Float.random(in: -0.2...0.2, using: &random) + 1.8 * cos(pitch) * before.0 - 0.81 * before.1
            before = (next, before.0)
            return next * loud * level
        }
    }

    /// What a microphone hears of it: 23 ms later, with what the walls add, and a little bent, as small
    /// loudspeakers do.
    static func heard(_ sound: [Float], level: Float = 1) -> [Float] {
        let paths: [(Int, Float)] = [(368, 0.8), (412, -0.35), (560, 0.2), (799, 0.1)]
        return sound.indices.map { at in
            let sum = paths.reduce(Float(0)) { $0 + (at >= $1.0 ? sound[at - $1.0] * $1.1 : 0) }
            return level * (sum + 0.15 * sum * abs(sum))
        }
    }
}

final class EchoFilterTests: XCTestCase {

    private func windows(_ microphone: [Float], _ call: [Float]) -> (loss: [Float], isEcho: [Bool], sound: [Float]) {
        var filter = EchoFilter(), result: (loss: [Float], isEcho: [Bool], sound: [Float]) = ([], [], [])
        for from in stride(from: 0, to: microphone.count - EchoFilter.window + 1, by: EchoFilter.window) {
            let frames = from..<from + EchoFilter.window, window = filter.take(Array(microphone[frames]), call: Array(call[frames]), sounding: true)
            result.loss.append(window.loss)
            result.isEcho.append(window.isEcho)
            result.sound += window.sound
        }
        return result
    }

    private func power(_ sound: ArraySlice<Float>) -> Float { sound.reduce(0) { $0 + $1 * $1 } / Float(max(1, sound.count)) }

    /// The loudspeakers alone are known for what they are within a second, and nothing is left of them.
    func testTheCallAloneIsEcho() {
        var room = Room(seed: 1)
        let call = room.voice(8), heard = windows(Room.heard(call), call)
        XCTAssertGreaterThanOrEqual(heard.isEcho.dropFirst(4).count { $0 }, heard.isEcho.count - 6, "\(heard.loss)")
        XCTAssertLessThan(power(heard.sound[32_000...]), 0.02 * power(Room.heard(call)[32_000...]))
    }

    /// The user is never taken for the call: with headphones, while it is silent, and speaking after it.
    func testTheUserAloneIsLeftAsTheyAre() {
        var room = Room(seed: 2)
        let user = room.voice(6), other = room.voice(6), silence = [Float](repeating: 0, count: user.count)
        for (name, call) in [("headphones", other), ("a silent call", silence)] {
            let heard = windows(user, call)
            XCTAssertFalse(heard.isEcho.contains(true), name)
            XCTAssertLessThan(heard.loss.dropFirst(4).max()!, 2, name)
            let rest = zip(heard.sound.dropFirst(EchoFilter.delay), user).dropFirst(16_000).map { $0 - $1 }
            XCTAssertLessThan(power(rest[...]), 0.1 * power(user[...]), name)
        }
        let turns = windows(Room.heard(other) + user, other + silence)
        XCTAssertFalse(turns.isEcho.dropFirst(other.count / EchoFilter.window + 1).contains(true))
    }

    /// Both at once: what the user says is still there and mostly theirs.
    func testBothAtOnce() {
        var room = Room(seed: 3)
        let call = room.voice(10), echo = Room.heard(call), user = [Float](repeating: 0, count: 80_000) + room.voice(5)
        let heard = windows(zip(echo, user).map { $0 + $1 }, call), first = 80_000 / EchoFilter.window + 1
        XCTAssertLessThanOrEqual(heard.isEcho.dropFirst(first).count { $0 }, 3, "\(heard.loss)")
        let sound = heard.sound.dropFirst(EchoFilter.delay + 84_000), mine = user[84_000..<84_000 + sound.count]
        let before = power(zip(echo[84_000...], user[84_000...]).map { $0.0 }.prefix(sound.count))
        XCTAssertLessThan(power(zip(sound, mine).map { $0 - $1 }[...]), 0.5 * before, "less is left of the call than was there")
    }

    /// What is said again at the same moment is taken out of lines with the echo in them, and of no other.
    func testEchoedWordsAreTakenOut() {
        func line(_ track: CallTrack, _ start: Double, _ text: String, edited: Bool = false) -> CallLine {
            CallLine(track: track, speaker: track == .call ? 1 : CallLine.user, start: start, end: start + 3, text: text, isEdited: edited)
        }
        let theirs = line(.call, 10, "We ship on Friday, not before."), echo = line(.microphone, 10, "we ship on Friday not")
        let repeated = line(.microphone, 12, "We ship on Friday"), later = line(.microphone, 30, "we ship on Friday")
        let short = line(.microphone, 11, "On Friday?"), mixed = line(.microphone, 9, "We ship on Friday if the tests are green by then")
        let mine = line(.microphone, 11, "we ship on Friday", edited: true)
        var transcript = CallTranscript([theirs, echo, repeated, later, short, mixed, mine])
        XCTAssertEqual(transcript.dropEcho(among: []), [])
        XCTAssertEqual(transcript.dropEcho(among: [echo.id, later.id, short.id, mixed.id, mine.id]), [.lineRemoved(echo.id)])
        XCTAssertEqual(transcript.lines.count, 6)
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
