// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import os
import XCTest
@testable import SpeechTextCore

// MARK: - The journal a call is recorded to (CallJournal.swift)

final class CallJournalTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("CallJournalTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let start = CallJournalStart(id: UUID(uuidString: "6f1d2c4e-9a3b-4c57-8e21-0b5a7d3f9c10")!,
                                         started: NoteDate(text: "2026-11-25T14:02:17+02:00")!, app: "Zoom",
                                         title: "Weekly sync", audio: .attachmentsFolder,
                                         note: "2026/11/2026-11-25 14.02 Weekly sync.md")
    private let mine = CallLine(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, track: .microphone,
                                speaker: CallLine.user, start: 1, end: 2.5, text: "Hello,\nthere \"you\"", language: "en")
    private let theirs = CallLine(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, track: .call, speaker: 1,
                                  start: 2.5, end: 4, text: "Привіт", language: "uk", translation: "Hi")
    private let kept = URL(fileURLWithPath: "/Users/someone/Calls/2026/11/attachments/2026-11-25 14.02 Weekly sync.m4a")

    /// A small call: lines heard, one corrected by a person, a speaker named and unnamed, a
    /// mark, a line removed, the end and the stop.
    private var records: [CallJournalRecord] {
        var corrected = theirs
        corrected.text = "Привіт, усім"
        corrected.isEdited = true
        return [.start(start), .line(mine), .line(theirs), .speakerNamed(1, "Oksana"), .line(corrected),
                .mark(CallMark(.endSuspected, at: 3.5)), .speakerNamed(2, "Taras"), .lineRemoved(mine.id),
                .speakerNamed(1, nil), .ended(Date(timeIntervalSince1970: 1_795_610_823)), .stop(audio: kept)]
    }

    /// What the first `count` records say, worked out on its own, as the replay must.
    private func expected(_ count: Int) -> CallJournalReplay {
        var replay = CallJournalReplay()
        for record in records.prefix(count) {
            switch record {
            case .start(let start): replay.start = start
            case .line(let line):
                if let index = replay.lines.firstIndex(where: { $0.id == line.id }) { replay.lines[index] = line } else {
                    replay.lines.append(line)
                }
                replay.cut[line.track] = max(replay.cut[line.track] ?? 0, line.end)
            case .lineRemoved(let id): replay.lines.removeAll { $0.id == id }
            case .speakerNamed(let speaker, let name): replay.speakerNames[speaker] = name
            case .mark(let mark): replay.marks.append(mark)
            case .ended(let date): replay.ended = date
            case .stop(let audio): replay.stop = audio.map { .kept($0) } ?? .notKept
            }
        }
        return replay
    }

    private func encoded(_ records: [CallJournalRecord]) throws -> Data {
        try records.reduce(into: Data()) { $0.append(try CallJournal.encode($1)) }
    }

    func testEveryRecordReadsBackAsItWasWritten() throws {
        let replay = CallJournal.replay(records: try encoded(records), trackBytes: [:])
        var want = expected(records.count)
        want.samples = [.microphone: 0, .call: 0]
        want.recordBytes = try encoded(records).count
        XCTAssertEqual(replay, want)
        XCTAssertEqual(replay.lines.map(\.text), ["Привіт, усім"])
        XCTAssertEqual(replay.speakerNames, [2: "Taras"])
        XCTAssertEqual(replay.stop, .kept(kept))
    }

    /// Cut at any byte, the records read back are exactly the whole ones before the cut: a
    /// record torn in the middle, its line feed missing, is not read at all.
    func testACutAtEveryByteReadsBackTheWholeRecordsBeforeIt() throws {
        let data = try encoded(records)
        var ends: [Int] = [0]
        for record in records { ends.append(ends.last! + (try CallJournal.encode(record)).count) }
        for cut in 0...data.count {
            let whole = ends.lastIndex { $0 <= cut }!
            var want = expected(whole)
            want.samples = [.microphone: 0, .call: 0]
            want.recordBytes = ends[whole]
            XCTAssertEqual(CallJournal.replay(records: data.prefix(cut), trackBytes: [:]), want, "cut at \(cut)")
        }
    }

    /// A track cut at any byte holds its whole samples, the half of one a crash left out.
    func testATrackCutAtEveryByteHoldsItsWholeSamples() throws {
        let samples: [Int16] = [0, 1, -1, 32767, -32768, 256, -257, 12345, -12345]
        let writer = try CallJournalWriter(directory: directory, start: start)
        try samples.withUnsafeBufferPointer { try writer.append($0, to: .call) }
        writer.close()
        let bytes = try Data(contentsOf: CallJournal.url(of: .call, in: directory))
        XCTAssertEqual(bytes.count, samples.count * 2)
        for cut in 0...bytes.count {
            let count = CallJournal.replay(records: Data(), trackBytes: [.call: cut]).samples[.call]!
            XCTAssertEqual(count, cut / 2)
            let read = stride(from: 0, to: count * 2, by: 2).map { Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8) }
            XCTAssertEqual(read, Array(samples.prefix(count)))
        }
    }

    /// No stop record: the call did not end, or its stop was cut while it was written — the
    /// audio is still whole in the journal, and the call is recovered as one that did not end.
    func testAStopCutWhileItWasWrittenIsNoStop() throws {
        let data = try encoded(records)
        let stop = try CallJournal.encode(.stop(audio: kept))
        for cut in (data.count - stop.count)..<data.count {
            let replay = CallJournal.replay(records: data.prefix(cut), trackBytes: [.microphone: 64, .call: 64])
            XCTAssertEqual(replay.stop, .none, "cut at \(cut)")
            XCTAssertNotNil(replay.ended)
            XCTAssertEqual(replay.samples, [.microphone: 32, .call: 32])
        }
        XCTAssertEqual(CallJournal.replay(records: data, trackBytes: [:]).stop, .kept(kept))
    }

    /// The three ways a journal can stand at launch, each told apart.
    func testAStopWithAFileWithoutOneAndNone() throws {
        let body = try encoded(Array(records.dropLast()))
        XCTAssertEqual(CallJournal.replay(records: body, trackBytes: [:]).stop, .none)
        XCTAssertEqual(CallJournal.replay(records: body + (try CallJournal.encode(.stop(audio: kept))), trackBytes: [:]).stop,
                       .kept(kept))
        XCTAssertEqual(CallJournal.replay(records: body + (try CallJournal.encode(.stop(audio: nil))), trackBytes: [:]).stop,
                       .notKept)
        XCTAssertEqual(String(decoding: try CallJournal.encode(.stop(audio: nil)), as: UTF8.self), "{\"kind\":\"stop\"}\n")
    }

    /// The *Audio* choice the call began with comes back whatever the setting says now.
    func testTheAudioChoiceTheCallBeganWith() throws {
        for choice in NoteAudio.allCases {
            var start = start
            start.audio = choice
            XCTAssertEqual(CallJournal.replay(records: try CallJournal.encode(.start(start)), trackBytes: [:]).start?.audio, choice)
        }
        XCTAssertNil(CallJournal.replay(records: try CallJournal.encode(.line(mine)), trackBytes: [:]).start)
    }

    /// A whole line this version cannot read — a later version's kind of record or kind of
    /// value, a line a disk spoiled — is passed over and counted, and the reading goes on;
    /// nothing is read after the stop.
    func testALineThatCannotBeReadIsPassedOver() throws {
        let first = try encoded(Array(records.prefix(2)))
        let rest = try encoded([.line(theirs), .stop(audio: nil), .line(mine)])
        for unreadable in ["{\"kind\":\"transcriptMerged\",\"lines\":[]}\n", "{\"kind\":\"mark\",\"mark\":{\"at\":5,\"kind\":\"later\"}}\n",
                           "not json\n", "{\"kind\":\"line\",\"line\":{\"nope\":1}}\n", "{}\n", "\n", "\0\0\0\0\n"] {
            let data = first + Data(unreadable.utf8) + rest
            let replay = CallJournal.replay(records: data, trackBytes: [:])
            XCTAssertEqual(replay.lines, [mine, theirs], unreadable)
            XCTAssertEqual(replay.stop, .notKept, unreadable)
            XCTAssertEqual(replay.unread, 1, unreadable)
            XCTAssertEqual(replay.recordBytes, data.count - (try CallJournal.encode(.line(mine))).count, unreadable)
        }
    }

    /// A journal a later format began is left alone: nothing of it is read, and it is not
    /// stopped.
    func testAJournalOfALaterFormatIsLeftAlone() throws {
        var later = start
        later.format = CallJournalStart.currentFormat + 1
        let data = try encoded([.start(later), .line(mine)])
        let replay = CallJournal.replay(records: data, trackBytes: [.call: 640])
        XCTAssertEqual(replay.laterFormat, CallJournalStart.currentFormat + 1)
        XCTAssertNil(replay.start)
        XCTAssertEqual(replay.lines, [])
        XCTAssertEqual(replay.samples[.call], 320)
        let unknownShape = Data("{\"kind\":\"start\",\"start\":{\"format\":7,\"anything\":[1]}}\n".utf8)
        XCTAssertEqual(CallJournal.replay(records: unknownShape, trackBytes: [:]).laterFormat, 7)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: CallJournal.recordsURL(in: directory))
        XCTAssertThrowsError(try CallJournal.stop(directory, audio: nil)) {
            XCTAssertEqual($0 as? CallJournalError, .laterFormat(CallJournalStart.currentFormat + 1))
        }
        XCTAssertEqual(try Data(contentsOf: CallJournal.recordsURL(in: directory)), data)
    }

    /// A replay takes time in step with its records, not with their square: ten thousand lines,
    /// each changed once, some removed and one heard again, read back in order in well under
    /// the time a search through every line before each record took (1.6 s for 3,000 lines).
    func testAReplayGrowsWithItsRecordsNotTheirSquare() throws {
        var data = try encoded([.start(start)])
        var lines: [CallLine] = []
        for index in 0..<10_000 {
            let line = CallLine(track: index % 2 == 0 ? .microphone : .call, speaker: index % 3, start: Double(index),
                                end: Double(index) + 1, text: "line \(index)")
            lines.append(line)
            data.append(try CallJournal.encode(.line(line)))
        }
        for index in stride(from: lines.count - 1, through: 0, by: -1) {
            lines[index].text += ", changed"
            data.append(try CallJournal.encode(.line(lines[index])))
        }
        for index in [0, 5_000, 9_999] { data.append(try CallJournal.encode(.lineRemoved(lines[index].id))) }
        data.append(try CallJournal.encode(.line(lines[5_000])))
        var replay = CallJournalReplay()
        let took = ContinuousClock().measure { replay = CallJournal.replay(records: data, trackBytes: [:]) }
        print("CallJournalTests: replayed \(data.count) bytes of records in \(took)")
        XCTAssertLessThan(took, .seconds(10))
        XCTAssertEqual(replay.lines, Array(lines[1..<5_000]) + Array(lines[5_001..<9_999]) + [lines[5_000]])
    }

    /// A record is one line whatever its text holds: its strings carry their line feeds escaped.
    func testARecordIsOneLine() throws {
        let record = try CallJournal.encode(.line(mine))
        XCTAssertEqual(record.filter { $0 == 0x0A }.count, 1)
        XCTAssertEqual(record.last, 0x0A)
    }

    /// A journal found at launch with no stop gets one, wherever a crash cut it — in the
    /// middle of a record or of the stop itself — and reads back as the whole records before
    /// the cut and that stop. Lines it cannot read stay. One already stopped is not stopped
    /// again.
    func testAJournalFoundAtLaunchIsStoppedWhereverItWasCut() throws {
        let data = try encoded(records)
        var ends: [Int] = [0]
        for record in records { ends.append(ends.last! + (try CallJournal.encode(record)).count) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = CallJournal.recordsURL(in: directory)
        for cut in 0..<data.count {
            try data.prefix(cut).write(to: file)
            let audio = cut % 2 == 0 ? kept : nil
            try CallJournal.stop(directory, audio: audio)
            let whole = ends.lastIndex { $0 <= cut }!
            var want = expected(whole)
            want.stop = audio.map { .kept($0) } ?? .notKept
            want.samples = [.microphone: 0, .call: 0]
            want.recordBytes = ends[whole] + (try CallJournal.encode(.stop(audio: audio))).count
            XCTAssertEqual(try CallJournal.replay(directory: directory), want, "cut at \(cut)")
        }
        // Every whole line stays, read or not; only the torn tail goes.
        let unreadable = Data("garbage\n{\"kind\":\"mark\",\"mark\":{\"at\":5,\"kind\":\"later\"}}\n".utf8)
        let body = data.prefix(ends[records.count - 1])
        let tail = Data("{\"kind\":\"li".utf8)
        let torn = data.prefix(ends[3]) + unreadable + body.suffix(from: ends[3]) + tail
        try torn.write(to: file)
        try CallJournal.stop(directory, audio: nil)
        let stopped = try CallJournal.replay(directory: directory)
        XCTAssertEqual(stopped.lines, expected(records.count - 1).lines)
        XCTAssertEqual(stopped.unread, 2)
        XCTAssertEqual(stopped.stop, .notKept)
        XCTAssertEqual(try Data(contentsOf: file), torn.dropLast(tail.count) + (try CallJournal.encode(.stop(audio: nil))))
        try data.write(to: file)
        XCTAssertThrowsError(try CallJournal.stop(directory, audio: nil)) { XCTAssertEqual($0 as? CallJournalError, .stopped) }
        XCTAssertEqual(try Data(contentsOf: file), data)
        // Records that can only be read: a journal that has its stop still says so, and one that
        // has none cannot be given it, which is another error.
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        XCTAssertThrowsError(try CallJournal.stop(directory, audio: nil)) { XCTAssertEqual($0 as? CallJournalError, .stopped) }
        XCTAssertEqual(try Data(contentsOf: file), data)
        try FileManager.default.removeItem(at: file)
        try body.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        XCTAssertThrowsError(try CallJournal.stop(directory, audio: nil)) { XCTAssertNil($0 as? CallJournalError, "\($0)") }
        XCTAssertEqual(try Data(contentsOf: file), body)
    }

    /// `stopped` says the stop was flushed, since the journal's audio is deleted on the strength
    /// of it: one that is there and cannot be flushed is the disk's error, until it can.
    func testAStopThatCannotBeFlushedAtLaunchIsNotSaidToBeThere() throws {
        let data = try encoded(records)
        let file = CallJournal.recordsURL(in: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file)
        let flushes = try withFlushesFailing {
            XCTAssertThrowsError(try CallJournal.stop(directory, audio: nil)) { XCTAssertEqual($0 as? POSIXError, POSIXError(.EIO)) }
        }
        XCTAssertEqual(flushes, 1)
        XCTAssertThrowsError(try CallJournal.stop(directory, audio: nil)) { XCTAssertEqual($0 as? CallJournalError, .stopped) }
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    /// Runs `body` with every flush of a file failing as a bad disk's does, and returns how many
    /// there were. `CallJournal.stop` opens its file itself, which leaves no descriptor to put
    /// another in the place of (`WritersFile`), and neither a pipe nor a device reads as a journal,
    /// so it is Foundation's own method that fails while `body` runs.
    private func withFlushesFailing(_ body: () throws -> Void) throws -> Int {
        let handle = try FileHandle(forReadingFrom: CallJournal.recordsURL(in: directory))
        let flush = try XCTUnwrap(class_getInstanceMethod(object_getClass(handle), #selector(FileHandle.synchronize)))
        var flushes = 0
        let fails: @convention(block) (AnyObject, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool = { _, error in
            flushes += 1
            error?.pointee = POSIXError(.EIO) as NSError
            return false
        }
        let foundations = method_setImplementation(flush, imp_implementationWithBlock(fails))
        defer { imp_removeBlock(method_setImplementation(flush, foundations)) }
        try body()
        return flushes
    }

    /// A time that is no number is refused when it is written, and the journal goes on.
    func testATimeThatIsNoNumberIsNotWritten() throws {
        var broken = mine
        broken.start = .nan
        XCTAssertThrowsError(try CallJournal.encode(.line(broken)))
        XCTAssertThrowsError(try CallJournal.encode(.mark(CallMark(.endSuspected, at: .infinity))))
        let writer = try CallJournalWriter(directory: directory, start: start)
        XCTAssertThrowsError(try writer.record(.line(broken)))
        try writer.record(.line(theirs))
        writer.close()
        XCTAssertEqual(try CallJournal.replay(directory: directory).lines, [theirs])
    }

    /// The writer's journal on disk reads back as what was written, the stop included; once
    /// the audio is deleted after the stop, the lines are still there.
    func testTheWritersJournalReadsBack() throws {
        let writer = try CallJournalWriter(directory: directory, start: start)
        let samples: [Int16] = (0..<480).map { Int16($0 * 64 - 15_000) }
        try samples.withUnsafeBufferPointer { try writer.append($0, to: .microphone) }
        try writer.appendSilence(40_000, to: .call)
        for record in records.dropFirst().dropLast() { try writer.record(record) }
        try writer.synchronize()
        XCTAssertEqual(try CallJournal.replay(directory: directory).stop, .none)
        try writer.stop(audio: nil)
        writer.close()

        var replay = try CallJournal.replay(directory: directory)
        XCTAssertEqual(replay.start, start)
        XCTAssertEqual(replay.lines, expected(records.count - 1).lines)
        XCTAssertEqual(replay.stop, .notKept)
        XCTAssertEqual(replay.samples, [.microphone: 480, .call: 40_000])
        let silence = try Data(contentsOf: CallJournal.url(of: .call, in: directory))
        XCTAssertEqual(silence.count, 80_000)
        XCTAssertTrue(silence.allSatisfy { $0 == 0 })

        for track in CallTrack.allCases { try FileManager.default.removeItem(at: CallJournal.url(of: track, in: directory)) }
        replay = try CallJournal.replay(directory: directory)
        XCTAssertEqual(replay.samples, [.microphone: 0, .call: 0])
        XCTAssertEqual(replay.stop, .notKept)
        XCTAssertEqual(replay.lines.count, 1)
    }

    /// A write cut short is cut back to the last whole record or sample, and the next one goes
    /// where it should.
    func testAWriteCutShortIsCutBack() throws {
        let writer = try CallJournalWriter(directory: directory, start: start) { handle, data in
            if data.count == 6 || data.starts(with: Data("{\"id\"".utf8)) {
                try handle.write(contentsOf: data.prefix(3))
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try handle.write(contentsOf: data)
        }
        for samples: [Int16] in [[1, 2], [3, 4, 5], [6]] {
            try samples.withUnsafeBufferPointer { samples in
                if samples.count == 3 { XCTAssertThrowsError(try writer.append(samples, to: .call)) } else { try writer.append(samples, to: .call) }
            }
        }
        XCTAssertThrowsError(try writer.record(.lineRemoved(mine.id)))
        try writer.record(.line(mine))
        writer.close()
        XCTAssertEqual(try Data(contentsOf: CallJournal.url(of: .call, in: directory)), Data([1, 0, 2, 0, 6, 0]))
        let replay = try CallJournal.replay(directory: directory)
        XCTAssertEqual(replay.lines, [mine])
        XCTAssertEqual(replay.unread, 0)
    }

    /// A call whose note was moved: its start and its stop name the new places, and everything
    /// between them is as it was, a line this version cannot read included. A journal with no
    /// stop, or none with a file, gets none.
    func testAMovedCallsJournalNamesItsNewPlace() throws {
        let folder = URL(fileURLWithPath: "/Users/someone/Vault"), audio = folder.appendingPathComponent("Call.m4a")
        let file = CallJournal.recordsURL(in: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let body = Array(records.dropFirst().dropLast())
        let unreadable = Data("{\"kind\":\"later\"}\n".utf8)
        var moved = start
        (moved.folder, moved.note) = (folder, "Call.md")
        for (stop, want) in [(CallJournalRecord?.none, CallJournalRecord?.none), (.stop(audio: nil), .stop(audio: nil)),
                             (.stop(audio: kept), .stop(audio: audio))] {
            let middle = unreadable + (try encoded(body))
            try (encoded([.start(start)]) + middle + encoded([stop].compactMap { $0 })).write(to: file)
            try CallJournal.moved(directory, folder: folder, note: "Call.md", audio: audio)
            XCTAssertEqual(try Data(contentsOf: file), try encoded([.start(moved)]) + middle + encoded([want].compactMap { $0 }))
            XCTAssertEqual(try CallJournal.replay(directory: directory).start, moved)
        }
    }

    /// A journal is never opened over another, and nothing is written after the stop.
    func testTheWriterKeepsToItsOrder() throws {
        let writer = try CallJournalWriter(directory: directory, start: start)
        XCTAssertThrowsError(try CallJournalWriter(directory: directory, start: start)) {
            XCTAssertEqual($0 as? CallJournalError, .exists)
        }
        try writer.stop(audio: kept)
        XCTAssertThrowsError(try writer.record(.line(mine))) { XCTAssertEqual($0 as? CallJournalError, .stopped) }
        XCTAssertThrowsError(try writer.appendSilence(1, to: .call)) { XCTAssertEqual($0 as? CallJournalError, .stopped) }
        XCTAssertThrowsError(try writer.stop(audio: nil)) { XCTAssertEqual($0 as? CallJournalError, .stopped) }
        XCTAssertEqual(try CallJournal.replay(directory: directory).stop, .kept(kept))
    }

    /// Of many writers opened at once on one folder, one gets it, and the journal is its own.
    func testOneWriterGetsAFolder() throws {
        for round in 0..<50 {
            let folder = directory.appendingPathComponent("\(round)")
            let opened = OSAllocatedUnfairLock(initialState: [UUID]())
            let first = start
            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                var start = first
                start.id = UUID()
                let id = start.id
                if (try? CallJournalWriter(directory: folder, start: start)) != nil { opened.withLock { $0.append(id) } }
            }
            let ids = opened.withLock { $0 }
            XCTAssertEqual(ids.count, 1, "round \(round)")
            XCTAssertEqual(try CallJournal.replay(directory: folder).start?.id, ids.first, "round \(round)")
        }
    }

    /// A writer that cannot open leaves the folder as it found it, so that the next one can:
    /// a track that is already there is not written over, and the records it had made are gone.
    func testAWriterThatCannotOpenLeavesNothingBehind() throws {
        let call = CallJournal.url(of: .call, in: directory)
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([1, 2, 3, 4]).write(to: call)
        XCTAssertThrowsError(try CallJournalWriter(directory: directory, start: start)) {
            XCTAssertEqual($0 as? CallJournalError, .exists)
        }
        XCTAssertEqual(try files.contentsOfDirectory(atPath: directory.path), ["call.pcm"])
        XCTAssertEqual(try Data(contentsOf: call), Data([1, 2, 3, 4]))
        try files.removeItem(at: call)
        try CallJournalWriter(directory: directory, start: start).close()
        XCTAssertEqual(try CallJournal.replay(directory: directory).start, start)
    }

    /// A start no replay could read back — a time that is no number, another version's format —
    /// is refused before anything is made.
    func testAStartThatCouldNotBeReadBackIsRefused() {
        var broken = start
        broken.started.date = Date(timeIntervalSince1970: .nan)
        XCTAssertThrowsError(try CallJournalWriter(directory: directory, start: broken))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        for format in [CallJournalStart.currentFormat + 1, CallJournalStart.currentFormat - 1] {
            var other = start
            other.format = format
            XCTAssertThrowsError(try CallJournalWriter(directory: directory, start: other)) {
                XCTAssertEqual($0 as? CallJournalError, .laterFormat(format))
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        }
    }

    /// A stop that was written and not flushed is the last record all the same: nothing goes
    /// after it, and stopping again flushes it and writes no second one. One that names another
    /// file is refused with the one that is written, and neither flushes nor changes anything.
    func testAStopThatWasNotFlushedIsTheLastRecord() throws {
        let writer = try CallJournalWriter(directory: directory, start: start)
        let disk = try WritersFile(CallJournal.recordsURL(in: directory))
        let pipe = Pipe()
        disk.replace(with: pipe.fileHandleForWriting.fileDescriptor)
        for _ in 0..<2 {
            XCTAssertThrowsError(try writer.stop(audio: kept)) { XCTAssertNil($0 as? CallJournalError, "\($0)") }
            XCTAssertThrowsError(try writer.record(.line(mine))) { XCTAssertEqual($0 as? CallJournalError, .stopped) }
            XCTAssertThrowsError(try writer.appendSilence(1, to: .call)) { XCTAssertEqual($0 as? CallJournalError, .stopped) }
        }
        disk.restore()
        for other in [nil, kept.deletingLastPathComponent().appendingPathComponent("Another call.m4a")] {
            XCTAssertThrowsError(try writer.stop(audio: other)) { XCTAssertEqual($0 as? CallJournalError, .otherAudio(kept)) }
        }
        // The same file, named from its folder.
        try writer.stop(audio: URL(fileURLWithPath: kept.lastPathComponent, relativeTo: kept.deletingLastPathComponent()))
        XCTAssertThrowsError(try writer.stop(audio: kept)) { XCTAssertEqual($0 as? CallJournalError, .stopped) }
        XCTAssertEqual(pipe.fileHandleForReading.availableData, try CallJournal.encode(.stop(audio: kept)))
    }

    /// A write cut short whose part cannot be cut away leaves half a sample in the file, and
    /// nothing is written after that until it can be: every later sample would be a byte off.
    /// Once it is cut away the file is whole and the writer takes what comes next. That is the
    /// writer's side of a write that throws; a call's recording does not go on after one, which
    /// is its caller's to keep to (`CallTimeline.place`).
    func testNothingIsWrittenAfterAPartThatCouldNotBeCutAway() throws {
        let writer = try CallJournalWriter(directory: directory, start: start)
        let append = { (samples: [Int16]) in try samples.withUnsafeBufferPointer { try writer.append($0, to: .call) } }
        try append([1, 2])
        let disk = try WritersFile(CallJournal.url(of: .call, in: directory))
        // A file that refuses both the write and the cut, and the half sample the write left.
        let refusing = try XCTUnwrap(FileHandle(forReadingAtPath: "/dev/null"))
        disk.replace(with: refusing.fileDescriptor)
        XCTAssertThrowsError(try append([3]))
        disk.leave([0xFF])
        // One that would take the write again, and still refuses the cut.
        let pipe = Pipe()
        disk.replace(with: pipe.fileHandleForWriting.fileDescriptor)
        XCTAssertThrowsError(try append([4]))
        XCTAssertThrowsError(try writer.appendSilence(1, to: .call))
        try writer.record(.line(mine))
        disk.restore()
        try append([5, 6])
        writer.close()
        try pipe.fileHandleForWriting.close()
        XCTAssertEqual(try pipe.fileHandleForReading.readToEnd() ?? Data(), Data())
        XCTAssertEqual(try Data(contentsOf: CallJournal.url(of: .call, in: directory)), Data([1, 0, 2, 0, 5, 0, 6, 0]))
        XCTAssertEqual(try CallJournal.replay(directory: directory).lines, [mine])
    }
}

/// The file a journal's writer has open, found among this process's descriptors, so that a test
/// can put another in its place and have the disk fail under a writer that has no hook for it.
final class WritersFile {
    private let descriptor: Int32
    private let file: Int32

    init(_ url: URL) throws {
        var wanted = stat()
        guard stat(url.path, &wanted) == 0 else { throw CocoaError(.fileNoSuchFile) }
        let found = (0..<getdtablesize()).first { descriptor in
            var open = stat()
            return fstat(descriptor, &open) == 0 && open.st_dev == wanted.st_dev && open.st_ino == wanted.st_ino
        }
        descriptor = try XCTUnwrap(found)
        file = dup(descriptor)
    }

    deinit { close(file) }

    func replace(with other: Int32) { dup2(other, descriptor) }

    func restore() { dup2(file, descriptor) }

    /// Bytes put into the file itself, as the part a write cut short had stored.
    func leave(_ bytes: [UInt8]) { XCTAssertEqual(write(file, bytes, bytes.count), bytes.count) }
}
