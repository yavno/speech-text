// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import SpeechTextCore

// MARK: - A call, scripted (CallSession.swift, CallKeeping.swift, Notetaker.swift)

/// A clock that moves when the script says so: host time, and the wall beside it.
final class ScriptedClock: @unchecked Sendable {
    static let began = NoteDate(text: "2026-11-25T14:02:17+02:00")!
    private let lock = NSLock()
    private var seconds: TimeInterval = 0

    var elapsed: TimeInterval { lock.withLock { seconds } }
    func advance(_ by: TimeInterval) { lock.withLock { seconds += by } }

    var clock: CallClock {
        CallClock(hostTime: { 5_000 + self.elapsed }, date: { Self.began.date.addingTimeInterval(self.elapsed) },
                  timeZone: { TimeZone(secondsFromGMT: Self.began.secondsFromGMT)! })
    }
}

/// A capture the script plays: it delivers what it is told, and at the stop what it still held.
final class ScriptedSource: CallAudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private var deliver: (@Sendable (CallAudioBuffer) -> Void)?
    private var held: [CallAudioBuffer] = []
    /// What a capture that breaks its promise still has after its stop.
    private var kept: (@Sendable (CallAudioBuffer) -> Void)?
    private(set) var stops = 0
    private(set) var stoppedOnMain: Bool?
    let refuses: Bool

    init(refuses: Bool = false) { self.refuses = refuses }

    func start(_ deliver: @escaping @Sendable (CallAudioBuffer) -> Void) throws {
        if refuses { throw CocoaError(.featureUnsupported) }
        lock.withLock { (self.deliver, kept) = (deliver, deliver) }
    }

    func stop() {
        let (deliver, held) = lock.withLock {
            stops += 1
            stoppedOnMain = Thread.isMainThread
            defer { (self.deliver, self.held) = (nil, []) }
            return (self.deliver, self.held)
        }
        for buffer in held { deliver?(buffer) }
    }

    func play(_ buffer: CallAudioBuffer) { lock.withLock { deliver }?(buffer) }
    func hold(_ buffer: CallAudioBuffer) { lock.withLock { held.append(buffer) } }
    func playLate(_ buffer: CallAudioBuffer) { lock.withLock { kept }?(buffer) }
}

/// A capture whose device takes its time to start.
private final class SlowSource: CallAudioSource, @unchecked Sendable {
    private let lock = NSCondition()
    private var asked = false, answered = false
    var isAsked: Bool { lock.withLock { asked } }

    func start(_ deliver: @escaping @Sendable (CallAudioBuffer) -> Void) throws {
        lock.lock()
        asked = true
        while !answered { lock.wait() }
        lock.unlock()
    }

    func answer() {
        lock.lock()
        answered = true
        lock.broadcast()
        lock.unlock()
    }

    func stop() {}
}

/// Which part of a scripted call it is: 0 recording, 1 pausing, 2 paused, 3 resuming, and round.
private final class Moment: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var now: Int { lock.withLock { count } }
    @discardableResult func next() -> Int { lock.withLock { count += 1; return count } }
}

/// A capture on a thread of its own, handing over numbered buffers as fast as they are taken,
/// and stopping as a real one does: once the delivery under way has returned.
private final class ThreadedSource: CallAudioSource, @unchecked Sendable {
    static let length = 160
    private let sign: Int16
    private let moment: Moment
    private let lock = NSCondition()
    private var isStopped = false
    private var isDone = false
    private var made: [(number: Int, from: Int, to: Int)] = []

    init(_ sign: Int16, _ moment: Moment) { (self.sign, self.moment) = (sign, moment) }

    var deliveries: [(number: Int, from: Int, to: Int)] { lock.withLock { made } }

    func start(_ deliver: @escaping @Sendable (CallAudioBuffer) -> Void) throws {
        let thread = Thread { [self] in
            var number = 0
            while !lock.withLock({ isStopped }), number < 30_000 {
                number += 1
                let from = moment.now
                deliver(CallAudioBuffer(hostTime: .nan, samples: Array(repeating: sign * Int16(number), count: Self.length)))
                let to = moment.now
                lock.withLock {
                    made.append((number, from, to))
                    lock.broadcast()
                }
                sched_yield()
            }
            lock.withLock {
                isDone = true
                lock.broadcast()
            }
        }
        // As a capture's is: above whoever waits for it at a stop.
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        lock.lock()
        isStopped = true
        while !isDone { lock.wait() }
        lock.unlock()
    }

    /// Returns once `count` more buffers were handed over, or the capture has ended.
    func delivers(_ count: Int) async {
        await withCheckedContinuation { waiter in
            DispatchQueue.global().async { [self] in
                lock.lock()
                let until = made.count + count
                while made.count < until, !isDone { lock.wait() }
                lock.unlock()
                waiter.resume()
            }
        }
    }
}

/// A stretch of one value, which is how a scripted track is written and read back.
struct Run: Codable, Equatable {
    var value: Int16
    var count: Int
}

/// Writes the two tracks as runs instead of AAC, so a test reads back every sample it holds.
final class FakeEncoder: CallAudioEncoder, @unchecked Sendable {
    struct File: Codable, Equatable {
        var microphone: [Run]
        var call: [Run]
        var samples: Int { microphone.reduce(0) { $0 + $1.count } }
    }

    enum Fault {
        case none, throwing, full, mono
        /// Reads back with no sound in either channel.
        case silence
        /// Reads back as so many samples longer than it is.
        case long(Int)
    }

    var fault = Fault.none
    var halfway: @Sendable () -> Void = {}
    /// Holds an encoding up, and no thread with it.
    var pause: @Sendable () async -> Void = {}
    private(set) var encodings = 0

    func encode(_ tracks: CallTracks, to url: URL) async throws {
        encodings += 1
        try Data("half a file".utf8).write(to: url)
        halfway()
        await pause()
        switch fault {
        case .throwing: throw CocoaError(.fileReadCorruptFile)
        case .full: throw POSIXError(.ENOSPC)
        default: break
        }
        func runs(_ url: URL) throws -> [Run] {
            var runs = try Self.runs(url)
            let short = tracks.samples - runs.reduce(0) { $0 + $1.count }
            if short > 0 { Self.add(Run(value: 0, count: short), to: &runs) }
            return runs
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try encoder.encode(File(microphone: runs(tracks.microphone), call: runs(tracks.call))).write(to: url)
    }

    func read(_ url: URL) async throws -> CallAudioFile {
        let held = try Self.file(url)
        var file = CallAudioFile(channels: 2, samples: held.samples, recorded: .init(valid: held.samples, priming: 0, remainder: 0), silent: [])
        for (track, runs) in [(CallTrack.microphone, held.microphone), (.call, held.call)] where runs.allSatisfy({ $0.value == 0 }) {
            file.silent.insert(track)
        }
        switch fault {
        case .long(let by): file.samples += by
        case .mono: file.channels = 1
        case .silence: file.silent = [.microphone, .call]
        default: break
        }
        return file
    }

    static func file(_ url: URL) throws -> File { try JSONDecoder().decode(File.self, from: Data(contentsOf: url)) }

    /// A track's file as runs. A block of one value is found by comparing it with itself a
    /// sample on, so that two hours are read in a moment.
    static func runs(_ url: URL) throws -> [Run] {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        var runs: [Run] = []
        data.withUnsafeBytes { bytes in
            let samples = UnsafeRawBufferPointer(rebasing: bytes[..<(bytes.count / 2 * 2)]).bindMemory(to: Int16.self)
            for from in stride(from: 0, to: samples.count, by: 1_600) {
                let block = UnsafeBufferPointer(rebasing: samples[from..<min(from + 1_600, samples.count)])
                if memcmp(block.baseAddress!, block.baseAddress! + 1, (block.count - 1) * 2) == 0 {
                    add(Run(value: block[0], count: block.count), to: &runs)
                } else {
                    for value in block { add(Run(value: value, count: 1), to: &runs) }
                }
            }
        }
        return runs
    }

    static func add(_ run: Run, to runs: inout [Run]) {
        guard run.count > 0 else { return }
        if runs.last?.value == run.value { runs[runs.count - 1].count += run.count } else { runs.append(run) }
    }
}

/// One Mac: its Application Support, its notes folder, and a notetaker whose call is played
/// from a script. Second `n` of the call sounds as `n + 1` on the microphone's track and as
/// `-(n + 1)` on the call's, so every sample says when it was captured.
@MainActor
final class Mac {
    let root: URL
    let clock = ScriptedClock()
    let encoder = FakeEncoder()
    let microphone: ScriptedSource
    let call: ScriptedSource
    let notetaker: Notetaker
    var choices: NoteChoices
    var session: CallSession!
    private var heard: [CallTrack: [Run]] = [.microphone: [], .call: []]

    var support: URL { root.appendingPathComponent("Support") }
    var folder: URL { root.appendingPathComponent("Notes") }
    var journal: URL { support.appendingPathComponent("Journals/\(session.start.id.uuidString.lowercased())") }

    init(_ root: URL, audio: NoteAudio = .attachmentsFolder, style: NoteStyle = .obsidian, microphoneRefuses: Bool = false,
         callRefuses: Bool = false, hears: @escaping @MainActor () -> Result<CallHearing, CallEngine.Lack> = { .failure(.appleRecognizer) }) throws {
        self.root = root
        microphone = ScriptedSource(refuses: microphoneRefuses)
        call = ScriptedSource(refuses: callRefuses)
        notetaker = Notetaker(support: root.appendingPathComponent("Support"), encoder: encoder, clock: clock.clock, hears: hears, hearsAgain: { _ in try? hears().get() })
        choices = NoteChoices(style: style, audio: audio)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func start(title: String? = nil, folder: URL?) async throws {
        session = try await notetaker.start(app: "Zoom", title: title, folder: folder, choices: choices, microphone: microphone, call: call)
    }

    private func buffer(_ track: CallTrack, at second: TimeInterval, _ count: Int) -> CallAudioBuffer {
        let value = Int16(Int(second + 0.001) % 30_000 + 1)
        return CallAudioBuffer(hostTime: 5_000 + second, samples: Array(repeating: track == .microphone ? value : -value, count: count))
    }

    /// Plays the call on for whole seconds. A track left out delivers nothing, and is silence
    /// in what should have been recorded, and so is one that is `quiet`, which delivers zeros;
    /// `recorded` is false while paused.
    func play(_ seconds: Int, _ tracks: Set<CallTrack> = [.microphone, .call], recorded: Bool = true, quiet: Bool = false, step: TimeInterval = 0.1) {
        let count = Int((step * Double(CallJournal.sampleRate)).rounded())
        for _ in 0..<Int((Double(seconds) / step).rounded()) {
            let at = clock.elapsed
            clock.advance(step)
            for track in CallTrack.allCases {
                var buffer = buffer(track, at: at, count)
                if !tracks.contains(track), quiet { buffer.samples = Array(repeating: 0, count: count) }
                if tracks.contains(track) || quiet { (track == .microphone ? microphone : call).play(buffer) }
                if recorded { FakeEncoder.add(Run(value: tracks.contains(track) ? buffer.samples[0] : 0, count: count), to: &heard[track]!) }
            }
        }
    }

    func stop() async -> CallOutcome {
        session.stop()
        return await notetaker.outcome(of: session)
    }

    /// What the kept file should hold: every second that was recorded, the silent ones included.
    var recorded: FakeEncoder.File { FakeEncoder.File(microphone: heard[.microphone]!, call: heard[.call]!) }

    /// The call's note once the writes asked for so far are done: they go on a queue of their
    /// own, and one caught halfway is a file that comes and goes.
    func noteWritten(_ url: URL) async throws {
        await session.notesWritten()
        XCTAssertEqual(try note(url).status, .recording)
    }

    /// The app gone without a word, and started again: another notetaker over the same disk.
    /// The journal's files were last written when the script's clock says. `hears` hears whatever it
    /// finds; who may, where that matters, is `hearsAgain`'s.
    func relaunched(hears: @escaping @MainActor () -> Result<CallHearing, CallEngine.Lack> = { .failure(.appleRecognizer) }) throws -> Notetaker {
        try relaunched { _ in try? hears().get() }
    }

    func relaunched(hearsAgain: @escaping @MainActor (String?) -> CallHearing?) throws -> Notetaker {
        try Self.stamp(root, clock.clock.date())
        return Notetaker(support: support, encoder: encoder, clock: clock.clock, hearsAgain: hearsAgain)
    }

    static func stamp(_ root: URL, _ date: Date) throws {
        // No other file is looked at: a call that is still recorded may be writing its note.
        for path in try names(root) where path.hasSuffix(".pcm") {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: root.appendingPathComponent(path).path)
        }
    }

    /// What is in a folder, at any depth, a folder with a slash at its end. Nothing is read, and what
    /// goes meanwhile is left out: a journal is removed while a test looks whether it has been. The
    /// listing itself fails on a folder that goes under it, and is then made again.
    static func names(_ root: URL) throws -> [String] {
        while true {
            do {
                return try FileManager.default.subpathsOfDirectory(atPath: root.path).compactMap { path in
                    var isDirectory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &isDirectory) else { return nil }
                    return isDirectory.boolValue ? path + "/" : path
                }
            } catch CocoaError.fileReadNoSuchFile where FileManager.default.fileExists(atPath: root.path) {}
        }
    }

    static func tree(_ root: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        for name in try names(root) {
            files[name] = name.hasSuffix("/") ? Data() : try Data(contentsOf: root.appendingPathComponent(name), options: .alwaysMapped)
        }
        return files
    }

    func files(_ suffix: String) throws -> [String] { try Self.names(root).filter { $0.hasSuffix(suffix) }.sorted() }
    func note(_ url: URL?) throws -> NoteReading { NoteReading(try String(contentsOf: XCTUnwrap(url), encoding: .utf8)) }
}

/// Copies of the disk, taken from whatever thread a step ends on.
final class Snapshots: @unchecked Sendable {
    private let lock = NSLock()
    private var taken: [(name: String, url: URL)] = []
    let disk: URL
    let store: URL

    init(disk: URL, store: URL) throws {
        (self.disk, self.store) = (disk, store)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    }

    func take(_ name: String) {
        lock.withLock {
            let url = store.appendingPathComponent("\(taken.count)")
            // A file written whole is there under another name for a moment, and may go while it is
            // copied: then the disk is copied again.
            for left in (0..<50).reversed() {
                do {
                    try FileManager.default.copyItem(at: disk, to: url)
                    break
                } catch {
                    if left == 0 { XCTFail("\(error)") }
                    try? FileManager.default.removeItem(at: url)
                }
            }
            taken.append((name, url))
        }
    }

    var all: [(name: String, url: URL)] { lock.withLock { taken } }

    /// Puts the disk back as it was, at its own path, since a journal names whole paths.
    func restore(_ url: URL) throws {
        try FileManager.default.removeItem(at: disk)
        try FileManager.default.copyItem(at: url, to: disk)
    }
}

/// Every flush of a file failing as a bad disk's does, until `restore`: Foundation's own method,
/// since a journal found at launch is opened by the code under test, out of a test's reach.
private final class FailingFlushes {
    private let flush: Method
    private let foundations: IMP

    init(a file: URL) throws {
        let handle = try FileHandle(forReadingFrom: file)
        flush = try XCTUnwrap(class_getInstanceMethod(object_getClass(handle), #selector(FileHandle.synchronize)))
        let fails: @convention(block) (AnyObject, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool = { _, error in
            error?.pointee = POSIXError(.EIO) as NSError
            return false
        }
        foundations = method_setImplementation(flush, imp_implementationWithBlock(fails))
    }

    func restore() { imp_removeBlock(method_setImplementation(flush, foundations)) }
}

/// True the first time it is asked.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var isDone = false
    func isFirst() -> Bool {
        lock.withLock {
            defer { isDone = true }
            return !isDone
        }
    }
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var made = 0
    func add() { lock.withLock { made += 1 } }
    var count: Int { lock.withLock { made } }
}

/// Whether this is the one time, of many, that was asked for.
private final class Nth: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Int
    init(_ number: Int) { left = number }
    func isIt() -> Bool { lock.withLock { left -= 1; return left == 0 } }
}

private final class Turns: @unchecked Sendable {
    private let lock = NSLock()
    private var turns = 0
    var count: Int { lock.withLock { turns } }
    func add() { lock.withLock { turns += 1 } }
}

@MainActor
func temporaryRoot() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("CallSessionTests-\(UUID().uuidString)").resolvingSymlinksInPath()
}

// MARK: - While it runs, and an ordinary stop

@MainActor
final class CallSessionTests: XCTestCase {

    private var root: URL!
    private let note = "Notes/2026/11/2026-11-25 14.02 Zoom.md"
    private let audio = "Notes/2026/11/attachments/2026-11-25 14.02 Zoom.m4a"

