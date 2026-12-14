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

    /// A host time that is no number places nothing and moves nothing.
    func testAHostTimeThatIsNoNumber() {
        var timeline = CallTimeline(start: t0)
        XCTAssertEqual(timeline.place(.call, hostTime: .nan, frameCount: buffer), [])
        XCTAssertEqual(timeline.place(.call, hostTime: .infinity, frameCount: buffer), [])
        timeline.pause(at: .infinity)
        XCTAssertFalse(timeline.isPaused)
        XCTAssertEqual(timeline.frame(at: .nan), 0)
        XCTAssertEqual(timeline.end(at: .nan), [.microphone: 0, .call: 0])
    }

    /// One time an hour ahead is not believed: its buffer goes straight on, the buffers after
    /// it are written as before, and a real gap later is still silence — nothing is remembered.
    func testOneTimeAnHourAheadGoesStraightOn() {
        var timeline = CallTimeline(start: t0)
        for index in 0..<10 { _ = timeline.place(.microphone, hostTime: t0 + Double(index) * 0.02, frameCount: buffer) }
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 0.2 + 3600, frameCount: buffer), [.frames(0..<buffer)])
        for index in 11..<20 {
            XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + Double(index) * 0.02, frameCount: buffer), [.frames(0..<buffer)])
        }
        XCTAssertEqual(timeline.written[.microphone], 20 * buffer)
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 1.4, frameCount: buffer), [.silence(16_000), .frames(0..<buffer)])
        XCTAssertEqual(timeline.written[.microphone], timeline.frame(at: t0 + 1.42))
    }

    /// Two times in a row a billion seconds ahead are no more believed than one: the second is
    /// near the first's place, but nowhere near where either track has reached.
    func testTwoTimesInARowFarAheadGoStraightOn() {
        var timeline = CallTimeline(start: t0)
        for index in 0..<10 { _ = timeline.place(.microphone, hostTime: t0 + Double(index) * 0.02, frameCount: buffer) }
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 1e9, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + 1e9 + 0.02, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 1e9, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 + 1e9 + 0.02, frameCount: buffer), [.frames(0..<buffer)])
        for index in 12..<20 {
            XCTAssertEqual(timeline.place(.microphone, hostTime: t0 + Double(index) * 0.02, frameCount: buffer), [.frames(0..<buffer)])
        }
        XCTAssertEqual(timeline.written, [.microphone: 20 * buffer, .call: 2 * buffer])
        XCTAssertEqual(timeline.end(at: t0 + 0.4), [.microphone: 0, .call: 18 * buffer])
    }

    /// Times past any clock, either way, trap nothing: frames are counted to 68 years.
    func testATimePastAnyClockTrapsNothing() {
        var timeline = CallTimeline(start: t0)
        XCTAssertEqual(timeline.place(.call, hostTime: 1e18, frameCount: buffer), [.frames(0..<buffer)])
        XCTAssertEqual(timeline.place(.call, hostTime: -1e18, frameCount: buffer), [])
        XCTAssertEqual(timeline.frame(at: 1e18), Int(Int32.max) * 16_000)
        XCTAssertEqual(timeline.frame(at: -1e18), 0)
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

    /// A stall of both tracks longer than the bound is not believed: what comes after it goes
    /// straight on, both tracks alike, so they stay together and end together. What it costs
    /// until stage 0 sets the bound: every time after it reads past the bound, so a later quiet
    /// on one track is not filled either, and that track's lines after it come out early.
    func testALongStallOfBothTracksGoesStraightOn() {
        let second = CallJournal.sampleRate
        var before = CallTimeline(start: t0)
        for at in 65..<70 {
            for track in CallTrack.allCases {
                XCTAssertEqual(before.place(track, hostTime: t0 + Double(at), frameCount: second), [.frames(0..<second)])
            }
        }
        XCTAssertEqual(before.end(at: t0 + 70), [.microphone: 0, .call: 0])
        XCTAssertEqual(before.written, [.microphone: 5 * second, .call: 5 * second])

        var middle = CallTimeline(start: t0)
        func deliver(_ track: CallTrack, _ seconds: Range<Int>) {
            for at in seconds { _ = middle.place(track, hostTime: t0 + Double(at), frameCount: second) }
        }
        deliver(.microphone, 0..<2)
        deliver(.call, 0..<2)
        deliver(.microphone, 70..<72)
        deliver(.call, 70..<72)
        XCTAssertEqual(middle.written, [.microphone: 4 * second, .call: 4 * second])
        deliver(.microphone, 72..<80)
        deliver(.call, 77..<80)
        XCTAssertEqual(middle.written, [.microphone: 12 * second, .call: 7 * second])
        XCTAssertEqual(middle.end(at: t0 + 80), [.microphone: 0, .call: 5 * second])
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

    /// A buffer across the start keeps only what follows it; one wholly before it is left out.
    func testABufferFromBeforeTheStart() {
        var timeline = CallTimeline(start: t0)
        XCTAssertEqual(timeline.place(.call, hostTime: t0 - 0.01, frameCount: buffer), [.frames(160..<buffer)])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 - 1, frameCount: buffer), [])
        XCTAssertEqual(timeline.place(.call, hostTime: t0 - 3600, frameCount: buffer), [])
        XCTAssertEqual(timeline.written[.call], 160)
        XCTAssertEqual(timeline.frame(at: t0 - 5), 0)
    }

    /// A pause the user makes is cut out of both tracks: what comes after it follows what came
    /// before, on the track that was speaking and the one that was quiet. A buffer stamped
    /// inside it, then or later, is left out.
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

