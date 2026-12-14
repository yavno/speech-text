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

    /// A stretch with no buffers — a call app that played nothing — is silence, put in with
    /// the first buffer after it.
    func testAGapIsSilence() {
        var timeline = CallTimeline(start: t0)
        _ = timeline.place(.call, hostTime: t0, frameCount: buffer)
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 1, frameCount: buffer), [.silence(16_000 - buffer), .frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.call], 16_000 + buffer)
        XCTAssertEqual(timeline.written[.call], timeline.frame(at: t0 + 1.02))
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 1.02, frameCount: 0), [])
    }

    /// A buffer stamped behind where its track has reached goes straight on, whole: no frame
    /// is trimmed for its time.
    func testABufferBehindItsTrackGoesStraightOnWhole() {
        var timeline = CallTimeline(start: t0)
        _ = timeline.place(.microphone, hostTime: t0, frameCount: buffer)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 0.005, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 0.025, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], 3 * buffer)
    }

    /// The same half second delivered twice is written twice, and the track runs half a second
    /// ahead of the clock until its next real gap, which comes out that much shorter.
    func testTheSameHalfSecondTwiceIsKeptAndMendsAtTheNextGap() {
        var timeline = CallTimeline(start: t0)
        for index in Array(0..<25) + Array(0..<50) {
            XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + Double(index) * 0.02, frameCount: buffer), [.frames(0..<buffer)])
        }
        for index in 0..<150 { _ = timeline.place(.call, hostTime: t0 + Double(index) * 0.02, frameCount: buffer) }
        XCTAssertEqual(timeline.written, [.microphone: 24_000, .call: 48_000])
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 3, frameCount: buffer), [.silence(24_000), .frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], timeline.frame(at: t0 + 3.02))
        XCTAssertEqual(timeline.end(at: t0 + 3.02), [.microphone: 0, .call: 320])
    }

    /// Both tracks are placed on one clock: the same moment is the same sample in both.
    func testBothTracksShareOneOrigin() {
        var timeline = CallTimeline(start: t0)
        for track in CallTrack.allCases {
            XCTAssertEqual(timeline.place(track, hostTime: t0 + 2, frameCount: buffer), [.silence(32_000), .frames(0..<buffer)])
            XCTAssertEqual(timeline.place(track, hostTime: t0 + 2.02, frameCount: buffer), [.frames(0..<buffer)])
        }
        XCTAssertEqual(timeline.written, [.microphone: 32_640, .call: 32_640])
        XCTAssertEqual(timeline.frame(at: t0 + 2.04), 32_640)
    }

    /// A buffer with no time at all is not believed: written straight on while the recording
    /// runs, left out while it is paused, and the clock left where it was.
    func testAHostTimeThatIsNoNumber() {
        var timeline = CallTimeline(start: t0)
        XCTAssertEqual(timeline.place(.call, hostTime: .nan, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.call, hostTime: .infinity, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.offset, 0)
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 0.04, frameCount: buffer), [.frames(0..<buffer)])
        timeline.pause(at: .infinity)
        XCTAssertFalse(timeline.isPaused)
        timeline.pause(at: t0 + 0.06)
        XCTAssertEqual(timeline.place(.call, hostTime: .nan, frameCount: buffer), [])
        XCTAssertEqual(timeline.frame(at: .nan), 0)
        XCTAssertEqual(timeline.end(at: .nan), [.microphone: 960, .call: 0])
    }

    /// One time an hour ahead is not believed: its buffer goes straight on and moves the
    /// clock, the next buffer's good time is not believed either and moves it back, and a real
    /// gap after them is silence. No frame is lost and no silence is written for them.
    func testOneTimeAnHourAheadCostsNothing() {
        var timeline = CallTimeline(start: t0)
        for index in 0..<10 {
            for track in CallTrack.allCases { _ = timeline.place(track, hostTime: t0 + Double(index) * 0.02, frameCount: buffer) }
        }
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 0.2 + 3600, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.offset, 3600, accuracy: 1e-6)
        for index in 10..<20 {
            XCTAssertEqual(timeline.place(.call, hostTime: t0 + Double(index) * 0.02, frameCount: buffer), [.frames(0..<buffer)])
            if index > 10 {
                XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + Double(index) * 0.02, frameCount: buffer), [.frames(0..<buffer)])
            }
        }
        XCTAssertEqual(timeline.offset, 0, accuracy: 1e-6)
        XCTAssertEqual(timeline.written, [.microphone: 20 * buffer, .call: 20 * buffer])
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 1.4, frameCount: buffer), [.silence(16_000), .frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], timeline.frame(at: t0 + 1.42))
    }

    /// Two times in a row a billion seconds ahead on one track: the first moves the clock, the
    /// second then reads as following it, and the other track's next good time moves it back.
    /// No frame is lost, no silence is written, and the next real gap is silence.
    func testTwoTimesInARowFarAheadCostNothing() {
        var timeline = CallTimeline(start: t0)
        for index in 0..<10 {
            for track in CallTrack.allCases { _ = timeline.place(track, hostTime: t0 + Double(index) * 0.02, frameCount: buffer) }
        }
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 1e9, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 1e9 + 0.02, frameCount: buffer), [.frames(0..<buffer)])
        for index in 10..<20 {
            XCTAssertEqual(timeline.place(.call, hostTime: t0 + Double(index) * 0.02, frameCount: buffer), [.frames(0..<buffer)])
            if index > 11 {
                XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + Double(index) * 0.02, frameCount: buffer), [.frames(0..<buffer)])
            }
        }
        XCTAssertEqual(timeline.written, [.microphone: 20 * buffer, .call: 20 * buffer])
        XCTAssertEqual(timeline.time(at: t0 + 0.3), 0.3)
        for index in 20..<70 { _ = timeline.place(.microphone, hostTime: t0 + Double(index) * 0.02, frameCount: buffer) }
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 1.4, frameCount: buffer), [.silence(16_000), .frames(0..<buffer)])
        XCTAssertEqual(timeline.end(at: t0 + 1.42), [.microphone: buffer, .call: 0])
    }

    /// A wrong time on a track that has been quiet for longer than the bound reads as where
    /// the other track is, not where the quiet began: the other track's next good time moves
    /// the clock back, and the quiet is filled by the quiet track's next good buffer.
    func testAWrongTimeAfterAQuietLeavesTheQuietToBeFilled() {
        let second = CallJournal.sampleRate
        var timeline = CallTimeline(start: t0)
        _ = timeline.place(.call, hostTime: t0, frameCount: second)
        for at in 0..<300 { _ = timeline.place(.microphone, hostTime: t0 + Double(at), frameCount: second) }
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 1e9, frameCount: second), [.frames(0..<second)])
        XCTAssertEqual(timeline.frame(at: t0 + 1e9), 300 * second)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 300, frameCount: second), [.frames(0..<second)])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 301, frameCount: second), [.silence(299 * second), .frames(0..<second)])
        XCTAssertEqual(timeline.time(at: t0 + 150), 150)
        XCTAssertEqual(timeline.end(at: t0 + 302), [.microphone: second, .call: 0])
    }

    /// Times past any clock, either way, trap nothing, and each reads, once placed, as where
    /// its buffer went.
    func testATimePastAnyClockTrapsNothing() {
        var timeline = CallTimeline(start: t0)
        XCTAssertEqual(timeline.place(.call, hostTime: 1e18, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.frame(at: 1e18), 0)
        XCTAssertEqual(timeline.place(.call, hostTime: -1e18, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.frame(at: -1e18), buffer)
        XCTAssertEqual(timeline.frame(at: 1e18), Int(Int32.max) * 16_000)
        var ending = CallTimeline(start: t0)
        _ = ending.place(.microphone, hostTime: t0, frameCount: 16_000)
        XCTAssertEqual(ending.end(at: 1e18), [.microphone: 0, .call: 16_000])
    }

    /// A stall of both tracks within the bound is silence on each, before the first buffer as
    /// after it: each track's first buffer after it lies within the bound of where they reached.
    func testAShortStallOfBothTracksIsSilence() {
        let second = CallJournal.sampleRate
        var before = CallTimeline(start: t0)
        XCTAssertEqual(before.place(.microphone, hostTime: t0 + 3, frameCount: second), [.silence(3 * second), .frames(0..<second)])
        XCTAssertEqual(before.place(.call, hostTime: t0 + 3, frameCount: second), [.silence(3 * second), .frames(0..<second)])

        var middle = CallTimeline(start: t0)
        for at in 0..<2 {
            for track in CallTrack.allCases { _ = middle.place(track, hostTime: t0 + Double(at), frameCount: second) }
        }
        for track in CallTrack.allCases {
            XCTAssertEqual(middle.place(track, hostTime: t0 + 9, frameCount: second), [.silence(7 * second), .frames(0..<second)])
        }
        XCTAssertEqual(middle.written, [.microphone: 10 * second, .call: 10 * second])
    }

    /// A stall of both tracks longer than the bound costs its silence once: the first buffer
    /// after it moves the clock, and the timeline goes on in step — a quiet of minutes on the
    /// call track later is silence, a mark placed after the stall reads where its audio is,
    /// and both tracks end at one length.
    func testALongStallOfBothTracksCostsItsSilenceOnce() {
        let second = CallJournal.sampleRate
        var before = CallTimeline(start: t0)
        for at in 65..<70 {
            for track in CallTrack.allCases {
                XCTAssertEqual(before.place(track, hostTime: t0 + Double(at), frameCount: second), [.frames(0..<second)])
            }
        }
        XCTAssertEqual(before.time(at: t0 + 67.5), 2.5)
        XCTAssertEqual(before.end(at: t0 + 70), [.microphone: 0, .call: 0])
        XCTAssertEqual(before.written, [.microphone: 5 * second, .call: 5 * second])

        var middle = CallTimeline(start: t0)
        func deliver(_ track: CallTrack, _ seconds: Range<Int>) {
            for at in seconds { _ = middle.place(track, hostTime: t0 + Double(at), frameCount: second) }
        }
        deliver(.microphone, 0..<2)
        deliver(.call, 0..<2)
        XCTAssertEqual(middle.place(.microphone, hostTime: t0 + 62, frameCount: second), [.frames(0..<second)])
        XCTAssertEqual(middle.place(.call, hostTime: t0 + 62, frameCount: second), [.frames(0..<second)])
        deliver(.microphone, 63..<400)
        deliver(.call, 63..<100)
        XCTAssertEqual(middle.written, [.microphone: 340 * second, .call: 40 * second])
        XCTAssertEqual(middle.place(.call, hostTime: t0 + 400, frameCount: second), [.silence(300 * second), .frames(0..<second)])
        XCTAssertEqual(middle.time(at: t0 + 200), 140)
        XCTAssertEqual(middle.frame(at: t0 + 401), 341 * second)
        XCTAssertEqual(middle.end(at: t0 + 401), [.microphone: second, .call: 0])
        XCTAssertEqual(middle.written, [.microphone: 341 * second, .call: 341 * second])
    }

    /// Minutes with nothing on the call track while the microphone runs are a quiet, not a
    /// clock read wrong: the microphone vouches for the time, and the quiet is silence at once.
    func testAQuietOfMinutesOnTheCallTrackIsSilence() {
        let second = CallJournal.sampleRate
        var timeline = CallTimeline(start: t0)
        _ = timeline.place(.call, hostTime: t0, frameCount: buffer)
        for at in 0..<1_200 { _ = timeline.place(.microphone, hostTime: t0 + Double(at), frameCount: second) }
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 1_200, frameCount: buffer),
                       [.silence(1_200 * second - buffer), .frames(0..<buffer)])
        XCTAssertEqual(timeline.end(at: t0 + 1_200.02), [.microphone: buffer, .call: 0])
    }

    /// A buffer across the start keeps only what follows it, and one whose believed time is
    /// before it is left out; one stamped before it by more than the bound is not believed,
    /// and is written while the recording runs.
    func testABufferFromBeforeTheStart() {
        var timeline = CallTimeline(start: t0)
        XCTAssertEqual(timeline.place(.call, hostTime: t0 - 0.01, frameCount: buffer), [.frames(160..<buffer)])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 - 1, frameCount: buffer), [])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 - 3600, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 0.03, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.call], 160 + 2 * buffer)
        XCTAssertEqual(timeline.frame(at: t0 - 5), 0)
        XCTAssertEqual(timeline.frame(at: t0 + 0.05), 800)
    }

    /// A pause the user makes is cut out of both tracks: what comes after it follows what came
    /// before, on the track that was speaking and the one that was quiet. A buffer whose
    /// believed time is inside it is left out; one stamped inside it long after, by more than
    /// the bound, is not believed, and is written.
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
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 5.5, frameCount: buffer), [.silence(40_000), .frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 3, frameCount: buffer), [])
        XCTAssertEqual(timeline.written, [.microphone: 32_320, .call: 40_320])
        XCTAssertEqual(timeline.frame(at: t0 + 6), 48_000)
        XCTAssertEqual(timeline.time(at: t0 + 3.5), 2)
        XCTAssertEqual(timeline.time(at: t0 + 6.5), 3.5)

        let second = CallJournal.sampleRate
        for at in 6..<60 {
            for track in CallTrack.allCases { _ = timeline.place(track, hostTime: t0 + Double(at), frameCount: second) }
        }
        let before = timeline.written
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 3, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], before[.microphone]! + buffer)
    }

    /// A buffer on its way when the user pauses or resumes is placed by its own time, not by
    /// when it arrives: stamped before the pause, written; inside it, left out, before the
    /// resume or after it; across either edge, its recorded part. While paused, every later
    /// time reads as the pause's own place, so an hour ahead is left out with them. One whose
    /// time is not believed goes by the order of the calls: left out while paused, written
    /// once resumed.
    func testABufferOnItsWayAroundAPauseAndAResume() {
        var timeline = CallTimeline(start: t0)
        _ = timeline.place(.microphone, hostTime: t0, frameCount: 31_680)
        timeline.pause(at: t0 + 2)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 1.98, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 2, frameCount: buffer), [])
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 3600, frameCount: buffer), [])
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 - 3600, frameCount: buffer), [])
        XCTAssertEqual(timeline.offset, 0)
        timeline.resume(at: t0 + 5)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 4.98, frameCount: buffer), [])
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 4.99, frameCount: buffer), [.frames(160..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], 32_160)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 3600, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], 32_480)
        XCTAssertEqual(timeline.frame(at: t0 + 3600), 32_160)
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
    /// An end past the bound of where either reached is not believed, and the tracks end there.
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

        var atTheBound = CallTimeline(start: t0)
        _ = atTheBound.place(.microphone, hostTime: t0, frameCount: 16_000)
        XCTAssertEqual(atTheBound.end(at: t0 + 11), [.microphone: 160_000, .call: 176_000])
        var pastIt = CallTimeline(start: t0)
        _ = pastIt.place(.microphone, hostTime: t0, frameCount: 16_000)
        XCTAssertEqual(pastIt.end(at: t0 + 11.01), [.microphone: 0, .call: 16_000])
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