    override func setUp() async throws { root = temporaryRoot() }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// The stage's mark, with fakes: two hours, the call's track gone for ten minutes halfway.
    func testTwoHoursWithATrackGoneHalfwayLoseNothing() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: mac.folder)
        mac.play(3_600, step: 0.5)
        mac.play(600, [.microphone], step: 0.5)
        mac.play(3_000, step: 0.5)
        XCTAssertEqual(mac.session.recorded, 7_200, accuracy: 0.001)
        let outcome = await mac.stop()

        XCTAssertEqual(outcome.state, .final)
        XCTAssertNil(outcome.trouble)
        XCTAssertFalse(outcome.waits)
        XCTAssertEqual(outcome.note, root.appendingPathComponent(note))
        XCTAssertEqual(outcome.audio, root.appendingPathComponent(audio))
        let file = try FakeEncoder.file(root.appendingPathComponent(audio))
        XCTAssertEqual(file.samples, 7_200 * CallJournal.sampleRate)
        XCTAssertEqual(file, mac.recorded)
        XCTAssertEqual(try mac.files(".pcm") + mac.files(".jsonl"), [], "the journal goes with the final note")
        let text = try String(contentsOf: XCTUnwrap(outcome.note), encoding: .utf8)
        XCTAssertEqual(text, """
            ---
            schema: 1
            id: \(outcome.id.uuidString.lowercased())
            type: call
            app: Zoom
            started: 2026-11-25T14:02:17+02:00
            ended: 2026-11-25T16:02:17+02:00
            audio: "[[2026-11-25 14.02 Zoom.m4a]]"
            status: final
            tags: [call]
            ---

            ## Summary
            <!-- speechtext:summary -->
            <!-- /speechtext:summary -->

            ## Action items
            <!-- speechtext:action-items -->
            <!-- /speechtext:action-items -->

            ## Questions
            <!-- speechtext:questions -->
            <!-- /speechtext:questions -->

            ## Transcript
            <!-- speechtext:transcript -->

            ![[2026-11-25 14.02 Zoom.m4a]]

            (not transcribed)

            <!-- /speechtext:transcript -->

            """)
    }

    /// Each *Audio* choice at an ordinary stop: where the file is, how the note names it, and
    /// what is left of the journal.
    func testEachAudioChoiceAtAStop() async throws {
        for choice in NoteAudio.allCases {
            let mac = try Mac(root.appendingPathComponent(choice.rawValue), audio: choice)
            try await mac.start(folder: mac.folder)
            mac.play(5)
            let outcome = await mac.stop()
            let note = try mac.note(outcome.note)
            XCTAssertEqual(note.frontMatter.text("ended"), "2026-11-25T14:02:22+02:00")
            XCTAssertEqual(try mac.files(".pcm"), [])
            switch choice {
            case .besideNote, .attachmentsFolder:
                XCTAssertEqual(outcome.state, .final)
                XCTAssertEqual(try mac.files(".m4a"), [choice == .besideNote ? "Notes/2026/11/2026-11-25 14.02 Zoom.m4a" : audio])
                XCTAssertEqual(note.note?.audio, "[[2026-11-25 14.02 Zoom.m4a]]")
                XCTAssertEqual(try mac.files(".jsonl"), [])
            case .deleteWhenFinal:
                XCTAssertEqual(outcome.state, .live)
                XCTAssertEqual(note.status, .live)
                XCTAssertNil(note.note?.audio)
                XCTAssertEqual(outcome.audio, mac.journal.appendingPathComponent("audio.m4a"))
                XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
                try await mac.notetaker.finish(outcome.id, choices: mac.choices)
                XCTAssertEqual(try mac.note(outcome.note).status, .final)
                XCTAssertEqual(try mac.files(".m4a") + mac.files(".jsonl"), [])
            case .doNotKeep:
                XCTAssertEqual(outcome.state, .final)
                XCTAssertNil(outcome.audio)
                XCTAssertNil(note.note?.audio)
                XCTAssertEqual(mac.encoder.encodings, 0)
                XCTAssertEqual(try mac.files(".m4a") + mac.files(".jsonl"), [])
            }
        }
    }

    /// A pause is cut out of both tracks, and a stop while paused ends where the pause began.
    func testPauseResumeAndAStopWhilePaused() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: mac.folder)
        XCTAssertEqual(mac.session.phase, .recording)
        mac.play(4)
        mac.session.pause()
        mac.session.pause()
        XCTAssertEqual(mac.session.phase, .paused)
        XCTAssertTrue(mac.notetaker.isRecording)
        mac.play(30, recorded: false)
        XCTAssertEqual(mac.session.recorded, 4, accuracy: 0.001)
        mac.session.resume()
        mac.session.resume()
        mac.play(3)
        mac.session.pause()
        mac.play(10, recorded: false)
        let outcome = await mac.stop()
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
        XCTAssertEqual(mac.recorded.samples, 7 * CallJournal.sampleRate)
        XCTAssertEqual(try mac.note(outcome.note).frontMatter.text("ended"), "2026-11-25T14:03:04+02:00")
        mac.session.resume()
        XCTAssertEqual(mac.session.phase, .ended)
    }

    /// What a capture still holds at the stop is in the recording, and a second stop, or two at
    /// once, is the same stop.
    func testTheStopTakesWhatTheCapturesHold() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: mac.folder)
        mac.play(1)
        mac.clock.advance(0.5)
        for (source, value) in [(mac.microphone, Int16(2)), (mac.call, -2)] {
            source.hold(CallAudioBuffer(hostTime: 5_001, samples: Array(repeating: value, count: 8_000)))
        }
        let session = mac.session!
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    session.stop()
                    XCTAssertEqual(session.phase, .ended, "no stop returns before the journal is closed")
                }
            }
        }
        let outcome = await mac.notetaker.outcome(of: session)
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)),
                       FakeEncoder.File(microphone: [Run(value: 1, count: 16_000), Run(value: 2, count: 8_000)],
                                        call: [Run(value: -1, count: 16_000), Run(value: -2, count: 8_000)]))
        XCTAssertEqual([mac.microphone.stops, mac.call.stops], [1, 1])
        XCTAssertEqual(mac.encoder.encodings, 1)
    }

    /// Sleep and a quit: the stop returns with the journal closed, whole and evened, before
    /// anything is encoded, so a process that ends there has lost nothing.
    func testAStopClosesTheJournalBeforeAnythingElse() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: mac.folder)
        mac.play(2)
        mac.play(1, [.call])
        mac.session.stop()
        // Nothing of the main actor's has run since: the saving has not begun.
        let replay = try CallJournal.replay(directory: mac.journal)
        XCTAssertNotNil(replay.ended)
        XCTAssertEqual(replay.stop, .none)
        XCTAssertEqual(replay.samples, [.microphone: 48_000, .call: 48_000])
        XCTAssertFalse(mac.notetaker.isRecording)
        _ = await mac.notetaker.outcome(of: mac.session)
    }

    func testASecondCallIsNotStartedWhileOneIsRecorded() async throws {
        let mac = try Mac(root)
        XCTAssertFalse(mac.notetaker.isRecording)
        try await mac.start(folder: mac.folder)
        let first = mac.session!
        await first.notesWritten()
        let before = try mac.files("/").filter { $0.hasPrefix("Support/Journals/") }
        do {
            _ = try await mac.notetaker.start(app: "Meet", folder: mac.folder, choices: mac.choices, microphone: ScriptedSource(), call: ScriptedSource())
            XCTFail("a second call started")
        } catch { XCTAssertEqual(error as? CallStartError, .recording) }
        XCTAssertEqual(try mac.files("/").filter { $0.hasPrefix("Support/Journals/") }, before)
        XCTAssertTrue(mac.notetaker.call === first)
        mac.play(2)
        let one = await mac.stop()
        XCTAssertFalse(mac.notetaker.isRecording)
        XCTAssertNil(mac.notetaker.call)

        // The next, in the same minute, keeps a note and a file of its own.
        let (microphone, call) = (ScriptedSource(), ScriptedSource())
        let second = try await mac.notetaker.start(app: "Zoom", folder: mac.folder, choices: mac.choices, microphone: microphone, call: call)
        microphone.play(CallAudioBuffer(hostTime: .nan, samples: Array(repeating: 9, count: 16_000)))
        second.stop()
        let two = await mac.notetaker.outcome(of: second)
        XCTAssertEqual(two.note?.lastPathComponent, "2026-11-25 14.02 Zoom 2.md")
        XCTAssertEqual(two.audio?.lastPathComponent, "2026-11-25 14.02 Zoom 2.m4a")
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(one.audio)), mac.recorded)
    }

    /// A call's track that cannot start, or that gives only zeros as a tap without its
    /// permission does, leaves a whole recording of the microphone, and the note says so.
    func testACallTrackThatGivesNothing() async throws {
        for (index, refuses) in [true, false].enumerated() {
            let mac = try Mac(root.appendingPathComponent("\(index)"), callRefuses: refuses)
            try await mac.start(folder: mac.folder)
            XCTAssertEqual(mac.session.missing, refuses ? [.call] : [])
            for second in 0..<3 {
                mac.play(1, [.microphone])
                mac.call.play(CallAudioBuffer(hostTime: 5_000 + Double(second), samples: Array(repeating: 0, count: 16_000)))
            }
            let outcome = await mac.stop()
            XCTAssertEqual(try mac.note(outcome.note).frontMatter.list("tracks"), ["microphone"])
            XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
            XCTAssertEqual(mac.recorded.call, [Run(value: 0, count: 48_000)])
        }
    }

    func testWithNeitherTrackNothingStartsAndNothingIsLeft() async throws {
        let mac = try Mac(root, microphoneRefuses: true, callRefuses: true)
        do {
            try await mac.start(folder: mac.folder)
            XCTFail("a call started")
        } catch { XCTAssertEqual(error as? CallStartError, .nothingToRecord) }
        XCTAssertFalse(mac.notetaker.isRecording)
        XCTAssertEqual(try Mac.tree(root).filter { !$0.key.hasSuffix("/") }, [:])
        XCTAssertEqual(try mac.files("/"), ["Notes/", "Support/", "Support/Journals/"])
    }

    /// A call stopped as it began has no sound to keep, and is a note all the same.
    func testACallOfNoLength() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: mac.folder)
        let outcome = await mac.stop()
        XCTAssertEqual(outcome.state, .final)
        XCTAssertNil(outcome.audio)
        XCTAssertEqual(mac.encoder.encodings, 0)
        XCTAssertEqual(try mac.note(outcome.note).status, .final)
        XCTAssertEqual(try mac.files(".jsonl"), [])
    }

    /// What the user writes around the app's sections while the call runs is there at its end.
    func testTheUsersOwnTextSurvivesEveryWrite() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: mac.folder)
        let url = root.appendingPathComponent(note)
        try await mac.noteWritten(url)
        var text = try String(contentsOf: url, encoding: .utf8)
        text = text.replacingOccurrences(of: "tags: [call]", with: "tags: [call]\nproject: Apollo") + "\nMine, below.\n"
        try Data(text.utf8).write(to: url)
        mac.play(2)
        mac.session.pause()
        let outcome = await mac.stop()
        let after = try String(contentsOf: XCTUnwrap(outcome.note), encoding: .utf8)
        XCTAssertTrue(after.contains("project: Apollo\n"))
        XCTAssertTrue(after.hasSuffix("\nMine, below.\n"))
        XCTAssertEqual(NoteReading(after).status, .final)
    }

    // MARK: A full disk

    /// A disk that fills up under a track: the recording stops by itself, says why, and what
    /// was written until then is kept, both tracks at one length.
    func testAFullDiskOnATrackStopsWithWhatThereIs() async throws {
        let mac = try Mac(root)
        let clock = mac.clock
        mac.notetaker.journalWrite = { handle, data in
            // Half of the write fits, as it does on a real disk, and a moment later there is
            // room again: what comes after the failure is not placed against a timeline that is
            // ahead of the file.
            if (3.05...3.15).contains(clock.elapsed), data.count == 3_200, data.first != 0 {
                try handle.write(contentsOf: data.prefix(1_601))
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try handle.write(contentsOf: data)
        }
        try await mac.start(folder: mac.folder)
        mac.play(3)
        mac.play(2, recorded: false)
        let outcome = await mac.notetaker.outcome(of: mac.session)
        XCTAssertEqual(mac.session.phase, .ended)
        XCTAssertEqual(mac.session.trouble, .diskFull)
        XCTAssertEqual(mac.session.ending, .trouble(.diskFull))
        XCTAssertEqual(outcome.trouble, .diskFull)
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual([mac.microphone.stops, mac.call.stops], [1, 1])
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
    }

    /// The failed track is the shorter one; the other's last buffers are not dropped for it.
    func testAFullDiskOnOneTrackKeepsTheOther() async throws {
        let mac = try Mac(root)
        mac.notetaker.journalWrite = { handle, data in
            if data.count == 4 { throw POSIXError(.ENOSPC) }
            try handle.write(contentsOf: data)
        }
        try await mac.start(folder: mac.folder)
        mac.play(1, [.microphone])
        mac.call.play(CallAudioBuffer(hostTime: .nan, samples: [7, 7]))
        let outcome = await mac.notetaker.outcome(of: mac.session)
        XCTAssertEqual(outcome.trouble, .diskFull)
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
        XCTAssertEqual(mac.recorded.call, [Run(value: 0, count: 16_000)])
    }

    /// The disk is full when the end is recorded: the audio is kept, and the note's end is read
    /// off the journal's files.
    func testAFullDiskOnARecord() async throws {
        let mac = try Mac(root)
        mac.notetaker.journalWrite = { handle, data in
            if data.starts(with: Data("{\"at\"".utf8)) { throw CocoaError(.fileWriteOutOfSpace) }
            try handle.write(contentsOf: data)
        }
        try await mac.start(folder: mac.folder)
        mac.play(3)
        let outcome = await mac.stop()
        XCTAssertEqual(outcome.trouble, .diskFull)
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
        XCTAssertNotNil(try mac.note(outcome.note).note?.ended)
    }

    // MARK: The encoder

    /// Nothing the journal holds is deleted on the strength of a file that failed its check, at
    /// the stop or at a recovery; once the encoder works the call is saved, in one file.
    func testAFileThatFailsItsCheckCostsNothing() async throws {
        let faults: [(FakeEncoder.Fault, CallTrouble)] = [(.throwing, .encoderFailed), (.full, .diskFull), (.mono, .wrongFile),
                                                          (.long(1), .wrongFile), (.long(-1), .wrongFile), (.long(-1 << 40), .wrongFile)]
        for (index, (fault, trouble)) in faults.enumerated() {
            let mac = try Mac(root.appendingPathComponent("\(index)"))
            mac.encoder.fault = fault
            try await mac.start(folder: mac.folder)
            mac.play(3)
            let outcome = await mac.stop()
            XCTAssertEqual(outcome.state, .unsaved(trouble))
            XCTAssertNil(outcome.audio)
            XCTAssertEqual(try mac.note(outcome.note).status, .live)
            XCTAssertNil(try mac.note(outcome.note).note?.audio, "the note names no file that is not there")
            XCTAssertEqual(try mac.files(".m4a"), [])
            XCTAssertEqual(try CallJournal.replay(directory: mac.journal).samples, [.microphone: 48_000, .call: 48_000])
            XCTAssertEqual(try CallJournal.replay(directory: mac.journal).stop, .none)

            let again = try mac.relaunched()
            let before = try Mac.tree(mac.root)
            let failed = await again.recover(choices: mac.choices)
            XCTAssertEqual(failed.map(\.state), [.unsaved(trouble)])
            XCTAssertEqual(try Mac.tree(mac.root), before)

            mac.encoder.fault = .none
            let saved = await again.recover(choices: mac.choices)
            XCTAssertEqual(saved.map(\.state), [.live])
            XCTAssertEqual(try mac.files(".m4a"), [audio])
            XCTAssertEqual(try mac.files(".pcm"), [])
            XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(saved.first?.audio)), mac.recorded)
        }
    }

    /// A file of the right length with no sound in it is refused for a journal that was heard,
    /// on either track, and taken for one that was silent or barely more.
    func testASilentFileIsRefusedForAJournalThatWasHeard() async throws {
        for (index, (microphone, call, isTaken)) in [(CallKeeping.audible, Int16(0), false), (0, -CallKeeping.audible, false),
                                                             (CallKeeping.audible - 1, 1 - CallKeeping.audible, true), (0, 0, true)].enumerated() {
            let mac = try Mac(root.appendingPathComponent("\(index)"))
            mac.encoder.fault = .silence
            try await mac.start(folder: mac.folder)
            for (source, value) in [(mac.microphone, microphone), (mac.call, call)] {
                source.play(CallAudioBuffer(hostTime: .nan, samples: Array(repeating: 0, count: 8_000) + [value]))
            }
            let outcome = await mac.stop()
            XCTAssertEqual(outcome.state, isTaken ? .final : .unsaved(.wrongFile), "\(index)")
            XCTAssertEqual(try mac.files(".pcm").count, isTaken ? 0 : 2)
        }
    }

    /// The stop a menu asks for: the captures and the disk are waited for on another thread, it
    /// returns with the journal closed, and it ends a call that is only starting too.
    func testAStopAskedOnTheMainThreadIsMadeOnAnother() async throws {
        let mac = try Mac(root)
        await mac.notetaker.stop()
        let start = Task { try await mac.start(folder: mac.folder) }
        while !mac.notetaker.isRecording { await Task.yield() }
        XCTAssertNil(mac.notetaker.call, "still starting")
        await mac.notetaker.stop()
        try await start.value
        guard mac.session.phase == .ended else { return XCTFail("still recording") }
        XCTAssertFalse(mac.notetaker.isRecording)
        XCTAssertEqual([mac.microphone, mac.call].map(\.stoppedOnMain), [false, false])
        let outcome = await mac.notetaker.outcome(of: mac.session)
        XCTAssertEqual(outcome.state, .final)
    }

    /// A Mac about to sleep: when the notetaker has answered, the journal of a call that was only
    /// starting is closed and says when it ended, though the thread that asks is the one the
    /// start has to come back to. A start that hangs past the limit ends its call by itself.
    func testSleepEndsACallThatIsOnlyStarting() async throws {
        for hangs in [false, true] {
            let mac = try Mac(root.appendingPathComponent("\(hangs)"))
            let device = SlowSource()
            let start = Task { try await mac.notetaker.start(app: "Zoom", folder: mac.folder, choices: mac.choices, microphone: device, call: mac.call) }
            while !device.isAsked { try await Task.sleep(for: .milliseconds(2)) }
            XCTAssertNil(mac.notetaker.call)
            if !hangs { DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { device.answer() } }
            mac.notetaker.stopBeforeSleep(limit: hangs ? 0.05 : 60)

            let journals = mac.support.appendingPathComponent("Journals")
            let id = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: journals.path).first)
            let replay = try CallJournal.replay(directory: journals.appendingPathComponent(id))
            XCTAssertEqual(replay.ended == nil, hangs)
            device.answer()
            let session = try await start.value
            guard session.phase == .ended else { return XCTFail("recording on, hangs: \(hangs)") }
            XCTAssertFalse(mac.notetaker.isRecording)
            XCTAssertEqual(session.ending, .sleep)
            let outcome = await mac.notetaker.outcome(of: session)
            XCTAssertEqual(outcome.state, .final)
        }
        let mac = try Mac(root.appendingPathComponent("recording"))
        mac.notetaker.stopBeforeSleep()
        try await mac.start(folder: mac.folder)
        XCTAssertNil(mac.session.ending)
        mac.notetaker.stopBeforeSleep()
        XCTAssertEqual(mac.session.phase, .ended)
        mac.session.stop()
        XCTAssertEqual(mac.session.ending, .sleep, "a stop after the end is not who ended it")
    }

    /// A disk that fails once the user's own stop is being made did not end the recording.
    func testAStopTheUserAskedForIsTheirs() async throws {
        let mac = try Mac(root), clock = mac.clock
        mac.notetaker.journalWrite = { handle, data in
            if clock.elapsed > 1.5 { throw CocoaError(.fileWriteOutOfSpace) }
            try handle.write(contentsOf: data)
        }
        try await mac.start(folder: mac.folder)
        mac.play(1)
        clock.advance(1)
        _ = await mac.stop()
        XCTAssertEqual(mac.session.trouble, .diskFull)
        XCTAssertEqual(mac.session.ending, .asked)
    }

    /// A capture that still delivers once it has been stopped writes nothing and spoils nothing:
    /// the recording has its length, and has no trouble.
    func testABufferAfterTheEndIsNotWritten() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: mac.folder)
        mac.play(1)
        mac.session.stop()
        for source in [mac.microphone, mac.call] { source.playLate(CallAudioBuffer(hostTime: .nan, samples: [1, 2, 3])) }
        XCTAssertNil(mac.session.trouble)
        XCTAssertEqual(try CallJournal.replay(directory: mac.journal).samples, [.microphone: 16_000, .call: 16_000])
        let outcome = await mac.notetaker.outcome(of: mac.session)
        XCTAssertNil(outcome.trouble)
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
    }

    /// The journal cannot be flushed at the stop: the session says so, and the call is saved all
    /// the same, since what was written is there to read.
    func testAJournalThatCannotBeFlushedSaysSo() async throws {
        let mac = try Mac(root)
        let restored = DispatchSemaphore(value: 0)
        mac.notetaker.reached = { if $0 == .noteWritten { restored.wait() } }
        try await mac.start(folder: mac.folder)
        mac.play(1)
        let disk = try FailingFlushes(a: CallJournal.recordsURL(in: mac.journal))
        mac.session.stop()
        disk.restore()
        restored.signal()
        XCTAssertEqual(mac.session.trouble, .writeFailed)
        let outcome = await mac.notetaker.outcome(of: mac.session)
        XCTAssertEqual(outcome.trouble, .writeFailed)
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
    }

    /// A call's outcome can be asked for as long as the call is held, however often.
    func testAnOutcomeLastsAsLongAsItsCall() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: mac.folder)
        mac.play(1)
        let outcome = await mac.stop()
        let again = await mac.notetaker.outcome(of: mac.session)
        XCTAssertEqual(again, outcome)
        weak let session = mac.session
        mac.session = nil
        // The task that saved the call lets go of it as it ends, a moment after its answer.
        for _ in 0..<200 where session != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(session, "nothing holds a call that is over")
    }

    /// A write that hangs on the disk holds up no one who only asks: a quit has its answer.
    func testAskingWaitsForNoWrite() async throws {
        let mac = try Mac(root)
        let (entered, release) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        mac.notetaker.journalWrite = { handle, data in
            if data.count == 14, data.first == 5 {
                entered.signal()
                release.wait()
            }
            try handle.write(contentsOf: data)
        }
        try await mac.start(folder: mac.folder)
        mac.play(1)
        let microphone = mac.microphone
        DispatchQueue.global().async { microphone.play(CallAudioBuffer(hostTime: .nan, samples: Array(repeating: 5, count: 7))) }
        let isHeld = await withCheckedContinuation { answer in
            DispatchQueue.global().async { answer.resume(returning: entered.wait(timeout: .now() + 10) == .success) }
        }
        XCTAssertTrue(isHeld)
        // Were these to wait for the write, it would be let go only by this, and late.
        let gaveUp = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { if gaveUp.wait(timeout: .now() + 5) == .timedOut { release.signal() } }
        let asked = ContinuousClock.now
        XCTAssertTrue(mac.notetaker.isRecording)
        XCTAssertEqual(mac.session.phase, .recording)
        XCTAssertEqual(mac.session.recorded, 1, accuracy: 0.001)
        XCTAssertNil(mac.session.trouble)
        XCTAssertEqual(mac.session.missing, [])
        XCTAssertLessThan(ContinuousClock.now - asked, .seconds(4))
        gaveUp.signal()
        release.signal()
        let outcome = await mac.stop()
        XCTAssertEqual(outcome.state, .final)
    }

    /// Captures on threads of their own, as real ones are, beside a main thread that pauses,
    /// resumes and stops, and then with a disk that fails under one of them. Judged from the
    /// file by what the order of things allows, not by timing: buffers whole, in order and once;
    /// each one handed over wholly while recording there, each wholly inside a pause not; both
    /// tracks one length.
    func testCapturesOnThreadsOfTheirOwn() async throws {
        for fails in [false, true] {
            let mac = try Mac(root.appendingPathComponent("\(fails)"))
            let moment = Moment(), failed = Moment()
            let (microphone, call) = (ThreadedSource(1, moment), ThreadedSource(-1, moment))
            if fails {
                mac.notetaker.journalWrite = { handle, data in
                    // The call track's first buffer from 150 on that is written, half of it: 150
                    // itself may fall into the pause.
                    if data.count == ThreadedSource.length * 2, data.withUnsafeBytes({ $0.loadUnaligned(as: Int16.self) }) <= -150 {
                        try handle.write(contentsOf: data.prefix(data.count / 2 + 1))
                        // Whatever is handed over from here on comes after the failure.
                        let at = moment.next()
                        while failed.now < at { failed.next() }
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    try handle.write(contentsOf: data)
                }
            }
            let session = try await mac.notetaker.start(app: "Zoom", folder: mac.folder, choices: mac.choices, microphone: microphone, call: call)
            for _ in 0..<(fails ? 1 : 4) {
                for source in [microphone, call] { await source.delivers(20) }
                moment.next()
                session.pause()
                moment.next()
                for source in [microphone, call] { await source.delivers(20) }
                moment.next()
                session.resume()
                moment.next()
            }
            for source in [microphone, call] where !fails { await source.delivers(20) }
            moment.next()
            if !fails { session.stop() }
            let outcome = await mac.notetaker.outcome(of: session)
            XCTAssertEqual(outcome.state, .final)
            XCTAssertEqual(outcome.trouble, fails ? .diskFull : nil)

            let file = try FakeEncoder.file(XCTUnwrap(outcome.audio))
            XCTAssertEqual(file.samples, file.call.reduce(0) { $0 + $1.count })
            for (source, runs) in [(microphone, file.microphone), (call, file.call)] {
                let written = (runs.last?.value == 0 ? Array(runs.dropLast()) : runs)
                XCTAssertTrue(written.allSatisfy { $0.count == ThreadedSource.length }, "a buffer cut or doubled")
                let numbers = written.map { abs(Int($0.value)) }
                XCTAssertEqual(numbers, numbers.sorted())
                XCTAssertFalse(numbers.contains(0), "silence inside a track")
                let there = Set(numbers)
                XCTAssertEqual(there.count, numbers.count)
                for delivery in source.deliveries where delivery.from == delivery.to {
                    switch delivery.from % 4 {
                    case 0 where !fails: XCTAssertTrue(there.contains(delivery.number), "buffer \(delivery.number) lost")
                    case 2: XCTAssertFalse(there.contains(delivery.number), "buffer \(delivery.number) written in a pause")
                    default: break
                    }
                }
            }
            if fails {
                XCTAssertFalse(file.call.contains { $0.value <= -150 }, "written on after the failure")
                let late = microphone.deliveries.filter { $0.from >= failed.now }.map(\.number)
                XCTAssertTrue(Set(late).isDisjoint(with: file.microphone.map { Int($0.value) }), "the other track written on after it")
            }
        }
    }
}

