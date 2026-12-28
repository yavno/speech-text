// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import SpeechTextCore

// MARK: - One timeline for two tracks (CallTimeline.swift)

final class CallTimelineTests: XCTestCase {

    /// Host time at the start, in seconds; a buffer is 20 ms, 320 samples at 16 kHz.
    private let t0: TimeInterval = 86_400.25
    private let buffer = 320

    /// A buffer of `frameCount` samples captured at `hostTime` and handed over the moment its
    /// last sample is in, unless `now` says otherwise.
    private func deliver(_ timeline: inout CallTimeline, _ track: CallTrack, _ hostTime: TimeInterval, _ frameCount: Int? = nil,
                         now: TimeInterval? = nil) -> [TimelineWrite] {
        let count = frameCount ?? buffer
        return timeline.place(track, hostTime: hostTime, frameCount: count,
                              now: now ?? hostTime + Double(count) / Double(CallJournal.sampleRate))
    }

    /// 20 ms buffers from `from` to `to` seconds after `t0` on each of `tracks`, each handed
    /// over as it ends; returns how many were written nowhere.
    private func run(_ timeline: inout CallTimeline, _ tracks: [CallTrack], _ from: Double, _ to: Double) -> Int {
        var dropped = 0
        for index in 0..<Int(((to - from) * 50).rounded()) {
            for track in tracks where deliver(&timeline, track, t0 + from + Double(index) * 0.02).isEmpty { dropped += 1 }
        }
        return dropped
    }

    func testBuffersInOrderFollowOneAnother() {
        var timeline = CallTimeline(start: t0)
        for index in 0..<50 {
            XCTAssertEqual(deliver(&timeline, .microphone, t0 + Double(index) * 0.02), [.frames(0..<buffer)])
        }
        XCTAssertEqual(timeline.written[.microphone], 50 * buffer)
        XCTAssertNil(timeline.written[.call])
    }

