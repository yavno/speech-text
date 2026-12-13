// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import SpeechTextCore

// MARK: - One timeline for two tracks (CallTimeline.swift)

final class CallTimelineTests: XCTestCase {

    /// Host time at the start, in seconds; a buffer is 20 ms, 320 samples at 16 kHz.
    private let t0: TimeInterval = 86_400.25
    private let buffer = 320

    func testBuffersInOrderFollowOneAnother() {
        var timeline = CallTimeline(start: t0)
        for index in 0..<50 {
            XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + Double(index) * 0.02, frameCount: buffer),
                           [.frames(0..<buffer)])
        }
        XCTAssertEqual(timeline.written[.microphone], 50 * buffer)
        XCTAssertNil(timeline.written[.call])
    }

    /// A host time a little off where the track ends is the device's clock, not a gap.
    func testAHostTimeALittleOffIsWrittenStraightOn() {
        var timeline = CallTimeline(start: t0)
        _ = timeline.place(.call, hostTime: t0, frameCount: buffer)
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 0.0205, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 0.0395, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 0.06 + 0.0099, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.call], 4 * buffer)
    }

    /// A stretch with no buffers — a call app that played nothing — is silence, put in once
    /// the buffer after the gap bears it out; the first buffer after it goes one buffer early.
    func testAGapIsSilence() {
        var timeline = CallTimeline(start: t0)
        _ = timeline.place(.call, hostTime: t0, frameCount: buffer)
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 1, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 1.02, frameCount: buffer), [.silence(16_000 - buffer), .frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.call], 16_000 + 2 * buffer)
        XCTAssertEqual(timeline.written[.call], timeline.frame(at: t0 + 1.04))
    }

    /// A buffer that lands before where its track ends goes straight on. If the buffer after
    /// it bears the overlap out, what is covered twice is left out of that one; if not,
    /// nothing is lost.
    func testALateOrOverlappingBuffer() {
        var timeline = CallTimeline(start: t0)
        _ = timeline.place(.microphone, hostTime: t0, frameCount: buffer)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 0.005, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 0.025, frameCount: buffer), [.frames(240..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], 720)
        var once = CallTimeline(start: t0)
        _ = once.place(.microphone, hostTime: t0, frameCount: buffer)
        XCTAssertEqual(once.place(.microphone, hostTime: t0 + 0.005, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(once.place(.microphone, hostTime: t0 + 0.04, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(once.written[.microphone], 3 * buffer)
        XCTAssertEqual(once.place(.microphone, hostTime: t0 + 0.06, frameCount: 0), [])
    }

    /// Both tracks are placed on one clock: the same moment is the same sample in both, once
    /// each track's first buffers bear out where it began.
    func testBothTracksShareOneOrigin() {
        var timeline = CallTimeline(start: t0)
        for track in CallTrack.allCases {
            XCTAssertEqual(timeline.place(track, hostTime: t0 + 2, frameCount: buffer), [.frames(0..<buffer)])
            XCTAssertEqual(timeline.place(track, hostTime: t0 + 2.02, frameCount: buffer), [.silence(32_000), .frames(0..<buffer)])
        }
        XCTAssertEqual(timeline.written, [.microphone: 32_640, .call: 32_640])
        XCTAssertEqual(timeline.frame(at: t0 + 2.04), 32_640)
    }

    /// A host time that is no number places nothing and moves nothing.
    func testAHostTimeThatIsNoNumber() {
        var timeline = CallTimeline(start: t0)
        XCTAssertEqual(timeline.place(.call, hostTime: .nan, frameCount: buffer), [])
        timeline.pause(at: .infinity)
        XCTAssertFalse(timeline.isPaused)
        XCTAssertEqual(timeline.frame(at: .nan), 0)
        XCTAssertEqual(timeline.end(at: .nan), [.microphone: 0, .call: 0])
    }

    /// One host time read wrong — 58 s or an hour ahead, an hour behind, before the start,
    /// past any clock — is not believed: its buffer goes straight on, and the buffers after it
    /// are written as before, none of them dropped. Nothing traps on the way.
    func testAClockReadWrongCostsNothingAfterIt() {
        var ahead = CallTimeline(start: t0)
        for index in 0..<10 { _ = ahead.place(.microphone, hostTime: t0 + Double(index) * 0.02, frameCount: buffer) }
        XCTAssertEqual(ahead.place(.microphone, hostTime: t0 + 0.2 + 58, frameCount: buffer), [.frames(0..<buffer)])
        for index in 11..<20 {
            XCTAssertEqual(ahead.place(.microphone, hostTime: t0 + Double(index) * 0.02, frameCount: buffer), [.frames(0..<buffer)])
        }
        XCTAssertEqual(ahead.written[.microphone], 20 * buffer)

        var timeline = CallTimeline(start: t0)
        _ = timeline.place(.microphone, hostTime: t0, frameCount: buffer)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 3600, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 0.04, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 - 3600, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 0.08, frameCount: buffer), [.frames(0..<buffer)])
        _ = timeline.place(.microphone, hostTime: t0 + 0.1, frameCount: 32_000)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 0.1 - 3600, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], 5 * buffer + 32_000 + buffer)
        XCTAssertEqual(timeline.place(.call, hostTime: 1e18, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.frame(at: 1e18), Int(Int32.max) * 16_000)
        XCTAssertEqual(timeline.frame(at: -1e18), 0)
        var ending = CallTimeline(start: t0)
        _ = ending.place(.microphone, hostTime: t0, frameCount: 16_000)
        XCTAssertEqual(ending.end(at: 1e18), [.microphone: 0, .call: 16_000])
    }

    /// A long stretch with nothing on the call track is a gap, not a clock read wrong: the
    /// microphone went on meanwhile.
    func testALongGapOnOneTrackIsBelievedWhileTheOtherGoesOn() {
        var timeline = CallTimeline(start: t0)
        let twentyMinutes = 20 * 60 * 16_000
        _ = timeline.place(.call, hostTime: t0, frameCount: buffer)
        _ = timeline.place(.microphone, hostTime: t0, frameCount: twentyMinutes)
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 20 * 60, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 20 * 60 + 0.02, frameCount: buffer),
                       [.silence(twentyMinutes - buffer), .frames(0..<buffer)])
    }

    /// A stall of both tracks and a long quiet on one keep the tracks together, before the
    /// first buffer as after it: each silence goes in once the buffer after it bears it out.
    func testAStallAndALongQuietKeepTheTracksTogether() {
        let second = CallJournal.sampleRate
        var timeline = CallTimeline(start: t0)
        func deliver(_ track: CallTrack, _ seconds: Range<Int>) {
            for at in seconds { _ = timeline.place(track, hostTime: t0 + Double(at), frameCount: second) }
        }
        deliver(.microphone, 0..<2)
        deliver(.call, 0..<2)
        deliver(.microphone, 70..<432)
        deliver(.call, 70..<100)
        deliver(.call, 400..<432)
        XCTAssertEqual(timeline.written, [.microphone: 432 * second, .call: 432 * second])
        var late = CallTimeline(start: t0)
        for at in 65..<70 { _ = late.place(.microphone, hostTime: t0 + Double(at), frameCount: second) }
        XCTAssertEqual(late.written[.microphone], 70 * second)
    }

    /// A buffer across the start keeps only what follows it; one long before the start has
    /// jumped, and goes straight on unless the next bears it out.
    func testABufferFromBeforeTheStart() {
        var timeline = CallTimeline(start: t0)
        XCTAssertEqual(timeline.place(.call, hostTime: t0 - 0.01, frameCount: buffer), [.frames(160..<buffer)])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 - 1, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.frame(at: t0 - 5), 0)
    }

    /// A pause the user makes is cut out of both tracks: what comes after it follows what came
    /// before, on the track that was speaking and the one that was quiet.
    func testAPauseIsCutOutOfBothTracks() {
        var timeline = CallTimeline(start: t0)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0, frameCount: 32_000), [.frames(0..<32_000)])
        timeline.pause(at: t0 + 2)
        XCTAssertTrue(timeline.isPaused)
        timeline.pause(at: t0 + 3)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 3, frameCount: buffer), [])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 4, frameCount: buffer), [])
        timeline.resume(at: t0 + 5)
        timeline.resume(at: t0 + 6)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 5, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 5.5, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 5.52, frameCount: buffer), [.silence(40_000), .frames(0..<buffer)])
        XCTAssertEqual(timeline.frame(at: t0 + 6), 48_000)
        XCTAssertEqual(timeline.time(at: t0 + 3.5), 2)
        XCTAssertEqual(timeline.time(at: t0 + 6.5), 3.5)
    }

    /// A buffer across the pause's start or its end keeps only its recorded part.
    func testABufferAcrossAPauseKeepsItsRecordedPart() {
        var timeline = CallTimeline(start: t0)
        _ = timeline.place(.microphone, hostTime: t0, frameCount: 31_840)
        timeline.pause(at: t0 + 2)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 1.99, frameCount: 640), [.frames(0..<160)])
        timeline.resume(at: t0 + 5)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 4.99, frameCount: 640), [.frames(160..<640)])
        XCTAssertEqual(timeline.written[.microphone], 32_480)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 5.03, frameCount: 640), [.frames(0..<640)])
        timeline.pause(at: t0 + 5.08)
        timeline.resume(at: t0 + 5.09)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 5.07, frameCount: 640), [.frames(0..<160), .frames(320..<640)])
        XCTAssertEqual(timeline.written[.microphone], 33_600)
    }

    /// The end pads both tracks to one length: where the end falls, or where the longer ends.
    func testTheEndGivesBothTracksOneLength() {
        var timeline = CallTimeline(start: t0)
        _ = timeline.place(.microphone, hostTime: t0, frameCount: 32_480)
        _ = timeline.place(.call, hostTime: t0, frameCount: 16_000)
        XCTAssertEqual(timeline.end(at: t0 + 2.5), [.microphone: 7_520, .call: 24_000])
        XCTAssertEqual(timeline.written, [.microphone: 40_000, .call: 40_000])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 2.6, frameCount: buffer), [])
        XCTAssertEqual(timeline.end(at: t0 + 3), [:])

        var long = CallTimeline(start: t0)
        _ = long.place(.call, hostTime: t0, frameCount: 48_000)
        XCTAssertEqual(long.end(at: t0 + 2), [.microphone: 48_000, .call: 0])

        var paused = CallTimeline(start: t0)
        paused.pause(at: t0 + 2)
        XCTAssertEqual(paused.end(at: t0 + 10), [.microphone: 32_000, .call: 32_000])
    }

    /// A line's time is its place in the recording, where `[00:12:41]` is in the audio.
    func testALinesTimeIsItsPlaceInTheRecording() {
        XCTAssertEqual(CallTimeline.time(ofFrame: 761 * 16_000 + 8_000), 761.5)
        let line = CallLine(track: .call, speaker: 1, start: CallTimeline.time(ofFrame: 761 * 16_000 + 8_000), end: 763,
                            text: "Agreed.")
        let note = NoteLine.lines([line], names: [:], choices: NoteChoices(style: .plain), words: NoteWords(language: "en"))
        XCTAssertEqual(note.first?.markdown, "[00:12:41] **Speaker 1:** Agreed.")
    }

    /// What the timeline places is what the journal's files hold, sample for sample.
    func testTheJournalHoldsWhatTheTimelinePlaced() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CallTimelineTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = CallJournalStart(id: UUID(), started: NoteDate(Date(), in: .current), app: "Zoom", audio: .doNotKeep)
        let writer = try CallJournalWriter(directory: directory, start: start)
        var timeline = CallTimeline(start: t0)
        let samples = (0..<buffer).map { Int16($0 + 1) }
        for (track, time) in [(CallTrack.microphone, t0), (.microphone, t0 + 0.005), (.call, t0 + 0.5), (.microphone, t0 + 1)] {
            let writes = timeline.place(track, hostTime: time, frameCount: buffer)
            try samples.withUnsafeBufferPointer { try writer.append(writes, of: $0, to: track) }
        }
        for (track, owed) in timeline.end(at: t0 + 1.5) { try writer.appendSilence(owed, to: track) }
        writer.close()
        let replay = try CallJournal.replay(directory: directory)
        XCTAssertEqual(replay.samples, [.microphone: 24_000, .call: 24_000])
        let microphone = try Data(contentsOf: CallJournal.url(of: .microphone, in: directory))
        let read = stride(from: 0, to: 800, by: 2).map { Int16(bitPattern: UInt16(microphone[$0]) | UInt16(microphone[$0 + 1]) << 8) }
        XCTAssertEqual(read, samples + samples.prefix(80))
    }
}