// MARK: - After a crash

@MainActor
final class CallRecoveryTests: XCTestCase {

    private var root: URL!

    override func setUp() async throws { root = temporaryRoot() }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// The app killed at every point of a call's life — recording, paused, in the middle of the
    /// encoder's file, and between each two steps of the stop — under every *Audio* choice, with
    /// and without a folder: the next launch loses nothing, leaves one file, and gives the note
    /// the state the spec gives it; a launch after that changes nothing. The setting changed in
    /// between does not reach back.
    func testKilledAtEveryPoint() async throws {
        var points = 0
        for choice in NoteAudio.allCases {
            for hasFolder in [true, false] {
                let place = root.appendingPathComponent("\(choice.rawValue) \(hasFolder)")
                let mac = try Mac(place.appendingPathComponent("disk"), audio: choice)
                let snapshots = try Snapshots(disk: mac.root, store: place.appendingPathComponent("snapshots"))
                mac.notetaker.reached = { snapshots.take("\($0)") }
                mac.encoder.halfway = { snapshots.take("half encoded") }
                try await mac.start(folder: hasFolder ? mac.folder : nil)
                let id = mac.session.start.id
                let noteURL = hasFolder ? mac.folder.appendingPathComponent("2026/11/2026-11-25 14.02 Zoom.md")
                    : mac.support.appendingPathComponent("Waiting/\(id.uuidString.lowercased())/2026-11-25 14.02 Zoom.md")
                try await mac.noteWritten(noteURL)
                mac.play(2)
                snapshots.take("recording")
                let partial = mac.recorded
                try Mac.stamp(snapshots.all[0].url, mac.clock.clock.date())
                mac.session.pause()
                mac.play(5, recorded: false)
                mac.session.resume()
                mac.play(2, [.microphone])
                let outcome = await mac.stop()
                let whole = mac.recorded
                snapshots.take("done")
                XCTAssertEqual(outcome.note, noteURL)

                for (name, url) in snapshots.all {
                    points += 1
                    let point = "\(choice) folder=\(hasFolder) \(name)"
                    try snapshots.restore(url)
                    let encodings = mac.encoder.encodings
                    let hadStop = try mac.files(".jsonl").contains { path in
                        try CallJournal.replay(directory: mac.root.appendingPathComponent(path).deletingLastPathComponent()).stop != .none
                    }
                    let hadJournal = try !mac.files(".jsonl").isEmpty
                    let hadFile = try !mac.files("encoded.m4a").isEmpty
                    let wasFinal = try mac.note(noteURL).status == .final
                    mac.encoder.halfway = {}
                    var changed = mac.choices
                    changed.audio = choice == .doNotKeep ? .besideNote : .doNotKeep
                    changed.fileNamePattern = "{title}"
                    changed.layout = .oneFolder
                    let found = await Notetaker(support: mac.support, encoder: mac.encoder, clock: mac.clock.clock).recover(choices: changed)

                    XCTAssertEqual(found.count, hadJournal ? 1 : 0, point)
                    let note = try mac.note(noteURL)
                    XCTAssertEqual(note.id, id, point)
                    XCTAssertEqual(note.status, choice == .doNotKeep || wasFinal ? .final : .live, point)
                    XCTAssertEqual(note.frontMatter.text("ended"), name == "recording" ? "2026-11-25T14:02:19+02:00" : "2026-11-25T14:02:26+02:00", point)
                    XCTAssertEqual(try mac.files(".md").count, 1, point)
                    XCTAssertEqual(try mac.files(".pcm") + mac.files(".partial") + mac.files("encoded.m4a") + mac.files("encoding.m4a"), [], point)
                    let audio = try mac.files(".m4a")
                    let encodes = choice != .doNotKeep && hadJournal && !hadStop && !hadFile
                    XCTAssertEqual(mac.encoder.encodings - encodings, encodes ? 1 : 0, point)
                    if choice == .doNotKeep {
                        XCTAssertEqual(audio, [], point)
                    } else {
                        XCTAssertEqual(audio.count, 1, point)
                        XCTAssertEqual(try FakeEncoder.file(mac.root.appendingPathComponent(XCTUnwrap(audio.first))),
                                       name == "recording" ? partial : whole, point)
                        XCTAssertEqual(note.note?.audio, choice == .deleteWhenFinal ? nil : "[[2026-11-25 14.02 Zoom.m4a]]", point)
                    }
                    XCTAssertEqual(try mac.files(".jsonl").isEmpty, note.status == .final, point)

                    let after = try Mac.tree(mac.root)
                    let second = await Notetaker(support: mac.support, encoder: mac.encoder, clock: mac.clock.clock).recover(choices: changed)
                    XCTAssertEqual(second.map(\.state), note.status == .final ? [] : [.live], point)
                    XCTAssertEqual(try Mac.tree(mac.root), after, point)
                }
            }
        }
        XCTAssertGreaterThan(points, 60)
    }