// MARK: - The contract over random buffers

/// Random calls on one true clock, both tracks following it — with quiets of up to fifteen
/// minutes on one track, stalls of both shorter and longer than the bound, audio delivered
/// again, times read wrong by an hour, a billion seconds or past any clock, twice in a row
/// too, and pauses with buffers on their way across them — and the contract checked on every
/// buffer: a believed one written whole after silence exactly when it is ahead of its track,
/// or left out for a believed time before the start or inside a pause; one not believed
/// written whole with no silence while recording, its time then reading as where it went, and
/// left out while paused; no silence past the bound of where either track had reached; a
/// mark placed by host time reading where its audio went; both tracks ending at one length.
/// Seeded, so a failure is the same on every run.
final class CallTimelineRandomTests: XCTestCase {

    /// SplitMix64: small, and the same numbers on every Mac.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func below(_ count: Int) -> Int { Int(next() % UInt64(max(count, 1))) }
        mutating func seconds(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &self) }
    }

    private let t0: TimeInterval = 86_400.25
    private let rate = Double(CallJournal.sampleRate)
    private let farthest = Double(Int32.max)

    /// What a buffer's stamp is: its true time, give or take jitter; audio delivered again;
    /// or a time read wrong.
    private enum Stamp { case real, again, wrong }

    func testRandomCallsKeepTheContract() {
        let bound = Int(CallTimeline.vouched * rate), tolerance = CallTimeline.tolerance
        var checked = (believed: 0, silence: 0, quietFilled: 0, quietFilledAfterLongStall: 0, notBelieved: 0, leftOutPaused: 0,
                       wrongTwice: 0, partial: 0, outside: 0, marks: 0, inPastPauseWritten: 0)
        for seed in 0..<500 {
            var random = Seeded(state: UInt64(seed))
            var timeline = CallTimeline(start: t0)
            var cursor: [CallTrack: TimeInterval] = [.microphone: t0, .call: t0]
            // The recorded stretches of the recording's clock, kept here as the pauses make them.
            var spans: [(from: TimeInterval, to: TimeInterval)] = [(t0, .infinity)]
            var pausedAt: TimeInterval?
            var wrongAgain: (track: CallTrack, time: TimeInterval)?
            var longStall = false
            func clock(_ hostTime: TimeInterval) -> TimeInterval {
                min(max(hostTime, t0 - farthest), t0 + farthest) - timeline.offset
            }
            for step in 0..<200 {
                let context = "seed \(seed), step \(step)"
                let roll = random.below(100)
                if roll < 3, wrongAgain == nil {
                    let now = cursor.values.max()!
                    if let from = pausedAt {
                        let resumed = now + random.seconds(0...30)
                        timeline.resume(at: resumed)
                        let to = max(clock(resumed), from)
                        spans.append((to, .infinity))
                        pausedAt = nil
                        // What was captured while paused may still be on its way.
                        for track in CallTrack.allCases { cursor[track] = max(cursor[track]!, resumed - random.seconds(0...0.05)) }
                    } else {
                        timeline.pause(at: now)
                        let at = max(clock(now), spans.last!.from)
                        spans[spans.count - 1].to = at
                        pausedAt = at
                    }
                    XCTAssertEqual(timeline.isPaused, pausedAt != nil, context)
                    continue
                }
                let lagging: CallTrack = cursor[.microphone]! <= cursor[.call]! ? .microphone : .call
                var track: CallTrack = random.below(4) == 0 ? (lagging == .microphone ? .call : .microphone) : lagging
                let frameCount = [1, 160, 320, 320, 320, 441, 1_024, 16_000, 160_000, 960_000][random.below(10)]
                let length = Double(frameCount) / rate
                var stamp = Stamp.real
                var hostTime = cursor[track]! + random.seconds(-0.005...0.005)
                if let again = wrongAgain {
                    track = again.track
                    hostTime = again.time
                    stamp = .wrong
                    wrongAgain = nil
                    checked.wrongTwice += 1
                } else {
                    switch roll {
                    case 3..<9:
                        cursor[track]! += [random.seconds(0.02...3), random.seconds(3...60), random.seconds(60...900)][random.below(3)]
                        hostTime = cursor[track]!
                    case 9..<12:
                        let stall = random.below(2) == 0 ? random.seconds(0.1...9) : random.seconds(11...120)
                        for each in CallTrack.allCases { cursor[each]! += stall }
                        longStall = longStall || stall > CallTimeline.vouched
                        hostTime = cursor[track]!
                    case 12..<16:
                        hostTime = cursor[track]! - random.seconds(0...1)
                        stamp = .again
                    case 16..<22:
                        let now = cursor[track]!
                        var wrong = [t0 + 3600, t0 - 3600, now + 1e9, now - 3600, now - 60, 1e18, -1e18, .nan, .infinity]
                        // Inside the last pause that has ended, on the host clock.
                        if spans.count > 1, spans[spans.count - 1].from > spans[spans.count - 2].to {
                            wrong.append((spans[spans.count - 2].to + spans[spans.count - 1].from) / 2 + timeline.offset)
                        }
                        hostTime = wrong[random.below(wrong.count)]
                        stamp = .wrong
                        if hostTime.isFinite, random.below(3) == 0 { wrongAgain = (track, hostTime + length) }
                    default: break
                    }
                }
                if stamp != .again { cursor[track]! += length }

                let end = timeline.written[track] ?? 0
                let ends = CallTrack.allCases.map { timeline.written[$0] ?? 0 }
                let offset = timeline.offset, paused = timeline.isPaused
                let at = hostTime.isFinite ? clock(hostTime) : .nan
                let place = hostTime.isFinite ? timeline.place(at: hostTime) : 0
                let believed = at.isFinite && ends.contains { abs(place - $0) <= bound }
                let writes = timeline.place(track, hostTime: hostTime, frameCount: frameCount)

                // What the writes add up to is what the track now holds; silence comes only
                // first, only for a gap, and never past the bound of where either had reached.
                var added = 0, ranges: [Range<Int>] = []
                for (index, write) in writes.enumerated() {
                    switch write {
                    case .silence(let count):
                        XCTAssertEqual(index, 0, "silence only ahead of the frames, \(context)")
                        XCTAssertGreaterThan(count, tolerance, context)
                        XCTAssertLessThanOrEqual(end + count, ends.max()! + bound, "silence past the bound, \(context)")
                        added += count
                    case .frames(let range):
                        ranges.append(range)
                        added += range.count
                    }
                }
                XCTAssertEqual(timeline.written[track] ?? 0, end + added, context)
                for (earlier, later) in zip(ranges, ranges.dropFirst()) { XCTAssertLessThan(earlier.upperBound, later.lowerBound, context) }
                XCTAssertTrue(ranges.allSatisfy { !$0.isEmpty && $0.lowerBound >= 0 && $0.upperBound <= frameCount }, context)

                if !believed {
                    if paused {
                        // Left out by the order of the calls, the clock as it was.
                        XCTAssertEqual(writes, [], context)
                        XCTAssertEqual(timeline.offset, offset, context)
                        checked.leftOutPaused += 1
                    } else {
                        // Never dropped for its time, no silence for it, and its time now reads
                        // as where it went, or where the other track is when this one is in a quiet.
                        XCTAssertEqual(writes, [.frames(0..<frameCount)], context)
                        if at.isFinite, spans.dropLast().contains(where: { $0.to < at }),
                           !spans.contains(where: { $0.from <= at && at < $0.to }), at >= t0 {
                            checked.inPastPauseWritten += 1
                        }
                        if at.isFinite {
                            let target = ends.max()! - end > bound ? ends.max()! : end
                            XCTAssertEqual(Double(timeline.frame(at: hostTime)), Double(target), accuracy: 1, context)
                        } else {
                            XCTAssertEqual(timeline.offset, offset, context)
                        }
                        checked.notBelieved += 1
                    }
                } else {
                    XCTAssertEqual(timeline.offset, offset, "a believed time moves no clock, \(context)")
                    checked.believed += 1
                    let whole = spans.contains { $0.from <= at && at + length <= $0.to }
                    let outside = spans.allSatisfy { $0.to <= at || $0.from >= at + length }
                    if whole {
                        if place > end + tolerance {
                            XCTAssertEqual(writes, [.silence(place - end), .frames(0..<frameCount)], context)
                            checked.silence += 1
                            if place - end > bound {
                                checked.quietFilled += 1
                                if longStall { checked.quietFilledAfterLongStall += 1 }
                            }
                        } else {
                            XCTAssertEqual(writes, [.frames(0..<frameCount)], context)
                        }
                        // A mark placed by host time at the end of a buffer stamped with its
                        // true time, and not behind its track, is where it ends in the file.
                        if stamp == .real, place >= end - tolerance {
                            XCTAssertEqual(Double(timeline.frame(at: hostTime + length)), Double(timeline.written[track]!),
                                           accuracy: Double(tolerance + 1), "a mark off its audio, \(context)")
                            checked.marks += 1
                        }
                    } else if outside {
                        XCTAssertEqual(writes, [], context)
                        checked.outside += 1
                    } else {
                        let recorded = spans.reduce(0.0) { $0 + max(0, min($1.to, at + length) - max($1.from, at)) }
                        XCTAssertEqual(Double(ranges.reduce(0) { $0 + $1.count }), recorded * rate, accuracy: Double(2 * spans.count),
                                       context)
                        checked.partial += 1
                    }
                }
            }
            let reached = timeline.written.values.max() ?? 0
            let before = timeline.written
            let owed = timeline.end(at: [cursor.values.max()!, t0 + 1e9, t0 - 1][random.below(3)])
            let mic = timeline.written[.microphone], call = timeline.written[.call]
            XCTAssertEqual(mic, call, "both tracks end at one length, seed \(seed)")
            XCTAssertGreaterThanOrEqual(mic ?? 0, reached, "seed \(seed)")
            XCTAssertLessThanOrEqual(mic ?? 0, reached + bound, "silence at the end past the bound, seed \(seed)")
            for track in CallTrack.allCases { XCTAssertEqual((before[track] ?? 0) + (owed[track] ?? 0), timeline.written[track], "seed \(seed)") }
        }
        // Every kind of buffer was met, so the loop checked what it says it checks.
        XCTAssertGreaterThan(checked.believed, 30_000)
        XCTAssertGreaterThan(checked.silence, 2_500)
        XCTAssertGreaterThan(checked.quietFilled, 1_000)
        XCTAssertGreaterThan(checked.quietFilledAfterLongStall, 500)
        XCTAssertGreaterThan(checked.notBelieved, 5_000)
        XCTAssertGreaterThan(checked.leftOutPaused, 1_000)
        XCTAssertGreaterThan(checked.wrongTwice, 500)
        XCTAssertGreaterThan(checked.partial, 500)
        XCTAssertGreaterThan(checked.outside, 5_000)
        XCTAssertGreaterThan(checked.marks, 15_000)
        XCTAssertGreaterThan(checked.inPastPauseWritten, 20)
    }
}