/// Random sequences of buffers on both tracks — in order, a little off, repeated, after gaps
/// from a few milliseconds to minutes, stamped wrong by an hour or past any clock, before the
/// start, inside pauses and across their edges — and the contract checked on every one: no
/// frame of a moment being recorded is dropped, the silence put in never carries a track past
/// the bound of where either had reached, and both tracks end at one length. Seeded, so a
/// failure is the same on every run.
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

    func testRandomBuffersKeepTheContract() {
        let bound = Int(CallTimeline.vouched * rate)
        var checked = (whole: 0, silence: 0, straightOn: 0, partial: 0, none: 0)
        for seed in 0..<500 {
            var random = Seeded(state: UInt64(seed))
            var timeline = CallTimeline(start: t0)
            var cursor: [CallTrack: TimeInterval] = [.microphone: t0, .call: t0]
            // The recorded stretches of host time, kept here as the user's pauses make them.
            var spans: [(from: TimeInterval, to: TimeInterval)] = [(t0, .infinity)]
            var pausedAt: TimeInterval?
            for step in 0..<200 {
                let track: CallTrack = random.below(2) == 0 ? .microphone : .call
                let roll = random.below(100)
                if roll < 3 {
                    let at = max(cursor.values.max()!, spans.last!.from)
                    if let from = pausedAt {
                        let to = max(at + random.seconds(0...30), from)
                        timeline.resume(at: to)
                        spans.append((to, .infinity))
                        pausedAt = nil
                    } else {
                        timeline.pause(at: at)
                        spans[spans.count - 1].to = at
                        pausedAt = at
                    }
                    XCTAssertEqual(timeline.isPaused, pausedAt != nil, "seed \(seed), step \(step)")
                    continue
                }
                let frameCount = [0, 1, 160, 320, 320, 320, 441, 1_024, 16_000][random.below(9)]
                var hostTime = cursor[track]! + random.seconds(-0.005...0.005)
                switch roll {
                case 3..<12: cursor[track]! += [random.seconds(0.02...3), random.seconds(3...60), random.seconds(60...900)][random.below(3)]
                    hostTime = cursor[track]!
                case 12..<17: hostTime = cursor[track]! - random.seconds(0...1)
                case 17..<22: hostTime = [t0 + 3600, t0 - 3600, t0 + 1e9, t0 - 0.01, 1e18, -1e18, .nan, .infinity][random.below(8)]
                default: break
                }
                cursor[track]! += Double(frameCount) / rate

                let end = timeline.written[track] ?? 0, reached = timeline.written.values.max() ?? 0
                let place = hostTime.isFinite ? timeline.frame(at: hostTime) : 0
                let writes = timeline.place(track, hostTime: hostTime, frameCount: frameCount)
                let context = "seed \(seed), step \(step)"

                // What the writes add up to is what the track now holds.
                var added = 0, ranges: [Range<Int>] = []
                for (index, write) in writes.enumerated() {
                    switch write {
                    case .silence(let count):
                        XCTAssertEqual(index, 0, "silence only ahead of the frames, \(context)")
                        XCTAssertGreaterThan(count, CallTimeline.tolerance, context)
                        XCTAssertLessThanOrEqual(end + count, reached + bound, "silence past the bound, \(context)")
                        added += count
                    case .frames(let range):
                        ranges.append(range)
                        added += range.count
                    }
                }
                XCTAssertEqual(timeline.written[track] ?? 0, writes.isEmpty ? end : end + added, context)
                // Frames come in order, once each, from the buffer.
                for (earlier, later) in zip(ranges, ranges.dropFirst()) { XCTAssertLessThan(earlier.upperBound, later.lowerBound, context) }
                XCTAssertTrue(ranges.allSatisfy { !$0.isEmpty && $0.lowerBound >= 0 && $0.upperBound <= frameCount }, context)

                let length = Double(frameCount) / rate
                let whole = hostTime.isFinite && frameCount > 0 && spans.contains { $0.from <= hostTime && hostTime + length <= $0.to }
                let outside = !hostTime.isFinite || frameCount == 0 || spans.allSatisfy { $0.to <= hostTime || $0.from >= hostTime + length }
                if whole {
                    // A buffer wholly in recorded time is written whole, after silence only when
                    // the other track or its own vouches for its time.
                    if place > end + CallTimeline.tolerance, place <= reached + bound {
                        XCTAssertEqual(writes, [.silence(place - end), .frames(0..<frameCount)], context)
                        checked.silence += 1
                    } else {
                        XCTAssertEqual(writes, [.frames(0..<frameCount)], context)
                        checked.straightOn += place > end + CallTimeline.tolerance ? 1 : 0
                    }
                    checked.whole += 1
                } else if outside {
                    XCTAssertEqual(writes, [], context)
                    checked.none += 1
                } else {
                    // Across an edge: the frames on the recorded side, give or take the sample a
                    // time rounds to at each edge.
                    let recorded = spans.reduce(0.0) { $0 + max(0, min($1.to, hostTime + length) - max($1.from, hostTime)) }
                    XCTAssertEqual(Double(ranges.reduce(0) { $0 + $1.count }), recorded * rate, accuracy: Double(2 * spans.count), context)
                    checked.partial += 1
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
        XCTAssertGreaterThan(checked.whole, 10_000)
        XCTAssertGreaterThan(checked.silence, 500)
        XCTAssertGreaterThan(checked.straightOn, 1_000)
        XCTAssertGreaterThan(checked.partial, 100)
        XCTAssertGreaterThan(checked.none, 1_000)
    }
}