    /// A journal as a crash of the Mac leaves it: one track ahead of the other and cut in the
    /// middle of a sample, a record torn. Its lines are read back into the note, with the names,
    /// the languages and the headings they ask for.
    func testATornJournalWithLines() async throws {
        let mac = try Mac(root, audio: .besideNote, style: .markdown)
        let id = UUID(), directory = mac.support.appendingPathComponent("Journals/\(id.uuidString.lowercased())")
        let writer = try CallJournalWriter(directory: directory, start: CallJournalStart(
            id: id, started: ScriptedClock.began, app: "Zoom", audio: .besideNote, folder: mac.folder, note: "a/Call.md"))
        try Array(repeating: Int16(5), count: 32_000).withUnsafeBufferPointer { try writer.append($0, to: .microphone) }
        try Array(repeating: Int16(6), count: 16_000).withUnsafeBufferPointer { try writer.append($0, to: .call) }
        for (index, (track, text, language)) in [(CallTrack.call, "Привіт", "uk"), (.microphone, "Вітаю", "uk"), (.call, "Hi", "en")].enumerated() {
            try writer.record(.line(CallLine(track: track, speaker: track == .microphone ? 0 : 1, start: Double(index), end: Double(index) + 1,
                                             text: text, language: language)))
        }
        try writer.record(.speakerNamed(1, "Oksana"))
        writer.close()
        for (name, tail) in [("call.pcm", Data([1])), ("journal.jsonl", Data("{\"kind\":\"li".utf8))] {
            let handle = try FileHandle(forWritingTo: directory.appendingPathComponent(name))
            try handle.seekToEnd()
            try handle.write(contentsOf: tail)
            try handle.close()
        }
        mac.clock.advance(60)
        let found = await (try mac.relaunched()).recover(choices: mac.choices)
        let outcome = try XCTUnwrap(found.first)
        XCTAssertEqual(outcome.state, .live)
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)),
                       FakeEncoder.File(microphone: [Run(value: 5, count: 32_000)], call: [Run(value: 6, count: 16_000), Run(value: 0, count: 16_000)]))
        let note = try mac.note(outcome.note)
        XCTAssertEqual(note.lines.map(\.speaker), ["Oksana", NoteWords(language: "uk").me, "Oksana"])
        XCTAssertEqual(note.lines.map(\.text), ["Привіт", "Вітаю", "Hi"])
        XCTAssertEqual(note.note?.languages, ["uk", "en"])
        XCTAssertEqual(note.note?.participants, [NoteWords(language: "uk").me, "Oksana"])
        XCTAssertEqual(note.frontMatter.text("ended"), "2026-11-25T14:03:17+02:00", "the files' last write, not the length of the audio")
        XCTAssertTrue(try XCTUnwrap(note.sections[.transcript]).hasPrefix("[Call.m4a](Call.m4a)\n\n[00:00:00]"))
        XCTAssertTrue(try String(contentsOf: XCTUnwrap(outcome.note), encoding: .utf8).contains("## \(NoteWords(language: "uk").transcript)\n"))

        // Made final, the lines' journal goes and the note keeps them.
        try await mac.notetaker.finish(id, choices: mac.choices)
        XCTAssertEqual(try mac.note(outcome.note).lines.count, 3)
        XCTAssertEqual(try mac.note(outcome.note).status, .final)
        XCTAssertEqual(try mac.note(outcome.note).frontMatter.text("ended"), "2026-11-25T14:03:17+02:00")
        XCTAssertEqual(try mac.files(".jsonl"), [])
    }

    /// The journal of a call whose audio is in the notes folder goes when its note says exactly
    /// `final`. One whose audio is in the journal's own folder never goes at a launch, whatever
    /// the note says — `final` typed by hand included — since that audio is the only one. With the note
    /// deleted the journal goes too, and the audio in the notes folder stays as its user left it.
    func testWhatANoteThatSaysFinalTakesWithIt() async throws {
        for (index, (edit, says)) in [("final", true), ("done", false), ("Final", false), ("# damaged", false), (nil, false)].enumerated() {
            for audio in [NoteAudio.attachmentsFolder, .deleteWhenFinal] {
                let mac = try Mac(root.appendingPathComponent("\(index) \(audio)"), audio: audio)
                try await mac.start(folder: mac.folder)
                await mac.session.notesWritten()
                mac.play(1)
                // A crash, so that the note of either choice is `live`.
                let first = await (try mac.relaunched()).recover(choices: mac.choices)
                let note = try XCTUnwrap(first.first?.note)
                if let edit {
                    let text = try String(contentsOf: note, encoding: .utf8)
                    try Data(text.replacingOccurrences(of: edit.hasPrefix("#") ? "status: live" : "live", with: edit).utf8).write(to: note)
                } else {
                    try FileManager.default.removeItem(at: note)
                }
                let goes = says && audio != .deleteWhenFinal
                let before = try Mac.tree(root)
                let found = await (try mac.relaunched()).recover(choices: mac.choices)
                if edit == nil, audio != .deleteWhenFinal {
                    XCTAssertEqual(found, [])
                    XCTAssertEqual(try mac.files(".jsonl"), [])
                    XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(first.first?.audio)), mac.recorded)
                    continue
                }
                XCTAssertEqual(found.map(\.state), [goes ? .final : .live])
                XCTAssertEqual(try mac.files(".jsonl").count, goes ? 0 : 1)
                XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(found.first?.audio)), mac.recorded)
                if !goes { XCTAssertEqual(try Mac.tree(root), before) }
                if says, !goes {
                    let again = try mac.relaunched()
                    try await again.finish(found[0].id, choices: mac.choices)
                    XCTAssertEqual(try mac.files(".m4a") + mac.files(".jsonl"), [], "a person asked")
                }
            }
        }
    }

    /// The disk at the moment a step ended, put back with something changed.
    private func disk(of mac: Mac, at step: CallKeeping.Step, _ change: (Mac) throws -> Void) async throws {
        let snapshots = try Snapshots(disk: mac.root, store: temporaryRoot())
        defer { try? FileManager.default.removeItem(at: snapshots.store) }
        mac.notetaker.reached = { if $0 == step { snapshots.take("\(step)") } }
        try await mac.start(folder: mac.folder)
        mac.play(2)
        _ = await mac.stop()
        try snapshots.restore(snapshots.all[0].url)
        try change(mac)
    }

    /// A stop record whose file is gone or is not the one that was checked — deleted since, or a
    /// rename the disk lost — is a stop that did not get that far: the journal's audio is kept
    /// again and nothing of it goes before. So it is with part of the journal's audio deleted
    /// already, as a crash among the deletes leaves it.
    func testTheFileAStopNamesIsCheckedBeforeTheJournalsAudioGoes() async throws {
        for audio in [NoteAudio.attachmentsFolder, .deleteWhenFinal] {
            for (index, isGone) in [true, false, true, true, true].enumerated() {
                let mac = try Mac(root.appendingPathComponent("\(audio) \(index)"), audio: audio)
                try await disk(of: mac, at: .stopped) { mac in
                    let replay = try CallJournal.replay(directory: mac.journal)
                    guard case .kept(let kept) = replay.stop else { return XCTFail("no file") }
                    if isGone { try FileManager.default.removeItem(at: kept) } else { try Data("torn".utf8).write(to: kept) }
                    let files = FileManager.default
                    if index == 2 { try files.removeItem(at: CallJournal.url(of: .microphone, in: mac.journal)) }
                    if index == 3 { for track in CallTrack.allCases { try files.removeItem(at: CallJournal.url(of: track, in: mac.journal)) } }
                    if index == 4 { try files.removeItem(at: mac.journal.appendingPathComponent("encoded.m4a")) }
                }
                let found = await (try mac.relaunched()).recover(choices: mac.choices)
                XCTAssertEqual(found.map(\.state), [.live])
                XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(found.first?.audio)), mac.recorded)
                XCTAssertEqual(try mac.files(".m4a").count, 1)
                XCTAssertEqual(try mac.files(".pcm"), [])
                XCTAssertEqual(try mac.note(found.first?.note).frontMatter.text("ended"), "2026-11-25T14:02:19+02:00")
                XCTAssertNil(try mac.note(found.first?.note).frontMatter.list("tracks"))
                XCTAssertEqual(mac.encoder.encodings, index == 4 ? 2 : 1)
                let after = try Mac.tree(mac.root)
                _ = await (try mac.relaunched()).recover(choices: mac.choices)
                XCTAssertEqual(try Mac.tree(mac.root), after)
            }
        }
    }

    /// The kept file goes wrong each time it is made: the call is said to be owed, not saved, its
    /// audio stays whole in the journal, and the tries leave no pile of files behind them.
    func testAKeptFileThatNeverMatchesIsOwed() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: mac.folder)
        await mac.session.notesWritten()
        mac.play(2)
        let again = try mac.relaunched(), kept = mac.folder.appendingPathComponent("2026/11/attachments/2026-11-25 14.02 Zoom.m4a")
        again.reached = { if $0 == .linked { try? Data("garbage".utf8).write(to: kept) } }
        for _ in 0..<3 {
            let found = await again.recover(choices: mac.choices)
            XCTAssertEqual(found.map(\.state), [.unsaved(.wrongFile)])
            XCTAssertEqual(try mac.files(".pcm").count, 2)
            XCTAssertEqual(try mac.files(".m4a").filter { $0.hasPrefix("Notes/") }.count, 1)
        }
        again.reached = { _ in }
        let found = await again.recover(choices: mac.choices)
        XCTAssertEqual(found.map(\.state), [.live])
        XCTAssertEqual(try FakeEncoder.file(kept), mac.recorded)
        XCTAssertEqual(try mac.files(".m4a").count, 1)
        XCTAssertEqual(mac.encoder.encodings, 1)
    }

    /// At a launch after a stop was written, the notes folder is not there: nothing is said of
    /// the file in it, so the journal stays as it is, nothing is kept a second time, and the
    /// call is owed until the folder is back. With the folder there and the file not, it is kept
    /// again.
    func testAFolderOutOfReachIsNoEvidenceAgainstTheFileInIt() async throws {
        for isGone in [false, true] {
            let mac = try Mac(root.appendingPathComponent("\(isGone)/disk"))
            let away = root.appendingPathComponent("\(isGone)/away")
            try await disk(of: mac, at: .stopped) { mac in
                if isGone { try FileManager.default.removeItem(at: mac.folder.appendingPathComponent("2026/11/attachments")) }
                try FileManager.default.moveItem(at: mac.folder, to: away)
            }
            let before = try Mac.tree(mac.root)
            let again = try mac.relaunched()
            for _ in 0..<2 {
                let found = await again.recover(choices: mac.choices)
                XCTAssertEqual(found.map(\.state), [.unsaved(.outOfReach)])
                XCTAssertEqual(try Mac.tree(mac.root), before)
            }
            try FileManager.default.moveItem(at: away, to: mac.folder)
            let found = await again.recover(choices: mac.choices)
            XCTAssertEqual(found.map(\.state), [.live])
            XCTAssertEqual(found.first?.waits, false)
            XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(found.first?.audio)), mac.recorded)
            XCTAssertEqual(try mac.files(".m4a").count, 1)
            XCTAssertEqual(try mac.files(".md").count, 1)
        }
    }

    /// The last flush before the deletes fails with the disk's own error, though a plain fsync
    /// would have passed: nothing is deleted. The records' place is taken by the null device,
    /// which answers F_FULLFSYNC with ENODEV and fsync with success.
    func testAFullFlushThatFailsStopsTheDeletes() async throws {
        let mac = try Mac(root)
        let aside = root.appendingPathComponent("aside.jsonl")
        let support = mac.support
        mac.notetaker.reached = { step in
            guard step == .stopped else { return }
            let files = FileManager.default, journals = support.appendingPathComponent("Journals")
            guard let call = try? files.contentsOfDirectory(atPath: journals.path).first else { return }
            let records = CallJournal.recordsURL(in: journals.appendingPathComponent(call))
            try? files.moveItem(at: records, to: aside)
            try? files.createSymbolicLink(atPath: records.path, withDestinationPath: "/dev/null")
        }
        try await mac.start(folder: mac.folder)
        mac.play(2)
        let outcome = await mac.stop()
        XCTAssertEqual(outcome.state, .unsaved(.writeFailed))
        let records = CallJournal.recordsURL(in: mac.journal)
        try FileManager.default.removeItem(at: records)
        try FileManager.default.moveItem(at: aside, to: records)
        XCTAssertEqual(try mac.files(".pcm").count, 2)
        XCTAssertEqual(try mac.files("encoded.m4a").count, 1)
        let found = await (try mac.relaunched()).recover(choices: mac.choices)
        XCTAssertEqual(found.map(\.state), [.live])
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(found.first?.audio)), mac.recorded)
        XCTAssertEqual(try mac.files(".m4a").count, 1)
    }

    /// One track left, and nothing to check the kept file against or to make it from, with its
    /// stop or without: whatever there is stays, and half a call is not encoded as the whole.
    func testHalfAJournalIsNeitherKeptNorDeleted() async throws {
        for hasStop in [true, false] {
            let mac = try Mac(root.appendingPathComponent("\(hasStop)"))
            try await disk(of: mac, at: .stopped) { mac in
                try FileManager.default.removeItem(at: CallJournal.url(of: .microphone, in: mac.journal))
                try FileManager.default.removeItem(at: mac.journal.appendingPathComponent("encoded.m4a"))
                if !hasStop { try CallJournal.reopen(mac.journal) }
            }
            let before = try Mac.tree(mac.root), encodings = mac.encoder.encodings
            let again = try mac.relaunched()
            let found = await again.recover(choices: mac.choices)
            XCTAssertEqual(found.map(\.state), [.unsaved(.wrongFile)])
            do {
                try await again.finish(found[0].id, choices: mac.choices)
                XCTFail("finished over audio that was not checked")
            } catch { XCTAssertEqual(error as? CallError, .notStopped) }
            XCTAssertEqual(try Mac.tree(mac.root), before)
            XCTAssertEqual(mac.encoder.encodings, encodings)
        }
    }

    /// The stop record cannot be written: every byte of the journal's audio is still there, so
    /// nothing was deleted on the way to it.
    func testNothingGoesBeforeTheStopIsWritten() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: mac.folder)
        let records = CallJournal.recordsURL(in: mac.journal)
        mac.play(2)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: records.path)
        let outcome = await mac.stop()
        XCTAssertEqual(outcome.state, .unsaved(.writeFailed))
        for track in CallTrack.allCases {
            XCTAssertEqual(try FakeEncoder.runs(CallJournal.url(of: track, in: mac.journal)),
                           track == .microphone ? mac.recorded.microphone : mac.recorded.call)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: records.path)
        let found = await (try mac.relaunched()).recover(choices: mac.choices)
        XCTAssertEqual(found.map(\.state), [.live])
        XCTAssertEqual(try mac.files(".m4a").count, 1)
        XCTAssertEqual(mac.encoder.encodings, 1)
    }

    /// The final note cannot be written: the journal stays, at an ordinary stop and when a
    /// person ends the call, and goes once it can.
    func testTheJournalStaysWhenTheFinalNoteCannotBeWritten() async throws {
        for audio in [NoteAudio.attachmentsFolder, .deleteWhenFinal] {
            let mac = try Mac(root.appendingPathComponent(audio.rawValue), audio: audio)
            let folder = mac.folder.appendingPathComponent("2026/11")
            let lock = { @Sendable (mode: Int) in try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path) }
            mac.notetaker.reached = { if $0 == .emptied { try? lock(0o555) } }
            defer { try? lock(0o755) }
            try await mac.start(folder: mac.folder)
            await mac.session.notesWritten()
            mac.play(1)
            let outcome = await mac.stop()
            XCTAssertEqual(outcome.state, .live)
            do {
                try await mac.notetaker.finish(outcome.id, choices: mac.choices)
                XCTFail("finished with no note written")
            } catch { XCTAssertNil(error as? CallError) }
            XCTAssertEqual(try mac.files(".jsonl").count, 1)
            XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
            XCTAssertEqual(try mac.note(outcome.note).status, .live)
            try lock(0o755)
            try await mac.notetaker.finish(outcome.id, choices: mac.choices)
            XCTAssertEqual(try mac.note(outcome.note).status, .final)
            XCTAssertEqual(try mac.files(".jsonl"), [])
        }
    }

    /// A journal found with its stop and its audio both: the audio goes only once the disk has
    /// that stop, which may have been written and never flushed.
    func testAStopThatCannotBeFlushedKeepsTheAudio() async throws {
        let mac = try Mac(root)
        let snapshots = try Snapshots(disk: root, store: temporaryRoot())
        defer { try? FileManager.default.removeItem(at: snapshots.store) }
        mac.notetaker.reached = { if $0 == .stopped { snapshots.take("stopped") } }
        try await mac.start(folder: mac.folder)
        mac.play(2)
        _ = await mac.stop()
        try snapshots.restore(snapshots.all[0].url)
        let before = try Mac.tree(root), again = try mac.relaunched()
        let disk = try FailingFlushes(a: CallJournal.recordsURL(in: mac.journal))
        let refused = await again.recover(choices: mac.choices)
        disk.restore()
        XCTAssertEqual(refused.map(\.state), [.unsaved(.writeFailed)])
        XCTAssertEqual(try Mac.tree(root), before)
        XCTAssertEqual(try mac.files(".pcm").count, 2)
        let flushed = await again.recover(choices: mac.choices)
        XCTAssertEqual(flushed.map(\.state), [.live])
        XCTAssertEqual(try mac.files(".pcm"), [])
        XCTAssertEqual(mac.encoder.encodings, 1)
    }

    /// What is no journal of this version's is not touched; what a crash left empty goes.
    func testWhatIsLeftAloneAndWhatGoes() async throws {
        let mac = try Mac(root)
        func journal(_ files: [String: Data]) throws -> URL {
            let directory = mac.support.appendingPathComponent("Journals/\(UUID().uuidString.lowercased())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for (name, data) in files { try data.write(to: directory.appendingPathComponent(name)) }
            return directory
        }
        let sound = Data(repeating: 1, count: 64)
        let left = [try journal(["journal.jsonl": Data("{\"kind\":\"start\",\"start\":{\"format\":7}}\n".utf8), "call.pcm": sound]),
                    try journal(["journal.jsonl": Data("spoiled\n".utf8), "call.pcm": sound]),
                    try journal(["journal.jsonl": Data("{\"kind\":\"st".utf8), "call.pcm": sound]),
                    try journal(["call.pcm": sound])]
        let other = mac.support.appendingPathComponent("Journals/Something else")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let before = try Mac.tree(root)
        _ = [try journal([:]), try journal(["journal.jsonl": Data()]),
             try journal(["journal.jsonl": Data("{\"kind\":\"st".utf8), "call.pcm": Data(), "microphone.pcm": Data()])]
        let found = await mac.notetaker.recover(choices: mac.choices)
        XCTAssertEqual(Set(found.map(\.id)), Set(left.compactMap { UUID(uuidString: $0.lastPathComponent) }))
        XCTAssertTrue(found.allSatisfy { $0.state == .leftAlone })
        XCTAssertEqual(try Mac.tree(root), before)
    }

    /// The call under way is not recovered from under itself, finished or moved.
    func testACallUnderWayIsLeftToItself() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: nil)
        mac.play(1)
        let found = await mac.notetaker.recover(choices: mac.choices)
        XCTAssertEqual(found, [])
        let waiting = await mac.notetaker.waitingNotes()
        XCTAssertEqual(waiting, [])
        for work in [{ try await mac.notetaker.finish(mac.session.start.id, choices: mac.choices) },
                     { _ = try await mac.notetaker.move(mac.session.start.id, to: mac.folder, choices: mac.choices) }] {
            do {
                try await work()
                XCTFail("not refused")
            } catch { XCTAssertEqual(error as? CallError, .busy) }
        }
        mac.play(1)
        let outcome = await mac.stop()
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
    }

    /// Two recoveries at once over two journals: each call is saved by one of them and once. The
    /// second passes over the one the first has in hand, and the first, come to the one the
    /// second took, passes over that.
    func testTwoRecoveriesShareNoJournal() async throws {
        let mac = try Mac(root.appendingPathComponent("disk"))
        for _ in 0..<2 {
            let id = UUID()
            let writer = try CallJournalWriter(directory: mac.support.appendingPathComponent("Journals/\(id.uuidString.lowercased())"),
                                               start: CallJournalStart(id: id, started: ScriptedClock.began, app: "Zoom", audio: .besideNote))
            try writer.appendSilence(1_600, to: .call)
            writer.close()
        }
        // The first two encodings wait until they are let go, by their count.
        let moment = Moment(), letGo = Moment()
        mac.encoder.pause = {
            let count = moment.next()
            while count <= 2, letGo.now < count { try? await Task.sleep(for: .milliseconds(5)) }
        }
        let choices = mac.choices, notetaker = mac.notetaker
        func encodings(_ count: Int) async throws {
            for _ in 0..<2_000 where moment.now < count { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(moment.now, count)
        }
        let first = Task { await notetaker.recover(choices: choices) }
        try await encodings(1)
        let second = Task { await notetaker.recover(choices: choices) }
        try await encodings(2)
        let third = await notetaker.recover(choices: choices)
        XCTAssertEqual(third, [], "both are in hand")
        letGo.next()
        let one = await first.value
        letGo.next()
        let other = await second.value
        XCTAssertEqual([one, other].map { $0.map(\.state) }, [[.live], [.live]])
        XCTAssertNotEqual(one.first?.id, other.first?.id)
        XCTAssertEqual(moment.now, 2)
    }

    /// A journal found while a call is recorded waits for that call's end, and is saved then.
    func testARecoveryWaitsForTheCallBeingRecorded() async throws {
        let mac = try Mac(root.appendingPathComponent("disk"))
        try await mac.start(folder: nil)
        mac.play(1)
        let crashed = mac.session.start.id, heard = mac.recorded
        let notetaker = try mac.relaunched()
        let session = try await notetaker.start(app: "Zoom", folder: nil, choices: mac.choices,
                                                microphone: ScriptedSource(), call: ScriptedSource())
        let recovery = Task { await notetaker.recover(choices: mac.choices) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(mac.encoder.encodings, 0, "begun beside a call")
        XCTAssertEqual(session.phase, .recording)
        await notetaker.stop()
        let found = await recovery.value
        XCTAssertEqual(found.map(\.id), [crashed])
        XCTAssertEqual(found.map(\.state), [.live])
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(found.first?.audio)), heard)
    }
}

// MARK: - The session with the real encoder

/// Every sample of each channel of an audio file.
private func decoded(_ url: URL) throws -> [[Int16]] {
    let reader = try CallAudioReader(url)
    var channels = Array(repeating: [Int16](), count: reader.channels)
    while let heard = try reader.next(1 << 16) {
        for (index, samples) in heard.enumerated() { channels[index] += samples }
    }
    return channels
}

private func tone(_ hertz: Double, _ level: Double, _ count: Int) -> [Int16] {
    (0..<count).map { Int16((sin(Double($0) * 2 * .pi * hertz / 16_000) * level).rounded()) }
}

/// The real encoder, made to go wrong or to stop halfway.
private final class TamperedEncoder: CallAudioEncoder, @unchecked Sendable {
    enum Fault: CaseIterable { case none, losesTheCall, spoilsAFewBytes, cutsTheEnd }

    private let encoder = AACCallEncoder()
    var fault = Fault.none
    var halfway: @Sendable () -> Void = {}

    func encode(_ tracks: CallTracks, to url: URL) async throws {
        var tracks = tracks
        let folder = url.deletingLastPathComponent()
        let empty = folder.appendingPathComponent("empty")
        defer { try? FileManager.default.removeItem(at: empty) }
        if fault == .losesTheCall {
            try Data().write(to: empty)
            tracks.call = empty
        }
        if fault == .cutsTheEnd { tracks.samples -= 1_024 }
        try await encoder.encode(tracks, to: url)
        var whole = try Data(contentsOf: url)
        try whole.prefix(whole.count / 2).write(to: url)
        halfway()
        if fault == .spoilsAFewBytes { whole.replaceSubrange(whole.count / 2..<whole.count / 2 + 100, with: Data(repeating: 0xFF, count: 100)) }
        try whole.write(to: url)
    }

    /// A decoder that takes off nothing of what AAC added, as one on another macOS might be. It
    /// leaves out a spoiled packet as this one does.
    var trimsNothing = false

    func read(_ url: URL) async throws -> CallAudioFile {
        var file = try await encoder.read(url)
        guard trimsNothing else { return file }
        let recorded = file.recorded
        let lost = (recorded.valid - file.samples + recorded.remainder) / 1_024 * 1_024
        file.samples = recorded.valid + recorded.priming + recorded.remainder - lost
        return file
    }
}

/// One Mac with the real encoder, and a call whose every sample is known.
@MainActor
private final class RealCall {
    let root: URL
    let clock = ScriptedClock()
    let encoder = TamperedEncoder()
    let microphone = ScriptedSource(), call = ScriptedSource()
    let notetaker: Notetaker
    var choices: NoteChoices
    var session: CallSession!
    private(set) var recorded: [[Int16]] = [[], []]

    var folder: URL { root.appendingPathComponent("Notes") }
    var support: URL { root.appendingPathComponent("Support") }