    /// A host time a little off where the track ends is the device's clock, not a gap.
    func testAHostTimeALittleOffIsWrittenStraightOn() {
        var timeline = CallTimeline(start: t0)
        _ = deliver(&timeline, .call, t0)
        XCTAssertEqual(deliver(&timeline, .call, t0 + 0.0205), [.frames(0..<buffer)])
        XCTAssertEqual(deliver(&timeline, .call, t0 + 0.0395), [.frames(0..<buffer)])
        XCTAssertEqual(deliver(&timeline, .call, t0 + 0.06 + 0.0099), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.call], 4 * buffer)
    }

    /// A stretch with no buffers is silence, put in with the first buffer after it.
    func testAGapIsSilence() {
        var timeline = CallTimeline(start: t0)
        _ = deliver(&timeline, .call, t0)
        XCTAssertEqual(deliver(&timeline, .call, t0 + 1), [.silence(16_000 - buffer), .frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.call], 16_000 + buffer)
        XCTAssertEqual(timeline.written[.call], timeline.frame(at: t0 + 1.02, now: t0 + 1.02))
        XCTAssertEqual(deliver(&timeline, .call, t0 + 1.02, 0), [])
    }

    /// A buffer stamped behind where its track has reached goes straight on, whole: no frame
    /// is trimmed for its time.
    func testABufferBehindItsTrackGoesStraightOnWhole() {
        var timeline = CallTimeline(start: t0)
        _ = deliver(&timeline, .microphone, t0)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 0.005), [.frames(0..<buffer)])
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 0.025), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], 3 * buffer)
    }

    /// The same half second delivered twice is written twice, and the track runs half a second
    /// ahead of the clock until its gaps take that back: here its next, longer than that, comes
    /// out that much shorter.
    func testTheSameHalfSecondTwiceIsKeptAndMendsAtTheNextGap() {
        var timeline = CallTimeline(start: t0)
        for index in Array(0..<25) + Array(0..<50) {
            XCTAssertEqual(deliver(&timeline, .microphone, t0 + Double(index) * 0.02, now: t0 + 1), [.frames(0..<buffer)])
        }
        for index in 0..<150 { _ = deliver(&timeline, .call, t0 + Double(index) * 0.02) }
        XCTAssertEqual(timeline.written, [.microphone: 24_000, .call: 48_000])
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 3), [.silence(24_000), .frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], timeline.frame(at: t0 + 3.02, now: t0 + 3.02))
        XCTAssertEqual(timeline.end(at: t0 + 3.02, now: t0 + 3.02), [.microphone: 0, .call: 320])
    }

    /// Both tracks are placed on one clock: the same moment is the same sample in both.
    func testBothTracksShareOneOrigin() {
        var timeline = CallTimeline(start: t0)
        for track in CallTrack.allCases {
            XCTAssertEqual(deliver(&timeline, track, t0 + 2), [.silence(32_000), .frames(0..<buffer)])
            XCTAssertEqual(deliver(&timeline, track, t0 + 2.02), [.frames(0..<buffer)])
        }
        XCTAssertEqual(timeline.written, [.microphone: 32_640, .call: 32_640])
        XCTAssertEqual(timeline.frame(at: t0 + 2.04, now: t0 + 2.04), 32_640)
    }

    /// An output buffer stamped ahead of the present by its device's latency is taken as given.
    func testATimeALittleAheadOfThePresentIsTakenAsGiven() {
        var timeline = CallTimeline(start: t0)
        XCTAssertEqual(deliver(&timeline, .call, t0 + 1.3, now: t0 + 1), [.silence(20_800), .frames(0..<buffer)])
        XCTAssertEqual(timeline.frame(at: t0 + 1.3, now: t0 + 1), 20_800)
    }

    /// One time an hour ahead is brought to the present and its lead: its silence is the lead
    /// and the 20 ms its buffer was late, the buffers after it go straight on, and the track is
    /// back in step at its next gap, longer than that.
    func testOneTimeAnHourAheadCostsTheLeadAndItsLateness() {
        var timeline = CallTimeline(start: t0)
        for index in 0..<10 {
            for track in CallTrack.allCases { _ = deliver(&timeline, track, t0 + Double(index) * 0.02) }
        }
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 0.2 + 3600, now: t0 + 0.22), [.silence(8_320), .frames(0..<buffer)])
        for index in 11..<20 {
            XCTAssertEqual(deliver(&timeline, .microphone, t0 + Double(index) * 0.02), [.frames(0..<buffer)])
        }
        for index in 10..<20 { XCTAssertEqual(deliver(&timeline, .call, t0 + Double(index) * 0.02), [.frames(0..<buffer)]) }
        XCTAssertEqual(timeline.written, [.microphone: 14_720, .call: 6_400])
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 1.4), [.silence(7_680), .frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], timeline.frame(at: t0 + 1.42, now: t0 + 1.42))
    }

    /// Two times in a row a billion seconds ahead cost no more than one: the second follows
    /// the first, and nothing is lost.
    func testTwoTimesInARowFarAheadCostNoMoreThanOne() {
        var timeline = CallTimeline(start: t0)
        for index in 0..<10 { _ = deliver(&timeline, .microphone, t0 + Double(index) * 0.02) }
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 1e9, now: t0 + 0.22), [.silence(8_320), .frames(0..<buffer)])
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 1e9 + 0.02, now: t0 + 0.24), [.frames(0..<buffer)])
        for index in 12..<20 { XCTAssertEqual(deliver(&timeline, .microphone, t0 + Double(index) * 0.02), [.frames(0..<buffer)]) }
        XCTAssertEqual(timeline.written[.microphone], 14_720)
    }

    /// A time before the start is brought to it: the buffer is written from there, whole, and
    /// nothing is placed before the start.
    func testATimeBeforeTheStartIsBroughtToIt() {
        var timeline = CallTimeline(start: t0)
        XCTAssertEqual(deliver(&timeline, .call, t0 - 0.01), [.frames(0..<buffer)])
        XCTAssertEqual(deliver(&timeline, .call, t0 - 3600, now: t0 + 0.03), [.frames(0..<buffer)])
        XCTAssertEqual(deliver(&timeline, .call, -1e18, now: t0 + 0.05), [.frames(0..<buffer)])
        XCTAssertEqual(deliver(&timeline, .call, t0 + 0.06), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.call], 4 * buffer)
        XCTAssertEqual(timeline.frame(at: t0 - 5, now: t0 + 1), 0)
    }

    /// A time that is no number has no place: its buffer is written straight on while the
    /// recording runs and left out while it is paused; a mark with none is the present. An
    /// infinite time is brought to the nearer edge.
    func testATimeThatIsNoNumberOrInfinite() {
        var timeline = CallTimeline(start: t0)
        XCTAssertEqual(deliver(&timeline, .call, .nan, now: t0 + 1), [.frames(0..<buffer)])
        XCTAssertEqual(deliver(&timeline, .call, -.infinity, now: t0 + 1), [.frames(0..<buffer)])
        XCTAssertEqual(deliver(&timeline, .call, .infinity, now: t0 + 1), [.silence(23_360), .frames(0..<buffer)])
        XCTAssertEqual(timeline.frame(at: .nan, now: t0 + 1), 16_000)
        timeline.pause(at: .infinity, now: t0 + 1.1)
        XCTAssertTrue(timeline.isPaused)
        XCTAssertEqual(deliver(&timeline, .call, .nan, now: t0 + 2), [])
        XCTAssertEqual(timeline.end(at: .nan, now: .nan), [.microphone: 25_600, .call: 1_280])
    }

    /// A stall of both tracks is silence on each, however long, before the first buffer as
    /// after it.
    func testAStallOfBothTracksIsSilence() {
        let second = CallJournal.sampleRate
        var before = CallTimeline(start: t0)
        XCTAssertEqual(deliver(&before, .microphone, t0 + 65, second), [.silence(65 * second), .frames(0..<second)])
        XCTAssertEqual(deliver(&before, .call, t0 + 65, second), [.silence(65 * second), .frames(0..<second)])

        var middle = CallTimeline(start: t0)
        for at in 0..<2 {
            for track in CallTrack.allCases { _ = deliver(&middle, track, t0 + Double(at), second) }
        }
        for track in CallTrack.allCases {
            XCTAssertEqual(deliver(&middle, track, t0 + 62, second), [.silence(60 * second), .frames(0..<second)])
        }
        XCTAssertEqual(middle.written, [.microphone: 63 * second, .call: 63 * second])
    }

    /// After a stall of both tracks of a minute, a quiet of minutes on the call track is
    /// silence, a mark lands where its audio is, and both tracks end at one length.
    func testAQuietAfterAStallIsSilenceAndTheTracksEndTogether() {
        let second = CallJournal.sampleRate
        var timeline = CallTimeline(start: t0)
        func each(_ track: CallTrack, _ seconds: Range<Int>) {
            for at in seconds { _ = deliver(&timeline, track, t0 + Double(at), second) }
        }
        each(.microphone, 0..<2)
        each(.call, 0..<2)
        each(.microphone, 62..<400)
        each(.call, 62..<100)
        XCTAssertEqual(deliver(&timeline, .call, t0 + 400, second), [.silence(300 * second), .frames(0..<second)])
        XCTAssertEqual(timeline.time(at: t0 + 200, now: t0 + 401), 200)
        XCTAssertEqual(timeline.end(at: t0 + 401, now: t0 + 401), [.microphone: second, .call: 0])
        XCTAssertEqual(timeline.written, [.microphone: 401 * second, .call: 401 * second])
    }

    /// A quiet on the call track, then a stall of both with the call's buffer first: the
    /// tracks are in step after it (the verifier's case).
    func testAStallAfterAShortQuietKeepsTheTracksInStep() {
        var timeline = CallTimeline(start: t0)
        _ = run(&timeline, [.microphone, .call], 0, 10)
        _ = run(&timeline, [.microphone], 10, 16)
        _ = run(&timeline, [.call, .microphone], 31, 90)
        XCTAssertEqual(timeline.written, [.microphone: 90 * 16_000, .call: 90 * 16_000])
    }

    /// Minutes with nothing on the call track while the microphone runs are silence.
    func testAQuietOfMinutesOnTheCallTrackIsSilence() {
        let second = CallJournal.sampleRate
        var timeline = CallTimeline(start: t0)
        _ = deliver(&timeline, .call, t0)
        for at in 0..<1_200 { _ = deliver(&timeline, .microphone, t0 + Double(at), second) }
        XCTAssertEqual(deliver(&timeline, .call, t0 + 1_200), [.silence(1_200 * second - buffer), .frames(0..<buffer)])
        XCTAssertEqual(timeline.end(at: t0 + 1_200.02, now: t0 + 1_200.02), [.microphone: buffer, .call: 0])
    }

    /// A pause the user makes is cut out of both tracks: what comes after it follows what came
    /// before, on the track that was speaking and the one that was quiet, and a buffer stamped
    /// inside it is left out whenever it arrives.
    func testAPauseIsCutOutOfBothTracks() {
        var timeline = CallTimeline(start: t0)
        XCTAssertEqual(deliver(&timeline, .microphone, t0, 32_000), [.frames(0..<32_000)])
        timeline.pause(at: t0 + 2, now: t0 + 2)
        XCTAssertTrue(timeline.isPaused)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 3), [])
        XCTAssertEqual(deliver(&timeline, .call, t0 + 4), [])
        timeline.resume(at: t0 + 5, now: t0 + 5)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 5), [.frames(0..<buffer)])
        XCTAssertEqual(deliver(&timeline, .call, t0 + 5.5), [.silence(40_000), .frames(0..<buffer)])
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 3, now: t0 + 6), [])
        XCTAssertEqual(timeline.written, [.microphone: 32_320, .call: 40_320])
        XCTAssertEqual(timeline.frame(at: t0 + 6, now: t0 + 6), 48_000)
        XCTAssertEqual(timeline.time(at: t0 + 3.5, now: t0 + 6), 2)
        XCTAssertEqual(timeline.time(at: t0 + 6.5, now: t0 + 6.5), 3.5)
    }

    /// A second pause changes nothing, nor does a resume without a pause or a pause after the
    /// end; a pause stamped before the last resume begins at it, one before the start at the
    /// start, and a resume stamped before its pause ends it where it began.
    func testWhatAPauseOrAResumeOutOfTurnDoes() {
        var timeline = CallTimeline(start: t0)
        timeline.resume(at: t0 + 1, now: t0 + 1)
        XCTAssertFalse(timeline.isPaused)
        _ = deliver(&timeline, .microphone, t0, 32_000)
        timeline.pause(at: t0 + 2, now: t0 + 2)
        timeline.pause(at: t0 + 3, now: t0 + 3)
        timeline.resume(at: t0 + 4, now: t0 + 4)
        XCTAssertEqual(timeline.frame(at: t0 + 5, now: t0 + 5), 48_000)
        timeline.pause(at: t0 + 1, now: t0 + 5.5)
        timeline.resume(at: t0 + 6, now: t0 + 6)
        XCTAssertEqual(timeline.frame(at: t0 + 7, now: t0 + 7), 48_000)
        timeline.pause(at: t0 + 8, now: t0 + 8)
        timeline.resume(at: t0 + 7, now: t0 + 8.5)
        XCTAssertEqual(timeline.frame(at: t0 + 9, now: t0 + 9), 80_000)

        var early = CallTimeline(start: t0)
        early.pause(at: t0 - 5, now: t0 + 0.5)
        early.resume(at: t0 + 1, now: t0 + 1)
        XCTAssertEqual(early.frame(at: t0 + 2, now: t0 + 2), 16_000)
        _ = early.end(at: t0 + 3, now: t0 + 3)
        early.pause(at: t0 + 4, now: t0 + 4)
        XCTAssertFalse(early.isPaused)
    }

    /// A buffer on its way when the user pauses or resumes is placed by its own time, not by
    /// when it arrives: stamped before the pause, written up to it; inside it, left out, before
    /// the resume or after it; across the resume, its recorded part. A time wrongly ahead
    /// while paused is brought to the present and lands in the pause: left out.
    func testABufferOnItsWayAroundAPauseAndAResume() {
        var timeline = CallTimeline(start: t0)
        _ = deliver(&timeline, .microphone, t0, 31_680)
        timeline.pause(at: t0 + 2, now: t0 + 2)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 1.98, now: t0 + 2.01), [.frames(0..<buffer)])
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 1.99, now: t0 + 2.02), [.frames(0..<160)])
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 2), [])
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 3600, now: t0 + 3), [])
        timeline.resume(at: t0 + 5, now: t0 + 5)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 4.98, now: t0 + 5.01), [])
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 4.99, now: t0 + 5.02), [.frames(160..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], 32_320)
    }

    /// A buffer across the pause's start or its end keeps only its recorded part.
    func testABufferAcrossAPauseKeepsItsRecordedPart() {
        var timeline = CallTimeline(start: t0)
        _ = deliver(&timeline, .microphone, t0, 31_840)
        timeline.pause(at: t0 + 2, now: t0 + 2)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 1.99, 640, now: t0 + 2.1), [.frames(0..<160)])
        timeline.resume(at: t0 + 5, now: t0 + 5)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 4.99, 640), [.frames(160..<640)])
        XCTAssertEqual(timeline.written[.microphone], 32_480)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 5.03, 640), [.frames(0..<640)])
        timeline.pause(at: t0 + 5.08, now: t0 + 5.08)
        timeline.resume(at: t0 + 5.09, now: t0 + 5.09)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 5.07, 640), [.frames(0..<160), .frames(320..<640)])
        XCTAssertEqual(timeline.written[.microphone], 33_600)
    }

    /// A pause after a stall loses nothing after the resume, and the next pause is honoured
    /// (the verifier's cases).
    func testAPauseAfterAStallLosesNothingAndTheNextIsHonoured() {
        var timeline = CallTimeline(start: t0)
        _ = run(&timeline, [.microphone], 0, 1)
        timeline.pause(at: t0 + 12, now: t0 + 12)
        timeline.resume(at: t0 + 612, now: t0 + 612)
        XCTAssertEqual(run(&timeline, [.microphone], 612, 672), 0)
        timeline.pause(at: t0 + 672, now: t0 + 672)
        let before = timeline.written[.microphone]
        XCTAssertEqual(run(&timeline, [.microphone], 672, 678), 300)
        XCTAssertEqual(timeline.written[.microphone], before)
        XCTAssertEqual(before, 72 * 16_000)
    }

    /// A wrong time before a pause loses nothing after the resume (the verifier's case).
    func testAPauseAfterAWrongTimeLosesNothing() {
        var timeline = CallTimeline(start: t0)
        _ = run(&timeline, [.microphone], 0, 1)
        _ = deliver(&timeline, .microphone, t0 - 29, now: t0 + 1.02)
        timeline.pause(at: t0 + 1.02, now: t0 + 1.02)
        timeline.resume(at: t0 + 601.02, now: t0 + 601.02)
        XCTAssertEqual(run(&timeline, [.microphone], 601.02, 661.02), 0)
    }

    /// The end pads both tracks to one length: where the end falls, read as a buffer's time
    /// is, or where the longer ends; a pause under way ends the recording where it began.
    func testTheEndGivesBothTracksOneLength() {
        var timeline = CallTimeline(start: t0)
        _ = deliver(&timeline, .microphone, t0, 32_480)
        _ = deliver(&timeline, .call, t0, 16_000)
        XCTAssertEqual(timeline.end(at: t0 + 2.5, now: t0 + 2.5), [.microphone: 7_520, .call: 24_000])
        XCTAssertEqual(timeline.written, [.microphone: 40_000, .call: 40_000])
        XCTAssertEqual(deliver(&timeline, .call, t0 + 2.6), [])
        XCTAssertEqual(timeline.end(at: t0 + 3, now: t0 + 3), [:])

        var long = CallTimeline(start: t0)
        _ = deliver(&long, .call, t0, 48_000)
        XCTAssertEqual(long.end(at: t0 + 2, now: t0 + 3), [.microphone: 48_000, .call: 0])

        var paused = CallTimeline(start: t0)
        paused.pause(at: t0 + 2, now: t0 + 2)
        XCTAssertEqual(paused.end(at: t0 + 10, now: t0 + 10), [.microphone: 32_000, .call: 32_000])

        var ahead = CallTimeline(start: t0)
        _ = deliver(&ahead, .microphone, t0, 16_000)
        XCTAssertEqual(ahead.end(at: 1e18, now: t0 + 1), [.microphone: 8_000, .call: 24_000])
    }

    /// A mark placed by host time is read as a buffer's time is.
    func testAMarkIsReadAsABuffersTimeIs() {
        var timeline = CallTimeline(start: t0)
        timeline.pause(at: t0 + 10, now: t0 + 10)
        timeline.resume(at: t0 + 20, now: t0 + 20)
        XCTAssertEqual(timeline.time(at: t0 + 5, now: t0 + 30), 5)
        XCTAssertEqual(timeline.time(at: t0 + 15, now: t0 + 30), 10)
        XCTAssertEqual(timeline.time(at: t0 + 25, now: t0 + 30), 15)
        XCTAssertEqual(timeline.time(at: t0 + 3600, now: t0 + 30), 20.5)
        XCTAssertEqual(timeline.time(at: t0 - 3600, now: t0 + 30), 0)
    }

    /// The numbers, written out: a gap of 11 ms is silence and one of 9 ms is not; a time
    /// 0.4 s ahead of the present is taken as given and one 0.6 s ahead is brought back to
    /// 0.5 s; no time reads later than a day after the start.
    func testTheNumbersAsDecided() {
        var eleven = CallTimeline(start: t0)
        _ = deliver(&eleven, .microphone, t0)
        XCTAssertEqual(deliver(&eleven, .microphone, t0 + 0.031), [.silence(176), .frames(0..<buffer)])
        var nine = CallTimeline(start: t0)
        _ = deliver(&nine, .microphone, t0)
        XCTAssertEqual(deliver(&nine, .microphone, t0 + 0.029), [.frames(0..<buffer)])

        var near = CallTimeline(start: t0)
        XCTAssertEqual(deliver(&near, .call, t0 + 1.4, now: t0 + 1), [.silence(22_400), .frames(0..<buffer)])
        var far = CallTimeline(start: t0)
        XCTAssertEqual(deliver(&far, .call, t0 + 1.6, now: t0 + 1), [.silence(24_000), .frames(0..<buffer)])

        var day = CallTimeline(start: t0)
        _ = deliver(&day, .microphone, t0, 16_000)
        XCTAssertEqual(day.frame(at: 1e15, now: 1e15), 86_400 * 16_000)
        XCTAssertEqual(day.end(at: 1e15, now: 1e15), [.microphone: 86_400 * 16_000 - 16_000, .call: 86_400 * 16_000])
    }

    /// No track is longer than a day, counted in samples, whatever a caller passes: silence gives
    /// way to the audio after it, so a buffer that fits is kept whole, and only frames past the
    /// day are left out — of a buffer with no time at all too.
    func testNoTrackIsLongerThanADay() {
        let day = 86_400 * 16_000
        var far = CallTimeline(start: t0)
        XCTAssertEqual(deliver(&far, .call, 1e15, now: 1e15), [.silence(day - buffer), .frames(0..<buffer)])
        XCTAssertEqual(deliver(&far, .call, 1e15, now: 1e15), [])
        XCTAssertEqual(deliver(&far, .call, .nan), [])
        XCTAssertEqual(far.end(at: 1e15, now: 1e15), [.microphone: day, .call: 0])

        var full = CallTimeline(start: t0)
        XCTAssertEqual(deliver(&full, .microphone, t0, day - 1_000), [.frames(0..<day - 1_000)])
        XCTAssertEqual(deliver(&full, .microphone, t0 + 86_399.97), [.silence(520), .frames(0..<buffer)])
        XCTAssertEqual(deliver(&full, .microphone, t0 + 86_399.99), [.frames(0..<160)])
        XCTAssertEqual(full.written[.microphone], day)
        XCTAssertEqual(full.place(.call, hostTime: .nan, frameCount: .max, now: t0), [.frames(0..<day)])
        XCTAssertEqual(full.end(at: t0 + 1, now: t0 + 1), [.microphone: 0, .call: 0])
    }

    /// A pause and a resume are read as a buffer's time is: one stamped an hour ahead is
    /// brought to the present and its lead, so it owes no hour of silence and drops no hour
    /// of buffers; one with no time is the present.
    func testAPauseOrAResumeIsReadAsABuffersTimeIs() {
        var pause = CallTimeline(start: t0)
        _ = deliver(&pause, .microphone, t0, 16_000)
        pause.pause(at: t0 + 3600, now: t0 + 1)
        XCTAssertEqual(pause.end(at: t0 + 1, now: t0 + 1), [.microphone: 8_000, .call: 24_000])

        var resume = CallTimeline(start: t0)
        _ = deliver(&resume, .microphone, t0, 16_000)
        resume.pause(at: t0 + 1, now: t0 + 1)
        resume.resume(at: t0 + 3600, now: t0 + 2)
        XCTAssertEqual(deliver(&resume, .microphone, t0 + 10), [.silence(120_000), .frames(0..<buffer)])

        var present = CallTimeline(start: t0)
        present.pause(at: .nan, now: t0 + 2)
        present.resume(at: .nan, now: t0 + 3)
        XCTAssertEqual(present.time(at: t0 + 4, now: t0 + 4), 3)
    }

    /// The caller places everything its captures hold before it ends the recording: a buffer
    /// handed over after the end is not written.
    func testABufferAfterTheEndIsNotWritten() {
        var timeline = CallTimeline(start: t0)
        _ = deliver(&timeline, .microphone, t0)
        _ = timeline.end(at: t0 + 0.04, now: t0 + 0.04)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 0.02, now: t0 + 0.05), [])
        XCTAssertEqual(timeline.written, [.microphone: 640, .call: 640])
    }

    /// A pause is known only once it is called: what was placed before that, stamped after
    /// the pause's time, stays written, and the track is ahead by it until its gaps take it back.
    func testAPauseCalledLateKeepsWhatWasAlreadyWritten() {
        var timeline = CallTimeline(start: t0)
        for index in 0..<52 { _ = deliver(&timeline, .microphone, t0 + Double(index) * 0.02) }
        timeline.pause(at: t0 + 1, now: t0 + 1.04)
        XCTAssertEqual(timeline.written[.microphone], 16_640)
        timeline.resume(at: t0 + 2, now: t0 + 2)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 2), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], 16_960)
        XCTAssertEqual(timeline.frame(at: t0 + 2.02, now: t0 + 2.02), 16_320)
    }

    /// A stamp wrongly ahead costs the lead and however late its buffer was handed over: a
    /// buffer captured 10 s in and handed over 3 s late puts 3.52 s of silence before it.
    func testAWrongStampOnALateBufferCostsTheLeadAndItsLateness() {
        var timeline = CallTimeline(start: t0)
        _ = deliver(&timeline, .microphone, t0, 160_000)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 3600, now: t0 + 13.02), [.silence(56_320), .frames(0..<buffer)])
    }

    /// A stamp wrongly ahead, brought into a pause under way, leaves out a buffer captured
    /// before the pause.
    func testAWrongStampBroughtIntoAPauseLeavesOutABufferCapturedBeforeIt() {
        var timeline = CallTimeline(start: t0)
        _ = deliver(&timeline, .microphone, t0, 16_000)
        timeline.pause(at: t0 + 1.02, now: t0 + 1.02)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 3600, now: t0 + 1.03), [])
        XCTAssertEqual(timeline.written[.microphone], 16_000)
    }

    /// A gap shorter than the lead a track has is not silence: it takes back that much of the
    /// lead. Once its gaps add up to the lead, the next is silence for what is left of it.
    func testAGapShorterThanATracksLeadShortensIt() {
        var timeline = CallTimeline(start: t0)
        for index in Array(0..<25) + Array(0..<50) { _ = deliver(&timeline, .microphone, t0 + Double(index) * 0.02, now: t0 + 1) }
        XCTAssertEqual(timeline.written[.microphone], 24_000)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 1.2), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], 24_320)
        XCTAssertEqual(deliver(&timeline, .microphone, t0 + 1.62), [.silence(1_600), .frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], timeline.frame(at: t0 + 1.64, now: t0 + 1.64))
    }

    /// Two devices that drift apart by 100 ppm over two hours with no gap: one running fast
    /// ends 0.72 s ahead of the clock; one running slow is held to it by about 71 silences of
    /// about the tolerance, spliced into its audio.
    func testTwoHoursOfDrift() {
        var fast = CallTimeline(start: t0), slow = CallTimeline(start: t0)
        var spliced: [Int] = []
        for index in 0..<360_000 {
            _ = deliver(&fast, .microphone, t0 + Double(index) * 0.019_998)
            for case .silence(let count) in deliver(&slow, .microphone, t0 + Double(index) * 0.020_002) { spliced.append(count) }
        }
        XCTAssertEqual(fast.written[.microphone]! - fast.frame(at: t0 + 360_000 * 0.019_998, now: t0 + 7_200), 11_520, accuracy: 1)
        XCTAssertEqual(spliced.count, 71)
        XCTAssertTrue(spliced.allSatisfy { (161...162).contains($0) }, "\(Set(spliced))")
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
            let writes = timeline.place(track, hostTime: time, frameCount: buffer, now: time + 0.02)
            try samples.withUnsafeBufferPointer { try writer.append(writes, of: $0, to: track) }
        }
        for (track, owed) in timeline.end(at: t0 + 1.5, now: t0 + 1.5) { try writer.appendSilence(owed, to: track) }
        writer.close()
        let replay = try CallJournal.replay(directory: directory)
        XCTAssertEqual(replay.samples, [.microphone: 24_000, .call: 24_000])
        let microphone = try Data(contentsOf: CallJournal.url(of: .microphone, in: directory))
        let read = stride(from: 0, to: 800, by: 2).map { Int16(bitPattern: UInt16(microphone[$0]) | UInt16(microphone[$0 + 1]) << 8) }
        XCTAssertEqual(read, samples + samples.prefix(80))
    }

    /// A write that throws ends the recording with what there is: the end closes the timeline,
    /// the silence it counts as owed is not written — it is counted from samples that never
    /// reached the file — and each file holds its own track from the start, in place, the two
    /// of different lengths as a crash leaves them.
    func testAWriteThatThrowsEndsTheRecordingWithWhatThereIs() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CallTimelineTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = CallJournalStart(id: UUID(), started: NoteDate(Date(), in: .current), app: "Zoom", audio: .doNotKeep)
        let writer = try CallJournalWriter(directory: directory, start: start)
        var timeline = CallTimeline(start: t0)
        let samples = (0..<buffer).map { Int16($0 + 1) }
        func write(_ track: CallTrack, _ hostTime: TimeInterval) throws {
            let writes = deliver(&timeline, track, hostTime)
            try samples.withUnsafeBufferPointer { try writer.append(writes, of: $0, to: track) }
        }
        try write(.microphone, t0)
        try write(.call, t0 + 0.5)
        let disk = try WritersFile(CallJournal.url(of: .microphone, in: directory))
        let refusing = try XCTUnwrap(FileHandle(forReadingAtPath: "/dev/null"))
        disk.replace(with: refusing.fileDescriptor)
        XCTAssertThrowsError(try write(.microphone, t0 + 1))
        XCTAssertEqual(timeline.written, [.microphone: 16_320, .call: 8_320])
        _ = timeline.end(at: t0 + 1.02, now: t0 + 1.02)
        XCTAssertEqual(deliver(&timeline, .call, t0 + 1), [])
        disk.restore()
        try writer.stop(audio: nil)
        XCTAssertEqual(try CallJournal.replay(directory: directory).samples, [.microphone: 320, .call: 8_320])
        let microphone = try Data(contentsOf: CallJournal.url(of: .microphone, in: directory))
        XCTAssertEqual(microphone, samples.withUnsafeBufferPointer { Data(buffer: $0) })
    }
}