    init(_ root: URL, audio: NoteAudio = .attachmentsFolder) throws {
        self.root = root
        notetaker = Notetaker(support: root.appendingPathComponent("Support"), encoder: encoder, clock: clock.clock)
        choices = NoteChoices(style: .obsidian, audio: audio)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func start() async throws {
        session = try await notetaker.start(app: "Zoom", folder: folder, choices: choices, microphone: microphone, call: call)
    }

    /// Plays tenths of a second, each of another pitch on each track, so that a stretch out of
    /// its place or its channel is not taken for the one that belongs there. The microphone has
    /// the offset a cheap one has.
    func play(_ tenths: Int, callToo: Bool = true) {
        for _ in 0..<tenths {
            let at = clock.elapsed, step = Double(recorded[0].count / 1_600 % 17)
            clock.advance(0.1)
            let sounds = [tone(200 + step * 50, 6_000, 1_600).map { $0 + 66 }, callToo ? tone(1_200 + step * 70, 4_000, 1_600) : Array(repeating: 0, count: 1_600)]
            microphone.play(CallAudioBuffer(hostTime: 5_000 + at, samples: sounds[0]))
            if callToo { call.play(CallAudioBuffer(hostTime: 5_000 + at, samples: sounds[1])) }
            for (index, sound) in sounds.enumerated() { recorded[index] += sound }
        }
    }

    func stop() async -> CallOutcome {
        await notetaker.stop()
        return await notetaker.outcome(of: session)
    }

    func relaunched() -> Notetaker { Notetaker(support: support, encoder: encoder, clock: clock.clock) }
    func files(_ suffix: String) throws -> [String] { try Mac.names(root).filter { $0.hasSuffix(suffix) }.sorted() }
}

/// That a file is this recording: as long, to the sample, and in each channel the sound that was
/// recorded there, with what AAC took from it under 2% of its energy. One tenth of a second out
/// of its place would be ten times that.
private func assertHolds(_ url: URL?, _ recorded: [[Int16]], _ message: String = "", line: UInt = #line) throws {
    let heard = try decoded(XCTUnwrap(url, message, line: line))
    XCTAssertEqual(heard.map(\.count), recorded.map(\.count), message, line: line)
    guard heard.map(\.count) == recorded.map(\.count) else { return }
    for (heard, recorded) in zip(heard, recorded) {
        var (lost, all) = (0.0, 0.0)
        for (a, b) in zip(heard, recorded) {
            lost += (Double(a) - Double(b)) * (Double(a) - Double(b))
            all += Double(b) * Double(b)
        }
        XCTAssertLessThanOrEqual(lost, all * 0.02, message, line: line)
    }
}

@MainActor
final class CallRealEncoderTests: XCTestCase {

    private var root: URL!

    override func setUp() async throws { root = temporaryRoot() }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// A whole call with a pause in it: one file, read back as it was recorded, named in a final
    /// note, and the journal gone.
    func testAWholeCall() async throws {
        let mac = try RealCall(root)
        try await mac.start()
        mac.play(30)
        mac.session.pause()
        mac.clock.advance(60)
        mac.session.resume()
        mac.play(20, callToo: false)
        let outcome = await mac.stop()
        XCTAssertEqual(outcome.state, .final)
        XCTAssertNil(outcome.trouble)
        XCTAssertEqual(outcome.audio, mac.folder.appendingPathComponent("2026/11/attachments/2026-11-25 14.02 Zoom.m4a"))
        try assertHolds(outcome.audio, mac.recorded)
        let note = NoteReading(try String(contentsOf: XCTUnwrap(outcome.note), encoding: .utf8))
        XCTAssertEqual(note.status, .final)
        XCTAssertEqual(note.audioFile, "2026-11-25 14.02 Zoom.m4a")
        XCTAssertEqual(try mac.files(".pcm") + mac.files(".jsonl"), [])
    }

    /// The app killed while it records, in the middle of the encoder's file and between each two
    /// steps of the stop: the next launch leaves the whole recording in one AAC file and a note
    /// that says where the call got to, and a launch after that changes nothing.
    func testKilledAtEveryPoint() async throws {
        for audio in [NoteAudio.attachmentsFolder, .deleteWhenFinal] {
            let mac = try RealCall(root.appendingPathComponent("\(audio)/disk"), audio: audio)
            let snapshots = try Snapshots(disk: mac.root, store: root.appendingPathComponent("\(audio)/snapshots"))
            mac.notetaker.reached = { snapshots.take("\($0)") }
            mac.encoder.halfway = { snapshots.take("half encoded") }
            try await mac.start()
            await mac.session.notesWritten()
            mac.play(12)
            snapshots.take("recording")
            let partial = mac.recorded
            mac.play(13, callToo: false)
            let outcome = await mac.stop()
            snapshots.take("done")
            mac.encoder.halfway = {}
            let note = try XCTUnwrap(outcome.note)
            XCTAssertTrue(snapshots.all.map(\.name).contains("half encoded"))
            XCTAssertGreaterThan(snapshots.all.count, audio == .deleteWhenFinal ? 10 : 13)

            for (name, url) in snapshots.all {
                let point = "\(audio) \(name)"
                try snapshots.restore(url)
                let wasFinal = NoteReading(try String(contentsOf: note, encoding: .utf8)).status == .final
                let found = await mac.relaunched().recover(choices: mac.choices)
                XCTAssertTrue(found.allSatisfy { $0.state == (wasFinal ? .final : .live) }, point)
                XCTAssertEqual(NoteReading(try String(contentsOf: note, encoding: .utf8)).status, wasFinal ? .final : .live, point)
                let files = try mac.files(".m4a")
                XCTAssertEqual(files.count, 1, point)
                try assertHolds(files.first.map(mac.root.appendingPathComponent), name == "recording" ? partial : mac.recorded, point)
                XCTAssertEqual(try mac.files(".pcm") + mac.files(".partial"), [], point)
                let after = try Mac.tree(mac.root)
                _ = await mac.relaunched().recover(choices: mac.choices)
                XCTAssertEqual(try Mac.tree(mac.root), after, point)
            }
        }
    }

    /// An AAC file that is not the recording — the call's channel never filled, beside a
    /// microphone that leaks into it; a hundred bytes spoiled; the last packet missing — costs
    /// nothing: the call stays whole in its journal, and the next try keeps it. So it is where a
    /// decoder takes off none of what AAC added, and there the whole file is still kept.
    func testAWrongFileCostsNothing() async throws {
        for (fault, trimsNothing) in TamperedEncoder.Fault.allCases.filter({ $0 != .none }).flatMap({ [($0, false), ($0, true)] }) {
            let mac = try RealCall(root.appendingPathComponent("\(fault) \(trimsNothing)"))
            (mac.encoder.fault, mac.encoder.trimsNothing) = (fault, trimsNothing)
            try await mac.start()
            mac.play(100)
            let outcome = await mac.stop()
            guard outcome.state == .unsaved(.wrongFile) else { XCTFail("\(fault) \(trimsNothing): \(outcome.state)"); continue }
            XCTAssertEqual(try mac.files(".m4a"), [])
            XCTAssertEqual(try CallJournal.replay(directory: mac.support.appendingPathComponent("Journals/\(outcome.id.uuidString.lowercased())")).samples,
                           [.microphone: 160_000, .call: 160_000])
            mac.encoder.fault = .none
            let found = await mac.relaunched().recover(choices: mac.choices)
            XCTAssertEqual(found.map(\.state), [.live], "trims nothing: \(trimsNothing)")
            try assertHolds(found.first?.audio, mac.recorded, "\(fault)")
        }
    }
}

// MARK: - A note that waits

@MainActor
final class CallWaitingNoteTests: XCTestCase {

    private var root: URL!
    private let place = "2026/11/2026-11-25 14.02 Zoom"

    override func setUp() async throws { root = temporaryRoot() }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// The notes folder with the call's id taken out, so two calls can be compared.
    private func notes(_ mac: Mac, _ id: UUID) throws -> [String: String] {
        try Mac.tree(mac.folder).mapValues { String(decoding: $0, as: UTF8.self).replacingOccurrences(of: id.uuidString.lowercased(), with: "ID") }
    }

    /// A call recorded with no folder chosen waits, whole, and moved into one it is, file for
    /// file, what it would have been there — in every style, whatever the style was while it
    /// waited, with every *Audio* choice, and when its name is taken.
    func testMovedLaterItIsTheNoteTheFolderWouldHaveHad() async throws {
        var index = 0
        for style in NoteStyle.allCases {
            for waited in NoteStyle.allCases {
                for audio in NoteAudio.allCases {
                    for isTaken in [false, true] {
                        index += 1
                        let point = "\(style) after \(waited), \(audio), taken=\(isTaken)"
                        var trees: [[String: String]] = []
                        for hasFolder in [true, false] {
                            let mac = try Mac(root.appendingPathComponent("\(index) \(hasFolder)"), audio: audio, style: hasFolder ? style : waited)
                            if isTaken {
                                try FileManager.default.createDirectory(at: mac.folder.appendingPathComponent("2026/11"), withIntermediateDirectories: true)
                                try Data("mine".utf8).write(to: mac.folder.appendingPathComponent("\(place).md"))
                            }
                            try await mac.start(folder: hasFolder ? mac.folder : nil)
                            mac.play(1)
                            let outcome = await mac.stop()
                            XCTAssertEqual(outcome.waits, !hasFolder, point)
                            if !hasFolder {
                                XCTAssertEqual(try mac.files(".md").filter { $0.hasPrefix("Notes") }.count, isTaken ? 1 : 0, point)
                                let waiting = await mac.notetaker.waitingNotes()
                                XCTAssertEqual(waiting.map(\.url.path), [outcome.note?.path], point)
                                var choices = mac.choices
                                choices.style = style
                                let moved = try await mac.notetaker.move(outcome.id, to: mac.folder, choices: choices)
                                XCTAssertEqual(moved.lastPathComponent, isTaken ? "2026-11-25 14.02 Zoom 2.md" : "2026-11-25 14.02 Zoom.md", point)
                                XCTAssertEqual(try mac.files("").filter { $0.hasPrefix("Support/Waiting/") }, ["Support/Waiting/"], point)
                            }
                            trees.append(try notes(mac, outcome.id))
                        }
                        XCTAssertEqual(trees[0], trees[1], point)
                    }
                }
            }
        }
    }

    /// A folder out of reach at the start, or gone by the stop, is never made, and the call
    /// waits with its audio beside it.
    func testAFolderOutOfReach() async throws {
        for goes in [false, true] {
            let mac = try Mac(root.appendingPathComponent("\(goes)"))
            let away = mac.root.appendingPathComponent("Away")
            if !goes { try FileManager.default.moveItem(at: mac.folder, to: away) }
            try await mac.start(folder: mac.folder)
            if goes {
                try await mac.noteWritten(mac.folder.appendingPathComponent("\(place).md"))
                try FileManager.default.moveItem(at: mac.folder, to: away)
            }
            mac.play(2)
            let outcome = await mac.stop()
            XCTAssertTrue(outcome.waits)
            XCTAssertEqual(outcome.state, .final)
            XCTAssertFalse(FileManager.default.fileExists(atPath: mac.folder.path))
            XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
            do {
                _ = try await mac.notetaker.move(outcome.id, to: mac.folder, choices: mac.choices)
                XCTFail("moved to a folder that is not there")
            } catch {}
            XCTAssertNotNil(try mac.note(outcome.note).id)

            // Back again: the note the folder had from before is written over, not doubled.
            try FileManager.default.moveItem(at: away, to: mac.folder)
            let moved = try await mac.notetaker.move(outcome.id, to: mac.folder, choices: mac.choices)
            XCTAssertEqual(moved, mac.folder.appendingPathComponent("\(place).md"))
            XCTAssertEqual(try mac.files(".md").count, 1)
            XCTAssertEqual(try mac.note(moved).status, .final)
            XCTAssertEqual(try mac.files(".m4a"), ["Notes/2026/11/attachments/2026-11-25 14.02 Zoom.m4a"])
        }
    }

    /// The folder cannot be written while it can be read: the note and the audio wait together.
    func testAFolderThatCannotBeWritten() async throws {
        let mac = try Mac(root)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: mac.folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mac.folder.path) }
        try await mac.start(folder: mac.folder)
        mac.play(1)
        let outcome = await mac.stop()
        XCTAssertTrue(outcome.waits)
        XCTAssertEqual(outcome.state, .final)
        XCTAssertEqual(try Mac.tree(mac.folder), [:])
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
    }

    /// The folder takes the note and not the audio, so both wait, and the note that is left in
    /// the folder is taken up again by the move.
    func testAFolderThatTakesTheNoteAndNotTheAudio() async throws {
        let mac = try Mac(root)
        // A file where the attachments' folder would be.
        try FileManager.default.createDirectory(at: mac.folder.appendingPathComponent("2026/11"), withIntermediateDirectories: true)
        let blocker = mac.folder.appendingPathComponent("2026/11/attachments")
        try Data().write(to: blocker)
        try await mac.start(folder: mac.folder)
        mac.play(1)
        let outcome = await mac.stop()
        XCTAssertTrue(outcome.waits)
        XCTAssertEqual(try mac.note(outcome.note).note?.audio, "[[2026-11-25 14.02 Zoom.m4a]]")
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
        try FileManager.default.removeItem(at: blocker)
        let moved = try await mac.notetaker.move(outcome.id, to: mac.folder, choices: mac.choices)
        XCTAssertEqual(try mac.files(".md"), ["Notes/\(place).md"])
        XCTAssertEqual(try mac.note(moved).status, .final)
    }

    /// The user has the note of a call that is still owed its file name a file of theirs: a note
    /// is the user's to edit, so its word is no proof, and their file stays. So it does when the
    /// name is nearly one the call would give.
    func testAHandEditedLinkGivesNoFileAway() async throws {
        for name in ["Mine.m4a", "2026-11-25 14.02 Zoom copy.m4a", "2026-11-25 14.02 Zoom 1.m4a", "2026-11-25 14.02 Zoom 02.m4a",
                     "2026-11-25 14.02 Zoom 2.mp3"] {
            let mac = try Mac(root.appendingPathComponent(name))
            try await mac.start(folder: mac.folder)
            let url = mac.folder.appendingPathComponent("\(place).md")
            try await mac.noteWritten(url)
            mac.play(2)
            let mine = mac.folder.appendingPathComponent("2026/11/attachments/\(name)")
            try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("mine".utf8).write(to: mine)
            let text = try String(contentsOf: url, encoding: .utf8)
            try Data(text.replacingOccurrences(of: "status: recording", with: "audio: \"[[\(name)]]\"\nstatus: recording").utf8).write(to: url)
            let found = await (try mac.relaunched()).recover(choices: mac.choices)
            XCTAssertEqual(found.map(\.state), [.live])
            XCTAssertEqual(try Data(contentsOf: mine), Data("mine".utf8))
            XCTAssertEqual(found.first?.audio?.lastPathComponent, "2026-11-25 14.02 Zoom.m4a")
            XCTAssertEqual(try mac.note(url).audioFile, "2026-11-25 14.02 Zoom.m4a")
            XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(found.first?.audio)), mac.recorded)
        }
    }

    /// The same in a note that waits: the move takes the call's audio, not the file the note was
    /// made to name.
    func testAHandEditedLinkInAWaitingNoteLosesNoAudio() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: nil)
        mac.play(1)
        let outcome = await mac.stop()
        let note = try XCTUnwrap(outcome.note), mine = try XCTUnwrap(outcome.audio).deletingLastPathComponent().appendingPathComponent("Mine.m4a")
        try Data("mine".utf8).write(to: mine)
        let text = try String(contentsOf: note, encoding: .utf8)
        try Data(text.replacingOccurrences(of: "audio: \"[[2026-11-25 14.02 Zoom.m4a]]\"", with: "audio: \"[[Mine.m4a]]\"").utf8).write(to: note)
        let moved = try await mac.notetaker.move(outcome.id, to: mac.folder, choices: mac.choices)
        XCTAssertEqual(try mac.note(moved).audioFile, "2026-11-25 14.02 Zoom.m4a")
        XCTAssertEqual(try FakeEncoder.file(mac.folder.appendingPathComponent("2026/11/attachments/2026-11-25 14.02 Zoom.m4a")), mac.recorded)
        XCTAssertEqual(try Data(contentsOf: mine), Data("mine".utf8))
    }

    /// Every step of a stop with a file of the user's at the audio's name, the app killed there
    /// and recovered twice: their file stays, the call has one of its own, and the second
    /// recovery changes nothing.
    func testKilledAtEveryPointWithTheNameTaken() async throws {
        let theirs = Data("theirs".utf8)
        for audio in [NoteAudio.attachmentsFolder, .besideNote, .deleteWhenFinal] {
            let mac = try Mac(root.appendingPathComponent("\(audio)/disk"), audio: audio)
            let snapshots = try Snapshots(disk: mac.root, store: root.appendingPathComponent("\(audio)/snapshots"))
            mac.notetaker.reached = { snapshots.take("\($0)") }
            try await mac.start(folder: mac.folder)
            await mac.session.notesWritten()
            mac.play(2)
            let taken = mac.folder.appendingPathComponent("2026/11/\(audio == .besideNote ? "" : "attachments/")2026-11-25 14.02 Zoom.m4a")
            try FileManager.default.createDirectory(at: taken.deletingLastPathComponent(), withIntermediateDirectories: true)
            try theirs.write(to: taken)
            _ = await mac.stop()
            // Six of them are a move's.
            XCTAssertEqual(Set(snapshots.all.map(\.name)).count, CallKeeping.Step.allCases.count - 6 - (audio == .deleteWhenFinal ? 1 : 0))
            for (name, url) in snapshots.all {
                let point = "\(audio) \(name)"
                try snapshots.restore(url)
                let found = await (try mac.relaunched()).recover(choices: mac.choices)
                XCTAssertEqual(found.count, 1, point)
                XCTAssertEqual(try Data(contentsOf: taken), theirs, point)
                XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(found.first?.audio)), mac.recorded, point)
                XCTAssertEqual(try mac.files(".m4a").count, 2, point)
                let after = try Mac.tree(mac.root)
                _ = await (try mac.relaunched()).recover(choices: mac.choices)
                XCTAssertEqual(try Mac.tree(mac.root), after, point)
            }
        }
    }

    /// A crash leaves a copy half made in the notes folder, and the call then waits elsewhere:
    /// the next launch that finds the folder there removes it. Another call's is not touched.
    func testAHalfMadeCopyDoesNotStayInTheFolder() async throws {
        let mac = try Mac(root.appendingPathComponent("disk")), away = root.appendingPathComponent("away")
        let snapshots = try Snapshots(disk: mac.root, store: root.appendingPathComponent("snapshots"))
        mac.notetaker.reached = { if $0 == .staged { snapshots.take("staged") } }
        try await mac.start(folder: mac.folder)
        mac.play(1)
        _ = await mac.stop()
        try snapshots.restore(snapshots.all[0].url)
        let other = mac.folder.appendingPathComponent("2026/11/attachments/.\(UUID().uuidString.lowercased()).partial")
        try Data("another's".utf8).write(to: other)
        XCTAssertEqual(try mac.files(".partial").count, 2)
        try FileManager.default.moveItem(at: mac.folder, to: away)
        let first = await (try mac.relaunched()).recover(choices: mac.choices)
        XCTAssertEqual(first.map(\.waits), [true])
        try FileManager.default.moveItem(at: away, to: mac.folder)
        let second = await (try mac.relaunched()).recover(choices: mac.choices)
        XCTAssertEqual(second.map(\.state), [.live])
        XCTAssertEqual(try mac.files(".partial"), ["Notes/2026/11/attachments/\(other.lastPathComponent)"])
    }

    /// The copy into the folder comes out short: it gets no name there, and the call waits with
    /// a whole one.
    func testAShortCopyIsNotTaken() async throws {
        let mac = try Mac(root)
        let notes = mac.folder
        mac.notetaker.reached = { step in
            guard step == .staged, let path = try? FileManager.default.subpathsOfDirectory(atPath: notes.path).first(where: { $0.hasSuffix(".partial") })
            else { return }
            try? Data("short".utf8).write(to: notes.appendingPathComponent(path))
        }
        try await mac.start(folder: mac.folder)
        mac.play(1)
        let outcome = await mac.stop()
        XCTAssertEqual(outcome.state, .final)
        XCTAssertTrue(outcome.waits)
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
        XCTAssertEqual(try mac.files(".m4a").count, 1)
        XCTAssertEqual(try mac.files(".partial"), [])
    }

    /// A file that is not this call's is at the audio's name by the time the call ends: it stays
    /// byte for byte, at a stop and at a recovery, and the call's goes beside it under the next
    /// name, which its note gives. A crash on the way makes no third.
    func testAFileThatIsNotTheCallsIsNotWrittenOver() async throws {
        let theirs = Data("the user's own recording".utf8)
        for style in NoteStyle.allCases {
            for crashes in [nil, .recording, .kept, .linked] as [Crash?] {
                let mac = try Mac(root.appendingPathComponent("\(style) \(crashes.map { "\($0)" } ?? "none")"), style: style)
                let copy = mac.root.appendingPathExtension("copy"), disk = mac.root
                mac.notetaker.reached = { step in
                    if (step == .kept && crashes == .kept) || (step == .linked && crashes == .linked) {
                        try? FileManager.default.copyItem(at: disk, to: copy)
                    }
                }
                try await mac.start(folder: mac.folder)
                await mac.session.notesWritten()
                mac.play(2)
                let taken = mac.folder.appendingPathComponent("2026/11/attachments/2026-11-25 14.02 Zoom.m4a")
                try FileManager.default.createDirectory(at: taken.deletingLastPathComponent(), withIntermediateDirectories: true)
                try theirs.write(to: taken)
                var outcome: CallOutcome?
                if crashes != .recording { outcome = await mac.stop() }
                if crashes == .kept || crashes == .linked {
                    try FileManager.default.removeItem(at: disk)
                    try FileManager.default.moveItem(at: copy, to: disk)
                }
                if crashes != nil { outcome = await (try mac.relaunched()).recover(choices: mac.choices).first }
                XCTAssertEqual(try Data(contentsOf: taken), theirs)
                XCTAssertEqual(outcome?.state, crashes == nil ? .final : .live)
                XCTAssertEqual(outcome?.waits, false)
                XCTAssertEqual(outcome?.audio?.lastPathComponent, "2026-11-25 14.02 Zoom 2.m4a")
                XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome?.audio)), mac.recorded)
                XCTAssertEqual(try mac.files(".m4a").count, 2)
                let finished = try XCTUnwrap(outcome)
                if crashes != nil { try await (try mac.relaunched()).finish(finished.id, choices: mac.choices) }
                let note = try mac.note(finished.note)
                XCTAssertEqual(note.audioFile, "2026-11-25 14.02 Zoom 2.m4a")
                if style != .plain { XCTAssertTrue(try XCTUnwrap(note.sections[.transcript]).contains("Zoom 2.m4a")) }
            }
        }
    }

    private enum Crash { case recording, kept, linked }

    /// The note's write fails once the audio is in the folder: the audio goes with the note to
    /// wait, and what the folder is left with is what it had, a file of the user's at the
    /// audio's name included.
    func testANoteThatFailsAfterItsAudioLeavesNoOrphan() async throws {
        for isTaken in [false, true] {
            let mac = try Mac(root.appendingPathComponent("\(isTaken)"))
            let month = mac.folder.appendingPathComponent("2026/11")
            let attachments = month.appendingPathComponent("attachments")
            try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
            mac.notetaker.reached = { step in
                if step == .kept { try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: month.path) }
            }
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: month.path) }
            try await mac.start(folder: mac.folder)
            mac.play(1)
            let theirs = attachments.appendingPathComponent("2026-11-25 14.02 Zoom.m4a")
            if isTaken { try Data("theirs".utf8).write(to: theirs) }
            let outcome = await mac.stop()
            XCTAssertTrue(outcome.waits)
            XCTAssertEqual(outcome.state, .final)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: attachments.path), isTaken ? [theirs.lastPathComponent] : [])
            if isTaken { XCTAssertEqual(try Data(contentsOf: theirs), Data("theirs".utf8)) }
            XCTAssertEqual(try mac.files(".m4a").filter { $0.hasPrefix("Support/Waiting/") }.count, 1)
            XCTAssertEqual(try mac.files(".md").filter { $0.hasPrefix("Support/Waiting/") }.count, 1)
            XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)

            // Moved back, the note takes up its own again and the user's file is still theirs.
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: month.path)
            let moved = try await mac.notetaker.move(outcome.id, to: mac.folder, choices: mac.choices)
            XCTAssertEqual(try mac.files(".md").count, 1)
            XCTAssertEqual(try mac.note(moved).audioFile, isTaken ? "2026-11-25 14.02 Zoom 2.m4a" : "2026-11-25 14.02 Zoom.m4a")
            if isTaken { XCTAssertEqual(try Data(contentsOf: theirs), Data("theirs".utf8)) }
        }
    }

    /// A write of a pause that lands after the stop has made the note final is no copy to wait.
    func testALateRecordingWriteMakesNoCopy() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: mac.folder)
        mac.play(1)
        let outcome = await mac.stop()
        let before = try Mac.tree(root)
        let keeping = CallKeeping(support: mac.support, choices: mac.choices, encoder: mac.encoder)
        XCTAssertThrowsError(try keeping.write(CallJournalReplay(start: mac.session.start), status: .recording, audio: false)) {
            XCTAssertEqual($0 as? NoteWriteRefusal, .final)
        }
        XCTAssertEqual(try Mac.tree(root), before)
        XCTAssertEqual(outcome.state, .final)
    }

    /// The same write where the stop has left the note `live`, and would take it back to
    /// `recording`: it is not made once the recording has ended.
    func testNoNoteIsWrittenOnceTheRecordingHasEnded() async throws {
        let mac = try Mac(root, audio: .deleteWhenFinal)
        try await mac.start(folder: mac.folder)
        mac.play(1)
        let outcome = await mac.stop()
        XCTAssertEqual(try mac.note(outcome.note).status, .live)
        let before = try Mac.tree(root)
        mac.session.writeNote()
        await mac.session.notesWritten()
        XCTAssertEqual(try Mac.tree(root), before)
    }

    /// Between the audio's going in and the note's failing, something else has put its own file
    /// under that name: what is taken back is only what the stop made.
    func testWhatIsTakenBackIsTheCallsOwn() async throws {
        let mac = try Mac(root)
        let month = mac.folder.appendingPathComponent("2026/11")
        let file = month.appendingPathComponent("attachments/2026-11-25 14.02 Zoom.m4a")
        mac.notetaker.reached = { step in
            guard step == .kept, FileManager.default.fileExists(atPath: file.path) else { return }
            try? Data("theirs".utf8).write(to: file)
            try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: month.path)
        }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: month.path) }
        try await mac.start(folder: mac.folder)
        mac.play(1)
        let outcome = await mac.stop()
        XCTAssertTrue(outcome.waits)
        XCTAssertEqual(try Data(contentsOf: file), Data("theirs".utf8))
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
    }

    /// The note in the folder is no longer one the app may write over — its front matter broken
    /// by hand, or called final while the call runs: it is left as it is, and the call waits.
    func testANoteTheAppMayNotWriteOver() async throws {
        for (index, edit) in [("app: Zoom", "# app"), ("status: recording", "status: final"), ("schema: 1", "schema: 9")].enumerated() {
            let mac = try Mac(root.appendingPathComponent("\(index)"))
            try await mac.start(folder: mac.folder)
            let url = mac.folder.appendingPathComponent("\(place).md")
            try await mac.noteWritten(url)
            let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: edit.0, with: edit.1)
            try Data(text.utf8).write(to: url)
            mac.play(1)
            let outcome = await mac.stop()
            XCTAssertTrue(outcome.waits)
            XCTAssertEqual(outcome.state, .final)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), text)
            let moved = try await mac.notetaker.move(outcome.id, to: mac.folder, choices: mac.choices)
            XCTAssertEqual(moved.lastPathComponent, "2026-11-25 14.02 Zoom 2.md")
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), text)
        }
    }

    /// The folder went out of reach with words of the user's in the note there: the move writes
    /// into that note and keeps them. Words written into the waiting one too go with it, to a
    /// note of its own.
    func testTheUsersWordsOnBothSidesOfAMove() async throws {
        for alsoWaiting in [false, true] {
            let mac = try Mac(root.appendingPathComponent("\(alsoWaiting)"))
            try await mac.start(folder: mac.folder)
            let url = mac.folder.appendingPathComponent("\(place).md"), away = mac.root.appendingPathComponent("Away")
            try await mac.noteWritten(url)
            try Data((try String(contentsOf: url, encoding: .utf8) + "\nMine, there.\n").utf8).write(to: url)
            try FileManager.default.moveItem(at: mac.folder, to: away)
            mac.play(1)
            let outcome = await mac.stop()
            if alsoWaiting {
                let waiting = try XCTUnwrap(outcome.note)
                try Data((try String(contentsOf: waiting, encoding: .utf8) + "\nMine, here.\n").utf8).write(to: waiting)
            }
            try FileManager.default.moveItem(at: away, to: mac.folder)
            let moved = try await mac.notetaker.move(outcome.id, to: mac.folder, choices: mac.choices)
            XCTAssertEqual(try mac.files(".md").count, alsoWaiting ? 2 : 1)
            XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("\nMine, there.\n"))
            XCTAssertTrue(try String(contentsOf: moved, encoding: .utf8).contains(alsoWaiting ? "\nMine, here.\n" : "\nMine, there.\n"))
            XCTAssertEqual(try mac.note(moved).status, .final)
        }
    }

    /// Words written while the recording is copied: into the note in the folder, they are kept by the
    /// move; into the one that waits, they keep it waiting, and the next move takes them along.
    func testWordsWrittenWhileANoteMoves() async throws {
        for isWaiting in [false, true] {
            let mac = try Mac(root.appendingPathComponent("\(isWaiting)")), once = Once()
            try await mac.start(folder: mac.folder)
            let url = mac.folder.appendingPathComponent("\(place).md"), away = mac.root.appendingPathComponent("Away")
            try await mac.noteWritten(url)
            if isWaiting { try FileManager.default.removeItem(at: url) }
            try FileManager.default.moveItem(at: mac.folder, to: away)
            mac.play(1)
            let outcome = await mac.stop(), waiting = try XCTUnwrap(outcome.note), edited = isWaiting ? waiting : url
            try FileManager.default.moveItem(at: away, to: mac.folder)
            mac.notetaker.reached = { step in
                guard step == .audioMoved, once.isFirst(), let text = try? String(contentsOf: edited, encoding: .utf8) else { return }
                try? Data((text + "\nMine, just now.\n").utf8).write(to: edited)
            }
            if isWaiting {
                do {
                    _ = try await mac.notetaker.move(outcome.id, to: mac.folder, choices: mac.choices)
                    XCTFail("moved without the words")
                } catch {}
                XCTAssertTrue(try String(contentsOf: waiting, encoding: .utf8).contains("\nMine, just now.\n"))
                XCTAssertEqual(try mac.files(".md").count, 1, "no copy is left")
                XCTAssertEqual(try mac.files(".m4a").count, 1)
            }
            let moved = try await mac.notetaker.move(outcome.id, to: mac.folder, choices: mac.choices)
            XCTAssertTrue(try String(contentsOf: moved, encoding: .utf8).contains("\nMine, just now.\n"), "\(isWaiting)")
            XCTAssertEqual(try mac.files(".md").count, 1, "\(isWaiting)")
            XCTAssertEqual(try mac.files(".m4a").count, 1, "\(isWaiting)")
        }
    }

    /// A `live` note that waited is moved with its journal: the next launch finds both where
    /// they are now, and making it final writes there.
    func testALiveNoteMovedIsFoundWhereItWent() async throws {
        for audio in [NoteAudio.attachmentsFolder, .deleteWhenFinal] {
            let mac = try Mac(root.appendingPathComponent(audio.rawValue), audio: audio)
            try await mac.start(folder: nil)
            mac.play(2)
            mac.session.stop()
            try await mac.notetaker.outcomeThenBackToLive(mac)
            let id = mac.session.start.id
            let moved = try await mac.notetaker.move(id, to: mac.folder, choices: mac.choices)
            let found = await (try mac.relaunched()).recover(choices: mac.choices)
            XCTAssertEqual(found.map(\.state), [.live])
            XCTAssertEqual(found.first?.note, moved)
            XCTAssertEqual(found.first?.waits, false)
            XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(found.first?.audio)), mac.recorded)
            XCTAssertEqual(mac.encoder.encodings, audio == .deleteWhenFinal ? 1 : 2)
            try await mac.notetaker.finish(id, choices: mac.choices)
            XCTAssertEqual(try mac.note(moved).status, .final)
            XCTAssertEqual(try mac.files(".md").count, 1)
            XCTAssertEqual(try mac.files(".m4a").count, audio == .deleteWhenFinal ? 0 : 1)
            XCTAssertEqual(try mac.files(".jsonl"), [])
        }
    }

    /// A note moved while its audio is still only in the journal: the recovery that saves the
    /// audio puts it beside the note, where that is now.
    func testANoteMovedBeforeItsAudioIsSaved() async throws {
        let mac = try Mac(root)
        mac.encoder.fault = .throwing
        try await mac.start(folder: nil)
        mac.play(2)
        let outcome = await mac.stop()
        XCTAssertEqual(outcome.state, .unsaved(.encoderFailed))
        XCTAssertTrue(outcome.waits)
        let moved = try await mac.notetaker.move(outcome.id, to: mac.folder, choices: mac.choices)
        mac.encoder.fault = .none
        let found = await mac.notetaker.recover(choices: mac.choices)
        XCTAssertEqual(found.first?.note, moved)
        XCTAssertEqual(try mac.files(".m4a"), ["Notes/2026/11/attachments/2026-11-25 14.02 Zoom.m4a"])
        XCTAssertEqual(try mac.note(moved).note?.audio, "[[2026-11-25 14.02 Zoom.m4a]]")
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(found.first?.audio)), mac.recorded)
    }

    /// The page's list has a call once the app is done with it, marked while its note waits, and
    /// never as its own note tells it meanwhile. The note's place is known all along.
    func testACallIsListedOnceItIsSaved() async throws {
        let mac = try Mac(root)
        func listing() async throws -> CallListing {
            let found = await mac.notetaker.calls(in: mac.folder)
            return try XCTUnwrap(found)
        }
        try await mac.start(folder: mac.folder)
        let note = mac.folder.appendingPathComponent("\(place).md")
        try await mac.noteWritten(note)
        mac.play(90)
        var list = try await listing()
        XCTAssertEqual(list.calls, [])
        XCTAssertEqual(list.atWork.mapValues(\.path), [mac.session.start.id: note.path])
        _ = await mac.stop()
        list = try await listing()
        XCTAssertEqual(list.atWork, [:])
        XCTAssertEqual(list.calls.map(\.state), [.final])
        XCTAssertEqual(list.calls.map(\.lasted), [90])
        XCTAssertEqual(list.calls.map(\.isWaiting), [false])

        try await mac.start(folder: nil)
        mac.play(1)
        let outcome = await mac.stop()
        list = try await listing()
        XCTAssertEqual(list.calls.filter(\.isWaiting).map(\.call), [outcome.id])
        _ = await mac.notetaker.moveWaitingNotes(to: mac.folder, choices: mac.choices)
        list = try await listing()
        XCTAssertEqual(list.calls.map(\.isWaiting), [false, false])
    }

    /// A call that begins while the page is reading a large folder, and has gone unanswered there,
    /// asks that folder its one question and has it.
    func testACallBegunWhileTheListIsReadHasItsFolder() async throws {
        let mac = try Mac(root), answer = DispatchSemaphore(value: 0), turns = Nth(60), asked = Calls()
        for number in 0..<100 { try Data("# A page\n".utf8).write(to: mac.folder.appendingPathComponent("\(number).md")) }
        mac.notetaker.listStep = 0
        mac.notetaker.listPatience = 0.05
        mac.notetaker.folderAsked = {
            asked.add()
            if turns.isIt() { answer.wait() }
        }
        let list = await mac.notetaker.calls(in: mac.folder)
        XCTAssertEqual(list?.answer, .silent)
        XCTAssertEqual(asked.count, 60)
        try await mac.start(folder: mac.folder)
        XCTAssertEqual(asked.count, 61)
        XCTAssertEqual(mac.session.start.folder, mac.folder)
        answer.signal()
        mac.play(1)
        let outcome = await mac.stop()
        XCTAssertFalse(outcome.waits)
    }

    /// A call saved, or a note moved, while the list is being read is in neither state in it: what
    /// was read of it is out of date. It is known to have been at work, and the next reading has it.
    func testACallThatChangesWhileTheListIsRead() async throws {
        let mac = try Mac(root), old = mac.folder.appendingPathComponent("old.md")
        try Data("# A page\n".utf8).write(to: old)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: old.path)
        mac.notetaker.listStep = 0
        for folder in [mac.folder, nil] {
            try await mac.start(folder: folder)
            mac.play(1)
            if let folder { try await mac.noteWritten(folder.appendingPathComponent("\(place).md")) } else { _ = await mac.stop() }
            let id = mac.session.start.id, reached = DispatchSemaphore(value: 0), goOn = DispatchSemaphore(value: 0), turns = Nth(folder == nil ? 1 : 8)
            // Held at the first question, or at the one for the older file, the call's note read by then.
            mac.notetaker.folderAsked = { if turns.isIt() { reached.signal(); goOn.wait() } }
            let reading = Task { await mac.notetaker.calls(in: mac.folder) }
            let isHeld = await withCheckedContinuation { waiter in
                DispatchQueue.global().async { waiter.resume(returning: reached.wait(timeout: .now() + 10) == .success) }
            }
            XCTAssertTrue(isHeld, "the folder was not asked as often")
            if folder == nil {
                _ = await mac.notetaker.moveWaitingNotes(to: mac.folder, choices: mac.choices)
            } else {
                _ = await mac.stop()
            }
            goOn.signal()
            let found = await reading.value, listing = try XCTUnwrap(found)
            XCTAssertFalse(listing.calls.contains { $0.call == id })
            XCTAssertNotNil(listing.atWork[id])
            mac.notetaker.folderAsked = {}
            let next = await mac.notetaker.calls(in: mac.folder)
            XCTAssertEqual(next?.calls.first { $0.call == id }?.state, .final)
            XCTAssertEqual(next?.atWork, [:])
        }
    }

    /// Every note that waited goes into the folder chosen; one that cannot stops none of the
    /// others, and is still there to be tried again.
    func testAllThatWaitAreMoved() async throws {
        let mac = try Mac(root)
        // The stuck one has its turn first, whatever ids they were given.
        let outcomes = try await waiting(3, on: mac)
        let stuck = outcomes[0], good = outcomes[1...]
        let text = try Data(contentsOf: XCTUnwrap(stuck.note))
        try Data("not a call's note any more".utf8).write(to: XCTUnwrap(stuck.note))

        let away = await mac.notetaker.moveWaitingNotes(to: root.appendingPathComponent("Away"), choices: mac.choices)
        XCTAssertEqual(away, Notetaker.Moved(left: Set(outcomes.map(\.id))))
        let moved = await mac.notetaker.moveWaitingNotes(to: mac.folder, choices: mac.choices)
        XCTAssertEqual(Set(moved.notes.keys), Set(good.map(\.id)))
        XCTAssertEqual(moved.left, [stuck.id])
        for (id, url) in moved.notes { XCTAssertEqual(try mac.note(url).id, id) }
        XCTAssertEqual(try mac.files(".m4a").filter { $0.hasPrefix("Notes") }.count, 2)
        var left = await mac.notetaker.waitingNotes()
        XCTAssertEqual(left.map(\.id), [stuck.id])

        try text.write(to: XCTUnwrap(stuck.note))
        let rest = await mac.notetaker.moveWaitingNotes(to: mac.folder, choices: mac.choices)
        XCTAssertEqual(Array(rest.notes.keys), [stuck.id])
        left = await mac.notetaker.waitingNotes()
        XCTAssertEqual(left, [])
    }

    /// Calls begun in one minute, recorded with no folder, in the order their notes are moved in.
    private func waiting(_ count: Int, on mac: Mac) async throws -> [CallOutcome] {
        var outcomes: [CallOutcome] = []
        for _ in 0..<count {
            try await mac.start(folder: nil)
            mac.play(1)
            outcomes.append(await mac.stop())
        }
        return outcomes.sorted { $0.id.uuidString.lowercased() < $1.id.uuidString.lowercased() }
    }

    /// Each call with a note and an audio file of its own, and nothing left over.
    private func assertEachHasItsOwn(_ ids: [UUID], _ mac: Mac, _ message: String = "", line: UInt = #line) throws {
        let notes = try mac.files(".md").filter { $0.hasPrefix("Notes") }.map { try mac.note(root.appendingPathComponent($0)) }
        XCTAssertEqual(Set(notes.compactMap(\.id)), Set(ids), message, line: line)
        XCTAssertEqual(notes.count, ids.count, message, line: line)
        let audio = try mac.files(".m4a").filter { $0.hasPrefix("Notes") }.map { ($0 as NSString).lastPathComponent }
        XCTAssertEqual(audio.sorted(), notes.compactMap(\.audioFile).sorted(), message, line: line)
        XCTAssertEqual(try mac.files("").filter { $0.hasSuffix(".partial") }, [], message, line: line)
    }

    /// Two that move at once — a folder chosen while another call is being saved — have their
    /// turns, so that two calls of one minute keep two notes; and a note both move is one note.
    func testMovesTakeTurns() async throws {
        let mac = try Mac(root)
        let calls = try await waiting(3, on: mac), notetaker = mac.notetaker, folder = mac.folder, choices = mac.choices
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), once = Once()
        // The first mover is held where it has chosen the note's name and is copying the audio.
        notetaker.reached = { if $0 == .staged, once.isFirst() { held.signal(); release.wait() } }
        let first = Task { try await notetaker.move(calls[0].id, to: folder, choices: choices) }
        await withCheckedContinuation { waiter in DispatchQueue.global().async { held.wait(); waiter.resume() } }
        let left = await notetaker.waitingNotes()
        XCTAssertEqual(left.map(\.id), calls[1...].map(\.id), "one on its way is not waiting any more")

        let all = Task { await notetaker.moveWaitingNotes(to: folder, choices: choices) }
        let again = Task { try await notetaker.move(calls[1].id, to: folder, choices: choices) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(try mac.files(".md").filter { $0.hasPrefix("Notes") }, [])
        XCTAssertTrue(notetaker.isMoving)
        release.signal()
        let moved = await all.value, url = try await again.value
        _ = try await first.value
        XCTAssertEqual(moved.left, [])
        XCTAssertEqual(moved.notes[calls[1].id], url)
        XCTAssertFalse(notetaker.isMoving)
        try assertEachHasItsOwn(calls.map(\.id), mac)
        // An outcome from before the move says where the note is now.
        XCTAssertEqual(notetaker.asItIs(calls[1]).note, url)
        XCTAssertFalse(notetaker.asItIs(calls[1]).waits)
    }

    /// A name that something takes between the look and the write is left to it, by a move, and
    /// by a session writing its first note, with no lane between them to rely on.
    func testANameTakenAtTheLastMomentIsNotWrittenOver() async throws {
        let mac = try Mac(root)
        let call = try await waiting(1, on: mac)[0], taken = mac.folder.appendingPathComponent("\(place).md"), once = Once()
        mac.notetaker.reached = { if $0 == .audioMoved, once.isFirst() { try? Data("mine".utf8).write(to: taken) } }
        let moved = try await mac.notetaker.move(call.id, to: mac.folder, choices: mac.choices)
        XCTAssertEqual(moved.lastPathComponent, "2026-11-25 14.02 Zoom 2.md")
        XCTAssertEqual(try String(contentsOf: taken, encoding: .utf8), "mine")
        XCTAssertEqual(try mac.files(".m4a"), ["Notes/2026/11/attachments/2026-11-25 14.02 Zoom 2.m4a"])
        XCTAssertEqual(try mac.files("").filter { $0.hasSuffix(".partial") }, [])

        // Two apps over one folder, a move in one against a call's first writes in the other.
        for round in 0..<25 {
            let root = root.appendingPathComponent("\(round)")
            let mac = try Mac(root), other = try Mac(root.appendingPathComponent("Other"))
            let waits = try await waiting(1, on: mac)[0]
            let move = Task { try await mac.notetaker.move(waits.id, to: mac.folder, choices: mac.choices) }
            try await other.start(folder: mac.folder)
            other.play(1)
            let outcome = await other.stop(), url = try await move.value
            XCTAssertEqual(try mac.note(url).id, waits.id, "round \(round)")
            XCTAssertEqual(try mac.note(outcome.note).id, outcome.id, "round \(round)")
        }
    }

    /// The same for a session: its first note is claimed and not written over what came between.
    func testASessionsFirstNoteIsNotWrittenOverAnother() async throws {
        let mac = try Mac(root), taken = mac.folder.appendingPathComponent("\(place).md"), once = Once()
        mac.notetaker.beforeClaim = { if once.isFirst() { try? Data("mine".utf8).write(to: taken) } }
        try await mac.start(folder: mac.folder)
        mac.play(1)
        let outcome = await mac.stop()
        XCTAssertEqual(try String(contentsOf: taken, encoding: .utf8), "mine")
        XCTAssertTrue(outcome.waits)
        XCTAssertEqual(try mac.note(outcome.note).id, outcome.id)
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
    }

    /// A name is taken by what is at it: a link that leads nowhere, or round to itself, as much as
    /// a file. Found by a move, at a start, at the audio's name, and at the last moment.
    func testALinkThatLeadsNowhereHasItsName() async throws {
        let files = FileManager.default
        for (index, target) in ["gone", "2026-11-25 14.02 Zoom.md"].enumerated() {
            let mac = try Mac(root.appendingPathComponent("\(index)")), note = mac.folder.appendingPathComponent("\(place).md")
            let call = try await waiting(1, on: mac)[0]
            try files.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(atPath: note.path, withDestinationPath: target)
            let moved = try await mac.notetaker.move(call.id, to: mac.folder, choices: mac.choices)
            XCTAssertEqual(moved.lastPathComponent, "2026-11-25 14.02 Zoom 2.md")
            try await mac.start(folder: mac.folder)
            mac.play(1)
            let outcome = await mac.stop()
            XCTAssertEqual(outcome.note?.lastPathComponent, "2026-11-25 14.02 Zoom 3.md")
            XCTAssertFalse(outcome.waits)
            XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: note.path), target)
        }

        let mac = try Mac(root.appendingPathComponent("audio")), call = try await waiting(1, on: mac)[0]
        let audio = mac.folder.appendingPathComponent("2026/11/attachments/2026-11-25 14.02 Zoom.m4a")
        try files.createDirectory(at: audio.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createSymbolicLink(atPath: audio.path, withDestinationPath: "gone")
        let moved = try await mac.notetaker.move(call.id, to: mac.folder, choices: mac.choices)
        XCTAssertEqual(try mac.note(moved).audioFile, "2026-11-25 14.02 Zoom 2.m4a")
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: audio.path), "gone")
    }

    /// A name that is free to every look and taken at every claim ends the move: each turn would
    /// copy the recording again, with every other move behind it.
    func testANameThatIsNeverToBeHadEndsTheMove() async throws {
        let mac = try Mac(root), call = try await waiting(1, on: mac)[0], note = mac.folder.appendingPathComponent("\(place).md")
        let before = try Mac.tree(mac.support), turns = Turns()
        // There at each claim and gone by the next look, which comes after the audio is taken back.
        mac.notetaker.beforeClaim = { turns.add(); try? Data("theirs".utf8).write(to: note) }
        mac.notetaker.nameLost = { try? FileManager.default.removeItem(at: note) }
        do {
            _ = try await mac.notetaker.move(call.id, to: mac.folder, choices: mac.choices)
            XCTFail("moved")
        } catch {}
        XCTAssertEqual(turns.count, 1)
        XCTAssertEqual(try Mac.tree(mac.support), before)
        XCTAssertEqual(try mac.files(".m4a").filter { $0.hasPrefix("Notes") }, [])
    }

    /// When the note cannot be written after its audio, a move takes the audio back.
    func testAMoveWhoseNoteFailsLeavesNoAudio() async throws {
        let mac = try Mac(root), call = try await waiting(1, on: mac)[0], before = try Mac.tree(mac.support)
        let month = mac.folder.appendingPathComponent("2026/11")
        func allow(_ mode: Int) { try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: month.path) }
        mac.notetaker.reached = { if $0 == .audioMoved { try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: month.path) } }
        defer { allow(0o755) }
        do {
            _ = try await mac.notetaker.move(call.id, to: mac.folder, choices: mac.choices)
            XCTFail("moved")
        } catch {}
        allow(0o755)
        XCTAssertEqual(try mac.files(".m4a").filter { $0.hasPrefix("Notes") }, [])
        XCTAssertEqual(try Mac.tree(mac.support), before)
    }

    /// The app killed at every step of a move, and started again: one note, linked to its own
    /// audio, nothing waiting and nothing of the user's changed, whether the launch comes first
    /// or the user asks again at once. A `final` note has no journal, a `live` one does; the
    /// user's own file may have the audio's name.
    func testKilledAtEveryStepOfAMove() async throws {
        let theirs = Data("theirs".utf8), mine = "2026/11/attachments/2026-11-25 14.02 Zoom.m4a"
        for live in [false, true] {
            for isTaken in [false, true] {
                let here = root.appendingPathComponent("\(live) \(isTaken)"), mac = try Mac(here.appendingPathComponent("disk"))
                try await mac.start(folder: nil)
                mac.play(1)
                if live { mac.encoder.fault = .throwing }
                let id = await mac.stop().id
                mac.encoder.fault = .none
                if live { _ = await mac.notetaker.recover(choices: mac.choices) }
                let file = mac.folder.appendingPathComponent(mine)
                if isTaken {
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try theirs.write(to: file)
                }
                let snapshots = try Snapshots(disk: mac.root, store: here.appendingPathComponent("snapshots"))
                mac.notetaker.reached = { snapshots.take("\($0)") }
                _ = try await mac.notetaker.move(id, to: mac.folder, choices: mac.choices)
                let whole = try Mac.tree(mac.folder)
                XCTAssertEqual(snapshots.all.count, live ? 7 : 6)
                for (name, url) in snapshots.all {
                    for launchFirst in [true, false] {
                        let point = "\(live ? "live" : "final"), taken=\(isTaken), \(name), launch first=\(launchFirst)"
                        try snapshots.restore(url)
                        let again = try mac.relaunched()
                        func launch() async { _ = await again.recover(choices: mac.choices); await again.cleared() }
                        if launchFirst { await launch() }
                        let waits = await again.waitingNotes()
                        XCTAssertEqual(waits.isEmpty, ["movedNoteDeleted", "movedAudioDeleted"].contains(name), point)
                        for note in waits { _ = try await again.move(note.id, to: mac.folder, choices: mac.choices) }
                        if !launchFirst { await launch() }

                        let notes = try mac.files(".md")
                        XCTAssertEqual(notes.count, 1, point)
                        let note = mac.root.appendingPathComponent(try XCTUnwrap(notes.first)), reading = try mac.note(note)
                        XCTAssertEqual(reading.id, id, point)
                        let audio = note.deletingLastPathComponent().appendingPathComponent("attachments/\(try XCTUnwrap(reading.audioFile))")
                        XCTAssertEqual(try FakeEncoder.file(audio), mac.recorded, point)
                        if isTaken { XCTAssertEqual(try Data(contentsOf: file), theirs, point) }
                        XCTAssertEqual(try mac.files("").filter { $0.hasPrefix("Support/Waiting/") }, ["Support/Waiting/"], point)
                        XCTAssertEqual(Set(try Mac.tree(mac.folder).keys), Set(whole.keys), point)
                    }
                }
            }
        }
    }

    /// What waited of a moved note's audio goes only for a copy that is there.
    func testASpareCopyStaysUntilTheOtherIsSeen() async throws {
        let mac = try Mac(root), call = try await waiting(1, on: mac)[0]
        let snapshots = try Snapshots(disk: mac.root, store: root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-snapshots"))
        defer { try? FileManager.default.removeItem(at: snapshots.store) }
        mac.notetaker.reached = { if $0 == .movedNoteDeleted { snapshots.take("\($0)") } }
        _ = try await mac.notetaker.move(call.id, to: mac.folder, choices: mac.choices)
        try snapshots.restore(XCTUnwrap(snapshots.all.first).url)
        let away = root.appendingPathComponent("Away"), again = try mac.relaunched()
        try FileManager.default.moveItem(at: mac.folder, to: away)
        _ = await again.recover(choices: mac.choices)
        await again.cleared()
        XCTAssertEqual(try mac.files(".m4a").filter { $0.hasPrefix("Support") }.count, 1)
        try FileManager.default.moveItem(at: away, to: mac.folder)
        _ = await again.recover(choices: mac.choices)
        await again.cleared()
        XCTAssertEqual(try mac.files("").filter { $0.hasPrefix("Support/Waiting/") }, ["Support/Waiting/"])
    }

    /// A call saved only at a second attempt, its note moved before and its folder away since,
    /// waits where the recovery says.
    func testAPlaceIsForgottenWhenTheCallIsSettledAgain() async throws {
        let mac = try Mac(root)
        mac.encoder.fault = .throwing
        try await mac.start(folder: nil)
        mac.play(1)
        let first = await mac.stop()
        _ = try await mac.notetaker.move(first.id, to: mac.folder, choices: mac.choices)
        try FileManager.default.moveItem(at: mac.folder, to: root.appendingPathComponent("Away"))
        mac.encoder.fault = .none
        let found = await mac.notetaker.recover(choices: mac.choices), outcome = try XCTUnwrap(found.first)
        XCTAssertTrue(outcome.waits)
        let placed = await mac.notetaker.placed(outcome, of: mac.session, folder: nil, choices: mac.choices)
        XCTAssertEqual(placed, outcome)
    }

    /// However many folders let a question go unanswered, the limit holds; and one that has is
    /// asked nothing until it answers.
    func testTheLimitOnAnAnswerHolds() async throws {
        let release = DispatchSemaphore(value: 0), asked = Turns(), folders = (0..<100).map { root.appendingPathComponent("\($0)") }
        await withTaskGroup(of: Int?.self) { group in
            for folder in folders {
                group.addTask { await Notetaker.answer(of: folder, within: 0.05) { release.wait(); return 1 } }
            }
            for await answer in group { XCTAssertNil(answer) }
        }
        let began = Date()
        let again = await Notetaker.answer(of: folders[0], within: 5) { asked.add(); return 1 }
        XCTAssertNil(again)
        XCTAssertEqual(asked.count, 0)
        XCTAssertLessThan(Date().timeIntervalSince(began), 1)
        for _ in folders { release.signal() }
        var answer: Int?
        for _ in 0..<200 where answer == nil {
            try await Task.sleep(for: .milliseconds(10))
            answer = await Notetaker.answer(of: folders[0], within: 5) { 1 }
        }
        XCTAssertEqual(answer, 1, "it is asked again once it has answered")
    }

    /// Consent holds a start up for as long as it stands: nothing is recorded and nothing is on
    /// the disk until the yes, and a no leaves it so. Where it is not due nobody is asked.
    func testConsentHoldsUpAStart() async throws {
        let mac = try Mac(root), asked = Turns(), disk = try Mac.tree(root)
        func start(_ stored: [String: Any], _ answer: Bool) async throws -> CallSession? {
            try await mac.notetaker.start(app: "Zoom", settings: { NotetakerSettings { stored[$0] } }, consents: {
                asked.add()
                XCTAssertFalse(mac.notetaker.isRecording)
                XCTAssertEqual(try? Mac.tree(self.root), disk)
                return answer
            }, microphone: mac.microphone, call: mac.call)
        }
        let no = try await start([:], false)
        XCTAssertNil(no)
        XCTAssertFalse(mac.notetaker.isRecording)
        XCTAssertEqual(try Mac.tree(root), disk)
        mac.session = try await start([:], true)
        XCTAssertEqual(mac.session.phase, .recording)
        XCTAssertEqual(asked.count, 2)
        _ = await mac.stop()
        mac.session = try await start([SettingsKeys.consentGiven: true], false)
        XCTAssertEqual(mac.session.phase, .recording)
        XCTAssertEqual(asked.count, 2)
        _ = await mac.stop()
    }

    /// Nothing that waits is deleted before what was made of it has been read back.
    func testACopyThatIsNotWholeCostsNothing() async throws {
        for (index, spoiled) in ["\(place).md", "2026/11/attachments/2026-11-25 14.02 Zoom.m4a"].enumerated() {
            let mac = try Mac(root.appendingPathComponent("\(index)"))
            let call = try await waiting(1, on: mac)[0], before = try Mac.tree(mac.support)
            let url = mac.folder.appendingPathComponent(spoiled)
            mac.notetaker.reached = { if $0 == .noteMoved { try? Data("half".utf8).write(to: url) } }
            do {
                _ = try await mac.notetaker.move(call.id, to: mac.folder, choices: mac.choices)
                XCTFail("moved with its \(spoiled) spoiled")
            } catch {}
            XCTAssertEqual(try Mac.tree(mac.support), before)
        }
    }

    /// The note of a call that began with no folder goes into one chosen since, once it is saved.
    func testACallGoesIntoAFolderChosenMeanwhile() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: nil)
        mac.play(1)
        let outcome = await mac.stop()
        let stays = await mac.notetaker.placed(outcome, of: mac.session, folder: nil, choices: mac.choices)
        XCTAssertEqual(stays, outcome)
        let refused = await mac.notetaker.placed(outcome, of: mac.session, folder: root.appendingPathComponent("Away"), choices: mac.choices)
        XCTAssertEqual(refused, outcome, "still where it waited, and said so")
        let placed = await mac.notetaker.placed(outcome, of: mac.session, folder: mac.folder, choices: mac.choices)
        XCTAssertEqual(placed.note, mac.folder.appendingPathComponent("\(place).md"))
        XCTAssertFalse(placed.waits)

        var waits = outcome
        XCTAssertTrue(waits.goes(into: mac.folder, chosenAtStart: nil))
        XCTAssertFalse(waits.goes(into: nil, chosenAtStart: nil))
        XCTAssertFalse(waits.goes(into: mac.folder, chosenAtStart: mac.folder), "it waits for its own folder, and for the user")
        waits.state = .unsaved(.encoderFailed)
        XCTAssertFalse(waits.goes(into: mac.folder, chosenAtStart: nil))
        waits = placed
        XCTAssertFalse(waits.goes(into: mac.folder, chosenAtStart: nil))
    }

    /// A folder that does not answer holds a start up for so long and no longer. The call waits
    /// as with a folder that is away, and the folder is not asked again by the session.
    func testAFolderThatDoesNotAnswer() async throws {
        let mac = try Mac(root), answer = DispatchSemaphore(value: 0)
        defer { answer.signal() }
        mac.notetaker.folderAsked = { answer.wait() }
        mac.notetaker.folderPatience = 0.05
        let settings = NotetakerSettings { [SettingsKeys.notesFolder: mac.folder.path][$0] }
        mac.session = try await mac.notetaker.start(app: "Zoom", settings: { settings }, consents: { true }, microphone: mac.microphone, call: mac.call)
        XCTAssertNil(mac.session.start.folder)
        XCTAssertEqual(mac.session.chosenFolder?.path, mac.folder.path)
        XCTAssertTrue(mac.session.beganWithoutItsFolder)
        mac.play(2)
        let outcome = await mac.stop()
        XCTAssertEqual(outcome.state, .final)
        XCTAssertTrue(outcome.waits)
        XCTAssertFalse(outcome.goes(into: mac.folder, chosenAtStart: mac.session.chosenFolder))
        XCTAssertEqual(try FakeEncoder.file(XCTUnwrap(outcome.audio)), mac.recorded)
        XCTAssertEqual(try mac.files(".md").filter { $0.hasPrefix("Notes") }, [])
    }

    /// While the folder is being asked there is a start already: a second is refused, and a sleep
    /// ends it.
    func testAStartIsOneFromTheFirstMoment() async throws {
        let mac = try Mac(root), asked = DispatchSemaphore(value: 0), answer = DispatchSemaphore(value: 0)
        mac.notetaker.folderAsked = { asked.signal(); answer.wait() }
        mac.notetaker.folderPatience = 60
        try FileManager.default.createDirectory(at: mac.folder.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let settings = NotetakerSettings { [SettingsKeys.notesFolder: mac.folder.path][$0] }
        let start = Task { try await mac.notetaker.start(app: "Zoom", settings: { settings }, consents: { true }, microphone: mac.microphone, call: mac.call) }
        await withCheckedContinuation { waiter in DispatchQueue.global().async { asked.wait(); waiter.resume() } }
        XCTAssertTrue(mac.notetaker.isRecording)
        do {
            try await mac.start(folder: nil)
            XCTFail("a second start")
        } catch { XCTAssertEqual(error as? CallStartError, .recording) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { answer.signal() }
        mac.notetaker.stopBeforeSleep(limit: 30)
        let begun = try await start.value, session = try XCTUnwrap(begun)
        XCTAssertEqual(session.phase, .ended)
        XCTAssertEqual(session.ending, .sleep)
        let outcome = await mac.notetaker.outcome(of: session)
        XCTAssertEqual(outcome.note, mac.folder.appendingPathComponent("\(place).md"))
        XCTAssertEqual(session.keeping.choices.style, .obsidian, "the style is the folder's, asked within the start")
    }

    /// A move cut short by a crash once the copies are made is made again without doubling them.
    func testAMoveMadeAgainAfterACrash() async throws {
        let mac = try Mac(root)
        try await mac.start(folder: nil)
        mac.play(1)
        let outcome = await mac.stop()
        let waiting = mac.support.appendingPathComponent("Waiting"), copy = root.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: waiting, to: copy)
        let first = try await mac.notetaker.move(outcome.id, to: mac.folder, choices: mac.choices)
        let notes = try Mac.tree(mac.folder)
        for withNote in [true, false] {
            try FileManager.default.removeItem(at: waiting)
            try FileManager.default.copyItem(at: copy, to: waiting)
            if !withNote { try FileManager.default.removeItem(at: first) }
            let again = try await mac.notetaker.move(outcome.id, to: mac.folder, choices: mac.choices)
            XCTAssertEqual(again, first)
            XCTAssertEqual(try Mac.tree(mac.folder), notes)
        }
    }
}