// MARK: - Random calls against what really happened

/// Random calls scripted on a true clock — each track's buffers captured at true instants and
/// handed over a little after, now and then late or twice; real quiets on one track, real
/// stalls of both, real pauses with the tap still capturing through them; and a few stamps
/// that are wrong — with the timeline judged against a model of the correct recording built
/// from the script alone: a true moment's place is its time since the start less the pauses
/// clicked by then, worked out here and never asked of the timeline. Seeded, so a failure is
/// the same on every run.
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

    /// One buffer handed over: captured at `time`, carrying `stamp` — its time, or a wrong
    /// one — at `now`; `again` for the same buffer handed over a second time.
    private struct Delivery {
        var track: CallTrack
        var time: TimeInterval
        var stamp: TimeInterval
        var now: TimeInterval
        var again: Bool
    }

    private enum Event {
        case deliver(Delivery)
        case pause(TimeInterval)
        case resume(TimeInterval)

        var now: TimeInterval {
            switch self {
            case .deliver(let delivery): delivery.now
            case .pause(let at), .resume(let at): at
            }
        }

        /// A click goes before a buffer handed over at the same moment.
        var order: Int {
            if case .deliver = self { return 1 }
            return 0
        }
    }

    private typealias Stretch = (from: TimeInterval, to: TimeInterval)

    private let rate = Double(CallJournal.sampleRate)

    func testRandomCallsMatchWhatReallyHappened() {
        let tolerance = Double(CallTimeline.tolerance)
        var counts = (deliveries: 0, inStep: 0, marks: 0, inStepTogether: 0, quietsFilled: 0, stallsFilled: 0, leftOutInPause: 0,
                      acrossAnEdge: 0, again: 0, wrong: 0, wrongWhole: 0, mended: 0)
        for seed in 0..<60 {
            var random = Seeded(state: UInt64(seed) &+ 1)
            let t0 = 86_400.25 + random.seconds(0...1_000)
            let duration = [0.02, 0.1][random.below(2)]
            let frameCount = Int((duration * rate).rounded())
            let length = random.seconds(60...300)

            // What really happened.
            var stalls: [Stretch] = []
            for _ in 0..<(2 + random.below(9)) {
                let from = t0 + random.seconds(1...length)
                stalls.append((from, from + (random.below(4) == 0 ? random.seconds(11...120) : random.seconds(0.05...3))))
            }
            var quiets: [CallTrack: [Stretch]] = [.microphone: [], .call: []]
            for _ in 0..<(1 + random.below(6)) {
                let from = t0 + random.seconds(1...length)
                let quiet = [random.seconds(0.05...5), random.seconds(5...60), random.seconds(60...300)][random.below(3)]
                quiets[.call]!.append((from, from + quiet))
            }
            for _ in 0..<random.below(4) {
                let from = t0 + random.seconds(1...length)
                quiets[.microphone]!.append((from, from + random.seconds(0.05...10)))
            }
            var pauses: [Stretch] = []
            var nextPause = t0 + random.seconds(2...20)
            for _ in 0..<random.below(3) {
                let to = nextPause + random.seconds(1...120)
                guard to < t0 + length - 1 else { break }
                pauses.append((nextPause, to))
                nextPause = to + random.seconds(1...60)
            }
            var events: [Event] = pauses.flatMap { [Event.pause($0.from), .resume($0.to)] }
            for track in CallTrack.allCases {
                let phase = random.seconds(0...duration)
                var handed = t0
                for index in 0... {
                    let time = t0 + phase + Double(index) * duration
                    guard time + duration <= t0 + length else { break }
                    if (stalls + quiets[track]!).contains(where: { $0.from < time + duration && time < $0.to }) { continue }
                    // The microphone hands a buffer over once its last sample is in; an output
                    // device stamps one with when it will be heard, up to 0.3 s from now.
                    var now = time + duration + (track == .microphone ? random.seconds(0.001...0.03) : random.seconds(-0.3...0.03))
                    if random.below(50) == 0 { now += random.seconds(0.2...3) }
                    handed = max(now, handed + 0.0001)
                    var stamp = time
                    if random.below(1_500) == 0 {
                        stamp = [time + 3600, time - 3600, time + 1e9, time - 1e9, time + 5, time - 5, .nan, .infinity,
                                 -.infinity][random.below(9)]
                    }
                    events.append(.deliver(Delivery(track: track, time: time, stamp: stamp, now: handed, again: false)))
                    if random.below(2_000) == 0 {
                        handed += 0.0005
                        events.append(.deliver(Delivery(track: track, time: time, stamp: stamp, now: handed, again: true)))
                    }
                }
            }
            events.sort { ($0.now, $0.order) < ($1.now, $1.order) }

            /// The correct recording's place of a true moment, in seconds: its time since the
            /// start less the pauses clicked by `now`, one still open running on.
            func place(_ time: TimeInterval, knownAt now: TimeInterval) -> Double {
                var paused = 0.0
                for pause in pauses where pause.from <= now {
                    paused += max(0, min(time, pause.to <= now ? pause.to : .infinity) - pause.from)
                }
                return max(time, t0) - t0 - paused
            }

            var timeline = CallTimeline(start: t0)
            // How many samples a track may be ahead of its true place, from audio handed over
            // twice or stamped too far on, until a real gap at least that long.
            var lead: [CallTrack: Double] = [.microphone: 0, .call: 0]
            var previousEnd: [CallTrack: TimeInterval] = [.microphone: t0, .call: t0]
            var inStep: [CallTrack: Bool] = [.microphone: true, .call: true]
            var lastNow = t0
            for event in events {
                guard case .deliver(let delivery) = event else {
                    if case .pause(let at) = event { timeline.pause(at: at, now: at) }
                    if case .resume(let at) = event { timeline.resume(at: at, now: at) }
                    continue
                }
                let track = delivery.track, time = delivery.time, now = delivery.now
                lastNow = max(lastNow, now)
                let context = "seed \(seed), \(track) captured \(time - t0) s in, handed over at \(now - t0)"
                let before = timeline.written[track] ?? 0
                let writes = timeline.place(track, hostTime: delivery.stamp, frameCount: frameCount, now: now)
                counts.deliveries += 1

                var silence = 0, written = 0, ranges: [Range<Int>] = []
                for (index, write) in writes.enumerated() {
                    switch write {
                    case .silence(let count):
                        XCTAssertEqual(index, 0, "silence only ahead of the frames, \(context)")
                        silence = count
                    case .frames(let range):
                        ranges.append(range)
                        written += range.count
                    }
                }
                let after = timeline.written[track] ?? 0
                XCTAssertEqual(after, before + silence + written, context)
                for (earlier, later) in zip(ranges, ranges.dropFirst()) { XCTAssertLessThan(earlier.upperBound, later.lowerBound, context) }
                XCTAssertTrue(ranges.allSatisfy { !$0.isEmpty && $0.lowerBound >= 0 && $0.upperBound <= frameCount }, context)
                // No silence carries a track past real time.
                if silence > 0 {
                    XCTAssertLessThanOrEqual(Double(before + silence), place(now + CallTimeline.lead, knownAt: now) * rate + 1,
                                             "silence past real time, \(context)")
                }

                let known = pauses.filter { $0.from <= now }
                let pausedNow = known.contains { $0.to > now }
                func overlap(_ from: TimeInterval, _ to: TimeInterval, _ stretches: [Stretch]) -> Double {
                    stretches.reduce(0) { $0 + max(0, min(to, $1.to > now ? .infinity : $1.to) - max(from, $1.from)) }
                }
                let inKnownPause = overlap(time, time + duration, known)
                let inPauseToCome = pauses.filter { $0.from > now }.reduce(0.0) { $0 + max(0, min(time + duration, $1.to) - max(time, $1.from)) }

                if delivery.stamp == time {
                    // Its frames in recorded time are written, all of them, once each time it is handed over.
                    if inKnownPause == 0 {
                        XCTAssertEqual(ranges, [0..<frameCount], "a frame lost, \(context)")
                    } else {
                        XCTAssertEqual(Double(written), (duration - inKnownPause) * rate, accuracy: 2, context)
                        if written == 0 { counts.leftOutInPause += 1 } else { counts.acrossAnEdge += 1 }
                    }
                    if delivery.again {
                        lead[track]! += Double(written) + 1
                        inStep[track] = false
                        counts.again += 1
                        continue
                    }
                    let gap = (place(time, knownAt: now) - place(previousEnd[track]!, knownAt: now)) * rate
                    // What is left under a sample is the arithmetic, not a lead.
                    let owed = lead[track]!
                    lead[track] = owed - gap < 1 ? 0 : owed - gap
                    let truePlace = place(time + duration, knownAt: now) * rate
                    if written == 0 {
                        // Left out, wholly inside a pause: a quiet before it waits for the
                        // track's next buffer in recorded time.
                        inStep[track] = false
                    } else if lead[track]! == 0 {
                        // In step: the track ends where this buffer truly ends — so a quiet or a
                        // stall before it came out as silence of its length — and a mark placed
                        // at its first moment is where its first sample went.
                        XCTAssertEqual(Double(after), truePlace, accuracy: tolerance + 1, "out of step, \(context)")
                        counts.inStep += 1
                        if owed > 0 { counts.mended += 1 }
                        if written == frameCount {
                            XCTAssertEqual(Double(timeline.frame(at: time, now: now)), Double(after - written), accuracy: tolerance + 1,
                                           "a mark off its audio, \(context)")
                            counts.marks += 1
                        }
                        if Double(silence) > 10 * rate {
                            let stalled = stalls.contains { $0.to - $0.from > 10 && $0.from >= previousEnd[track]! && $0.to <= time }
                            if stalled { counts.stallsFilled += 1 } else { counts.quietsFilled += 1 }
                        }
                        inStep[track] = true
                    } else {
                        // Ahead by what was handed over twice or stamped too far on; never behind.
                        XCTAssertGreaterThanOrEqual(Double(after), truePlace - tolerance - 1, "a frame lost, \(context)")
                        inStep[track] = false
                    }
                    // Both tracks in step and handed over up to within a buffer of each other
                    // hold within a buffer of each other.
                    let other: CallTrack = track == .microphone ? .call : .microphone
                    if inStep[track]!, inStep[other]!, abs(previousEnd[other]! - (time + duration)) <= duration {
                        XCTAssertLessThanOrEqual(abs(after - (timeline.written[other] ?? 0)), frameCount + 2 * CallTimeline.tolerance + 2,
                                                 "the tracks apart, \(context)")
                        counts.inStepTogether += 1
                    }
                } else {
                    counts.wrong += 1
                    if delivery.stamp.isNaN {
                        XCTAssertEqual(writes, pausedNow ? [] : [.frames(0..<frameCount)], context)
                    } else if !pausedNow, inKnownPause == 0, overlap(delivery.stamp, delivery.stamp + duration, known) == 0 {
                        // A wrong time loses no frame outside a pause.
                        XCTAssertEqual(ranges, [0..<frameCount], "a frame lost to a wrong time, \(context)")
                        counts.wrongWhole += 1
                    }
                    // Ahead by what it wrote beyond its frames in recorded time — all of them, if
                    // handed over twice; a buffer captured in a pause but stamped outside it is
                    // written — and by up to the present's lead, if stamped too far on.
                    lead[track]! += (delivery.again ? Double(written) : max(0, Double(written) - (duration - inKnownPause) * rate)) + 1
                    if delivery.stamp > time {
                        lead[track]! += max(0, place(now + CallTimeline.lead, knownAt: now) - place(time, knownAt: now)) * rate + 1
                    }
                    inStep[track] = false
                }
                lead[track]! += inPauseToCome * rate
                previousEnd[track] = time + duration
            }
            let reached = timeline.written.values.max() ?? 0
            let before = timeline.written
            let endNow = max(lastNow, t0 + length) + 0.01
            let owed = timeline.end(at: t0 + length, now: endNow)
            XCTAssertEqual(timeline.written[.microphone], timeline.written[.call], "both tracks end at one length, seed \(seed)")
            let last = max(place(t0 + length, knownAt: endNow) * rate, Double(reached))
            XCTAssertEqual(Double(timeline.written[.microphone] ?? 0), last, accuracy: 1, "seed \(seed)")
            for track in CallTrack.allCases { XCTAssertEqual((before[track] ?? 0) + (owed[track] ?? 0), timeline.written[track], "seed \(seed)") }
        }
        // Every kind of moment was met, so the test checked what it says it checks.
        XCTAssertGreaterThan(counts.deliveries, 200_000)
        XCTAssertGreaterThan(counts.inStep, 50_000)
        XCTAssertGreaterThan(counts.marks, 50_000)
        XCTAssertGreaterThan(counts.inStepTogether, 1_500)
        XCTAssertGreaterThan(counts.quietsFilled, 5)
        XCTAssertGreaterThan(counts.stallsFilled, 15)
        XCTAssertGreaterThan(counts.leftOutInPause, 40_000)
        XCTAssertGreaterThan(counts.acrossAnEdge, 50)
        XCTAssertGreaterThan(counts.again, 80)
        XCTAssertGreaterThan(counts.wrong, 100)
        XCTAssertGreaterThan(counts.wrongWhole, 60)
        XCTAssertGreaterThan(counts.mended, 40)
    }
}