private extension Notetaker {
    /// Returns once what a launch clears away behind the recovery is cleared.
    func cleared() async {
        await withCheckedContinuation { waiter in clearing.async { waiter.resume() } }
    }

    /// Waits for the call to be saved, then puts its journal back as a crash before the last
    /// step would leave it, and recovers it, so that the note is `live` as after a crash.
    func outcomeThenBackToLive(_ mac: Mac) async throws {
        let outcome = await outcome(of: mac.session)
        guard outcome.state == .final else { return }
        let writer = try CallJournalWriter(directory: mac.journal, start: mac.session.start)
        for (track, runs) in [(CallTrack.microphone, mac.recorded.microphone), (.call, mac.recorded.call)] {
            for run in runs {
                try Array(repeating: run.value, count: run.count).withUnsafeBufferPointer { try writer.append($0, to: track) }
            }
        }
        writer.close()
        try FileManager.default.removeItem(at: mac.support.appendingPathComponent("Waiting"))
        _ = await recover(choices: mac.choices)
    }
}

// MARK: - What the page shows (NotetakerPageModel.swift)

/// Holds whoever asks the folder, from a chosen moment on.
private final class Gate: @unchecked Sendable {
    private let lock = NSCondition()
    private var isShut = false
    private var asked = 0

    var count: Int { lock.withLock { asked } }
    func shut() { lock.withLock { isShut = true } }
    func open() { lock.withLock { isShut = false; lock.broadcast() } }
    func pass() {
        lock.lock()
        defer { lock.unlock() }
        asked += 1
        while isShut { lock.wait() }
    }
}

@MainActor
final class NotetakerPageModelTests: XCTestCase {
    private var root: URL!
    private var mac: Mac!
    private var page: NotetakerPageModel!
    private var folder: URL?
    private let gate = Gate()

    override func setUp() async throws {
        root = temporaryRoot()
        mac = try Mac(root)
        folder = mac.folder
        page = NotetakerPageModel(mac.notetaker, folder: { [unowned self] in folder })
        mac.notetaker.folderAsked = { [gate] in gate.pass() }
    }

    override func tearDown() async throws {
        gate.open()
        try? FileManager.default.removeItem(at: root)
    }

    /// Waits for what has to come by itself, looking all the while that each of `calls` is on the
    /// page once: in hand or in the list, and never in neither or in both.
    private func until(_ what: String, once calls: [UUID] = [], _ isSo: () -> Bool, line: UInt = #line) async throws {
        let end = Date(timeIntervalSinceNow: 20)
        while true {
            for call in calls {
                let rows = page.callsInHand.filter { $0.id == call }.count + (page.listing?.of(folder)?.calls.filter { $0.call == call }.count ?? 0)
                XCTAssertEqual(rows, 1, "rows of the call, before: \(what)", line: line)
            }
            if isSo() { return }
            guard Date() < end else { return XCTFail("never: \(what)", line: line) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private func begin() async throws -> UUID {
        try await mac.start(folder: mac.folder)
        page.took(mac.session)
        await mac.session.notesWritten()
        mac.play(90)
        return mac.session.start.id
    }

    private var listed: [UUID: CallState] { Dictionary(page.listing?.of(folder)?.calls.map { ($0.call, $0.state) } ?? [], uniquingKeysWith: { a, _ in a }) }

    /// From its first second to the list, one row all the way.
    func testACallIsOnThePageOnceAllTheWay() async throws {
        page.isOpen = true
        let id = try await begin()
        page.read()
        try await until("it can be opened", once: [id]) { page.listing?.atWork[id] != nil }
        XCTAssertEqual(page.callsInHand.map(\.state), [.recording])
        page.refresh(stopping: mac.session)
        XCTAssertEqual(page.callsInHand.map(\.state), [.saving])
        let outcome = await mac.stop()
        page.saved(outcome)
        XCTAssertEqual(page.callsInHand.map(\.state), [.final])
        XCTAssertEqual(page.callsInHand.first?.details().hasSuffix(" · 2 min"), true, "90 s, rounded as in the list")
        page.read()
        try await until("the list has it", once: [id]) { page.callsInHand.isEmpty }
        XCTAssertEqual(listed, [id: .final])
    }

    /// With the folder silent after the save, the call is shown from what the app knows of it, over
    /// the list as it was, and both are read again by themselves once the folder has answered.
    func testACallSavedWhileTheFolderIsSilent() async throws {
        mac.notetaker.listPatience = 0.1
        page.isOpen = true
        let old = try await begin()
        await page.saved(mac.stop())
        page.read()
        try await until("the first is listed", once: [old]) { page.callsInHand.isEmpty }
        let id = try await begin()
        gate.shut()
        let outcome = await mac.stop()
        page.saved(outcome)
        page.read()
        try await until("the folder is given up", once: [old, id]) { page.listing?.answer == .silent }
        XCTAssertEqual(page.callsInHand.map(\.state), [.final])
        XCTAssertEqual(page.callsInHand.map(\.outcome?.note), [outcome.note])
        XCTAssertEqual(listed, [old: .final])
        // Asked for again before it has answered, it is given up at once and nothing is asked.
        let asked = gate.count
        page.isOpen = false
        page.isOpen = true
        try await until("it is given up again", once: [old, id]) { !page.isReading }
        XCTAssertEqual(gate.count, asked)
        mac.notetaker.listPatience = 30
        gate.open()
        try await until("the list is read by itself", once: [old, id]) { page.callsInHand.isEmpty }
        XCTAssertEqual(listed, [old: .final, id: .final])
        XCTAssertEqual(page.listing?.answer, .whole)
    }

    /// The same for a folder that is gone, which may never be read again.
    func testACallSavedWhileTheFolderIsAway() async throws {
        page.isOpen = true
        let id = try await begin()
        await page.saved(mac.stop())
        let away = root.appendingPathComponent("Away")
        try FileManager.default.moveItem(at: mac.folder, to: away)
        page.read()
        try await until("the folder is away", once: [id]) { page.listing?.answer == .away }
        XCTAssertEqual(page.callsInHand.map(\.state), [.final])
        try FileManager.default.moveItem(at: away, to: mac.folder)
        page.read()
        try await until("the list has it", once: [id]) { page.callsInHand.isEmpty }
    }

    /// Saved with the page closed, it is there as the page opens, before anything is read.
    func testACallSavedWithThePageClosed() async throws {
        page.isOpen = true
        let id = try await begin()
        page.read()
        try await until("read") { !page.isReading }
        page.isOpen = false
        await page.saved(mac.stop())
        page.read()
        XCTAssertFalse(page.isReading, "nothing is read for a page nobody looks at")
        gate.shut()
        page.isOpen = true
        try await until("the folder is being asked", once: [id]) { page.isReading }
        XCTAssertEqual(page.callsInHand.map(\.state), [.final])
        gate.open()
        try await until("the list has it", once: [id]) { page.callsInHand.isEmpty }
        XCTAssertEqual(listed, [id: .final])
    }

    /// A save that failed says so and is not being saved for ever; tried again, it is once more.
    func testACallThatCouldNotBeSaved() async throws {
        page.isOpen = true
        let id = try await begin(), session = mac.session!
        mac.encoder.fault = .throwing
        let outcome = await mac.stop()
        XCTAssertEqual(outcome.state, .unsaved(.encoderFailed))
        page.saved(outcome)
        XCTAssertEqual(page.callsInHand.map(\.state), [.unsaved])
        page.read()
        try await until("the list has its note", once: [id]) { page.callsInHand.isEmpty }
        XCTAssertEqual(listed, [id: .draft])

        page.took(session)
        XCTAssertEqual(page.callsInHand.map(\.state), [.saving])
        XCTAssertEqual(listed, [:])
        mac.encoder.fault = .none
        for outcome in await mac.notetaker.recover(choices: mac.choices) { page.saved(outcome) }
        page.read()
        try await until("the list has it again", once: [id]) { page.callsInHand.isEmpty }
        XCTAssertEqual(listed, [id: .draft], "a recovered call is live")
    }

    /// A note that waits is the list's whatever the folder says, and goes with its move.
    func testACallWhoseNoteWaits() async throws {
        mac.notetaker.listPatience = 0.1
        page.isOpen = true
        try await mac.start(folder: nil)
        page.took(mac.session)
        mac.play(1)
        let id = mac.session.start.id
        gate.shut()
        await page.saved(mac.stop())
        XCTAssertEqual(page.callsInHand.map(\.isWaiting), [true])
        page.read()
        try await until("the list has it", once: [id]) { page.callsInHand.isEmpty && page.listing?.answer == .silent }
        XCTAssertEqual(page.listing?.calls.map(\.isWaiting), [true])
        gate.open()
        _ = await mac.notetaker.moveWaitingNotes(to: mac.folder, choices: mac.choices)
        page.read()
        try await until("moved") { page.listing?.answer == .whole && page.listing?.calls.map(\.isWaiting) == [false] }
    }

    /// A whole list without the call answers for it only when it was read since the save: one that
    /// misses the note of a call being recorded leaves the call where it is.
    func testAListReadBeforeTheSaveAnswersForNothing() async throws {
        page.isOpen = true
        let id = try await begin()
        try FileManager.default.removeItem(at: mac.folder.appendingPathComponent("2026"))
        page.read()
        try await until("read without it", once: [id]) { page.listing?.answer == .whole && !page.isReading }
        XCTAssertEqual(page.listing?.atWork, [:])
        XCTAssertEqual(page.callsInHand.map(\.state), [.recording])
        await page.saved(mac.stop())
        page.read()
        try await until("the list has it", once: [id]) { page.callsInHand.isEmpty }
    }

    /// A saved call whose note is moved while the list is read is not in that list, whole as it is:
    /// it stays until the next.
    func testACallMovedWhileTheListIsRead() async throws {
        page.isOpen = true
        page.read()
        try await until("read") { page.listing?.answer == .whole && !page.isReading }
        try await mac.start(folder: nil)
        page.took(mac.session)
        mac.play(1)
        let id = mac.session.start.id
        await page.saved(mac.stop())
        let turns = Nth(1), reached = Calls(), held = DispatchSemaphore(value: 0)
        mac.notetaker.folderAsked = {
            reached.add()
            if turns.isIt() { held.wait() }
        }
        page.read()
        try await until("the folder is asked", once: [id]) { reached.count > 0 }
        _ = await mac.notetaker.moveWaitingNotes(to: mac.folder, choices: mac.choices)
        held.signal()
        try await until("read while it was moved", once: [id]) { !page.isReading }
        XCTAssertNotNil(page.listing?.atWork[id])
        XCTAssertEqual(page.callsInHand.map(\.id), [id])
        page.read()
        try await until("the list has it", once: [id]) { page.callsInHand.isEmpty }
        XCTAssertEqual(page.listing?.calls.map(\.isWaiting), [false])
    }

    /// Another folder is read at once, whatever the one before still owes.
    func testAnotherFolderWaitsForNothing() async throws {
        page.isOpen = true
        gate.shut()
        page.read()
        try await until("asked") { gate.count == 1 }
        let other = root.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        mac.notetaker.folderAsked = {}
        folder = other
        page.read()
        try await until("the other is listed") { page.listing?.folder == other && page.listing?.answer == .whole }
        gate.open()
        try await until("settled") { !page.isReading }
        XCTAssertEqual(page.listing?.folder, other)
    }

    /// However often the page is opened over a folder that hangs, it has one question with it, and
    /// a call begins in its folder and ends.
    func testThePageOpenedManyTimesOverAFolderThatHangs() async throws {
        let turns = Nth(1), asked = Calls(), held = DispatchSemaphore(value: 0)
        mac.notetaker.folderAsked = {
            asked.add()
            if turns.isIt() { held.wait() }
        }
        defer { held.signal() }
        for _ in 0..<100 {
            page.isOpen = true
            try await Task.sleep(for: .milliseconds(1))
            page.isOpen = false
        }
        page.isOpen = true
        XCTAssertEqual(asked.count, 1)
        let began = Date()
        try await mac.start(folder: mac.folder)
        XCTAssertEqual(mac.session.start.folder, mac.folder)
        XCTAssertEqual(asked.count, 2, "the start's own")
        mac.play(1)
        await mac.notetaker.stop()
        XCTAssertEqual(mac.session.phase, .ended)
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
    }

    /// A stop is made on a thread of its own, so questions that hold all of the shared queue's
    /// threads, whoever asked them, do not hold it.
    func testAStopWithTheSharedQueueFull() async throws {
        try await mac.start(folder: mac.folder)
        let held = DispatchSemaphore(value: 0), count = 200
        for _ in 0..<count { DispatchQueue.global(qos: .userInitiated).async { held.wait() } }
        let stopped = expectation(description: "stopped")
        Task {
            await mac.notetaker.stop()
            stopped.fulfill()
        }
        await fulfillment(of: [stopped], timeout: 10)
        for _ in 0..<count { held.signal() }
    }
}
