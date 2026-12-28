// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import XCTest
@testable import SpeechTextCore

// No test here opens a device: the real ones are the app's (`CallDevices`), and what stands in for
// them writes to the same ring in the same form.

/// Hands a ring one buffer as Core Audio does: a buffer for each stream, each with its channels
/// interleaved. `streams` is the sound by stream, channel and sample.
private func write(_ streams: [[[Float]]], to ring: CaptureRing, at hostTime: TimeInterval) {
    let list = AudioBufferList.allocate(maximumBuffers: streams.count)
    defer { free(list.unsafeMutablePointer) }
    var kept: [UnsafeMutablePointer<Float>] = []
    defer { for data in kept { data.deallocate() } }
    for (index, channels) in streams.enumerated() {
        guard let frames = channels.first?.count else {
            // A stream the IOProc does not use.
            list[index] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 4_096, mData: nil)
            continue
        }
        let data = UnsafeMutablePointer<Float>.allocate(capacity: max(1, frames * channels.count))
        kept.append(data)
        for (channel, samples) in channels.enumerated() {
            for (frame, sample) in samples.enumerated() { data[frame * channels.count + channel] = sample }
        }
        list[index] = AudioBuffer(mNumberChannels: UInt32(channels.count), mDataByteSize: UInt32(frames * channels.count * 4), mData: data)
    }
    ring.write(list.unsafePointer, hostTime: hostTime)
}

// MARK: - Off the real-time thread (CaptureRing.swift)

final class CaptureRingTests: XCTestCase {

    /// However a device lays its channels out, they come out as their average.
    func testEveryLayoutComesOutAsOneChannel() {
        let left: [Float] = [0.5, -0.25, 1, 0], right: [Float] = [0.25, -0.75, 1, 0.5], both: [Float] = [0.375, -0.5, 1, 0.25]
        let layouts: [(String, [[[Float]]], [Float])] = [
            ("one channel", [[left]], left),
            ("interleaved", [[left, right]], both),
            ("planar", [[left], [right]], both),
            ("two streams of two", [[left, right], [right, left]], both),
            ("a stream that is not used", [[], [left, right]], both),
            ("eight channels", [Array(repeating: left, count: 8)], left),
        ]
        for (name, streams, heard) in layouts {
            let ring = CaptureRing()
            write(streams, to: ring, at: 12.5)
            XCTAssertEqual(ring.take(), [CaptureChunk(hostTime: 12.5, samples: heard)], name)
            XCTAssertEqual(ring.take(), [], name)
        }
        let ring = CaptureRing()
        write([[]], to: ring, at: 1)
        write([[[]]], to: ring, at: 1)
        XCTAssertEqual(ring.rest().chunks, [])
    }

    /// Streams that are not equally long are read as far as the shortest goes.
    func testAShorterStreamIsNotReadPastItsEnd() {
        let ring = CaptureRing()
        write([[[1, 1, 1]], [[0, 0]]], to: ring, at: 0)
        XCTAssertEqual(ring.rest().chunks.map(\.samples), [[0.5, 0.5]])
    }

    /// A reader held up loses what finds no room, whole buffers of it, and nothing that did: the
    /// ring goes on where it was, round its own end.
    func testAFullRingLosesWhatDoesNotFit() {
        let ring = CaptureRing(), length = 48_000
        func sound(_ number: Int) -> [Float] { (0..<length).map { Float(number * 1_000 + $0 % 997) } }
        for number in 0..<12 { write([[sound(number)]], to: ring, at: Double(number)) }
        let fit = CaptureRing.capacity / length
        XCTAssertEqual(fit, 10)
        let first = ring.take()
        XCTAssertEqual(first.map(\.hostTime), (0..<fit).map(Double.init))
        // The room is free once the reader has come again, and the writer has heard of it.
        XCTAssertEqual(ring.take(), [])
        write([[sound(12)]], to: ring, at: 12)
        for number in 13..<16 { write([[sound(number)]], to: ring, at: Double(number)) }
        let (rest, lost) = ring.rest()
        XCTAssertEqual(rest.map(\.hostTime), [13, 14, 15])
        XCTAssertEqual(lost, 3 * length)
        for chunk in first + rest { XCTAssertEqual(chunk.samples, sound(Int(chunk.hostTime)), "\(chunk.hostTime)") }
    }

    /// Two threads as they are in a call, without waiting for each other: every sample once, in its
    /// order. Run under the thread sanitizer, it is what shows that the lock is enough.
    func testAWriterAndAReaderOnTwoThreads() {
        let ring = CaptureRing(), done = DispatchSemaphore(value: 0)
        let sizes = [64, 160, 441, 512, 1_024], buffers = 4_000
        let thread = Thread {
            var at = 0
            for index in 0..<buffers {
                let size = sizes[index % sizes.count]
                write([[(at..<at + size).map { Float($0 % 65_536) }]], to: ring, at: Double(at))
                at += size
                // A device never gets this far ahead, and a ring that is full is another test's.
                if index % 64 == 0 { usleep(2_000) }
            }
            done.signal()
        }
        thread.qualityOfService = .userInteractive
        thread.start()
        var at = 0
        func check(_ chunks: [CaptureChunk]) {
            for chunk in chunks {
                XCTAssertEqual(chunk.hostTime, Double(at))
                guard chunk.samples.enumerated().allSatisfy({ $0.element == Float((at + $0.offset) % 65_536) }) else { return XCTFail("at \(at)") }
                at += chunk.samples.count
            }
        }
        while done.wait(timeout: .now() + .microseconds(200)) != .success { check(ring.take()) }
        let (rest, lost) = ring.rest()
        check(rest)
        XCTAssertEqual(lost, 0)
        XCTAssertEqual(at, buffers / sizes.count * sizes.reduce(0, +))
    }
}

// MARK: - To a track's samples (CaptureRing.swift)

final class TrackConverterTests: XCTestCase {

    /// The device's sound cut into buffers of `sizes` by turns, its clock running `drift` fast.
    private func chunks(_ samples: [Float], rate: Double, sizes: [Int], from began: TimeInterval = 5_000, drift: Double = 0) -> [CaptureChunk] {
        var made: [CaptureChunk] = [], at = 0, turn = 0
        while at < samples.count {
            let end = min(samples.count, at + sizes[turn % sizes.count])
            made.append(CaptureChunk(hostTime: began + Double(at) / rate / (1 + drift), samples: Array(samples[at..<end])))
            (at, turn) = (end, turn + 1)
        }
        return made
    }

    /// Handed over a few buffers at a time, as the capture does.
    private func converted(_ chunks: [CaptureChunk], rate: Double, by count: Int = 9) throws -> [CallAudioBuffer] {
        let converter = try XCTUnwrap(TrackConverter(rate: rate))
        var made: [CallAudioBuffer] = []
        for start in stride(from: 0, to: chunks.count, by: count) { made += converter.convert(Array(chunks[start..<min(chunks.count, start + count)])) }
        return made + converter.finish()
    }

    /// Of any rate and any size of buffer: as many samples as the length comes to, the last one
    /// whole or not there, and a click at its own time, by its buffer's stamp and its place there.
    func testEveryRateKeepsItsLengthAndItsTimes() throws {
        for rate in [8_000.0, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000, 88_200, 96_000, 192_000] {
            for sizes in [[512], [Int(rate / 100)], [1, 3, 471, 4_096]] {
                let seconds = 2
                var sound = [Float](repeating: 0, count: Int(rate) * seconds + 777)
                let clicks = (0..<seconds).map { Int(rate) * $0 + Int(rate / 3) }
                for click in clicks { sound[click] = 0.9 }
                let made = try converted(chunks(sound, rate: rate, sizes: sizes), rate: rate)
                let name = "\(rate) Hz in \(sizes)"
                XCTAssertEqual(Double(made.reduce(0) { $0 + $1.samples.count }), Double(sound.count) * 16_000 / rate, accuracy: 0.99, name)
                var at = 5_000.0
                for buffer in made {
                    XCTAssertEqual(buffer.hostTime, at, accuracy: 0.000_05, name)
                    at += Double(buffer.samples.count) / 16_000
                }
                let samples = made.flatMap(\.samples)
                for (second, click) in clicks.enumerated() {
                    let around = samples[(16_000 * second)..<(16_000 * (second + 1))]
                    let loudest = try XCTUnwrap(around.indices.max { abs(Int(samples[$0])) < abs(Int(samples[$1])) })
                    XCTAssertEqual(Double(loudest), Double(click) * 16_000 / rate, accuracy: 0.51, name)
                }
            }
        }
    }

    /// Two hours, and not a sample more or less.
    func testTwoHoursAreTwoHours() throws {
        for rate in [24_000.0, 44_100, 48_000] {
            let converter = try XCTUnwrap(TrackConverter(rate: rate)), second = [Float](repeating: 0.1, count: Int(rate))
            var samples = 0, last = 0.0
            for number in 0..<7_200 {
                for buffer in converter.convert([CaptureChunk(hostTime: Double(number), samples: second)]) {
                    XCTAssertEqual(buffer.hostTime, Double(samples) / 16_000, accuracy: 0.000_05)
                    samples += buffer.samples.count
                    last = buffer.hostTime
                }
            }
            samples += converter.finish().reduce(0) { $0 + $1.samples.count }
            XCTAssertEqual(samples, 7_200 * 16_000, "\(rate) Hz")
            XCTAssertGreaterThan(last, 7_198)
        }
    }

    /// What came before a gap is let out before it, all of it, and what comes after begins at its
    /// own time; and so for a device whose clock is set back.
    func testAGapSplitsTheSound() throws {
        for jump in [0.5, 0.02, -0.3] {
            let before = chunks([Float](repeating: 0.25, count: 48_000), rate: 48_000, sizes: [512])
            let after = chunks([Float](repeating: 0.5, count: 24_000), rate: 48_000, sizes: [512], from: 5_001 + jump)
            let made = try converted(before + after, rate: 48_000)
            let isAfter = { (buffer: CallAudioBuffer) in buffer.samples[buffer.samples.count / 2] > 12_000 }
            XCTAssertEqual(made.filter { !isAfter($0) }.reduce(0) { $0 + $1.samples.count }, 16_000, "\(jump)")
            XCTAssertEqual(made.filter(isAfter).reduce(0) { $0 + $1.samples.count }, 8_000, "\(jump)")
            XCTAssertEqual(try XCTUnwrap(made.first(where: isAfter)).hostTime, 5_001 + jump, accuracy: 0.000_05)
        }
        // A buffer stamped a little off is no gap.
        let steady = [CaptureChunk(hostTime: 1, samples: [Float](repeating: 0, count: 4_800)),
                      CaptureChunk(hostTime: 1.105, samples: [Float](repeating: 0, count: 4_800))]
        XCTAssertEqual(try converted(steady, rate: 48_000, by: 2).count, 2, "one, and what the converter held")
    }

    /// The stamps stay the host clock's, however the device's own runs.
    func testADriftingClockIsStampedByTheHosts() throws {
        for drift in [0.000_1, -0.000_1] {
            let seconds = 600
            let made = try converted(chunks([Float](repeating: 0, count: 8_000 * seconds), rate: 8_000, sizes: [800], drift: drift), rate: 8_000)
            let last = try XCTUnwrap(made.dropLast().last)
            let given = made.dropLast(2).reduce(0) { $0 + $1.samples.count }
            XCTAssertEqual(last.hostTime, 5_000 + Double(given) / 16_000 / (1 + drift), accuracy: 0.000_1)
        }
    }

    /// A buffer without a time goes on from the one before it, and the first has none to give.
    func testABufferWithNoTime() throws {
        let sound = [Float](repeating: 0.1, count: 1_600)
        let converter = try XCTUnwrap(TrackConverter(rate: 16_000))
        XCTAssertTrue(try XCTUnwrap(converter.convert([CaptureChunk(hostTime: .nan, samples: sound)]).first).hostTime.isNaN)
        XCTAssertEqual(try XCTUnwrap(converter.convert([CaptureChunk(hostTime: 7, samples: sound)]).first).hostTime, 7, accuracy: 0.000_01)
        XCTAssertEqual(try XCTUnwrap(converter.convert([CaptureChunk(hostTime: .nan, samples: sound)]).first).hostTime, 7.1, accuracy: 0.000_01)
    }

    /// Louder than full scale, as a mix of everything the Mac plays may be, is held to it.
    func testTooLoudIsHeldToFullScale() throws {
        let made = try converted([CaptureChunk(hostTime: 0, samples: [2, -2, 0.5, 0])], rate: 16_000)
        XCTAssertEqual(made.flatMap(\.samples), [32_767, -32_768, 16_384, 0])
    }

    func testNoConverterForNoRate() {
        XCTAssertNil(TrackConverter(rate: 0))
    }
}

// MARK: - Silence is not success (CaptureWatch.swift)

final class CaptureWatchTests: XCTestCase {

    /// What a capture gives in a second.
    private enum Second { case sound, zeros, nothing }

    /// A watch looked at once a second, as the capture does, told before each look what came since.
    private struct Scene {
        var watch: CaptureWatch
        var now: TimeInterval = 100
        /// The second of each opening and why, and each second the user is told something in.
        var openings: [(at: Int, why: CaptureWatch.Cause)] = []
        var told: [Int] = []

        init(_ track: CallTrack) {
            watch = CaptureWatch(track, at: now)
            watch.opened(at: now)
        }

        mutating func run(_ seconds: Int, _ given: Second, isPlaying: Bool = true, opens: Bool = true) {
            for _ in 0..<seconds {
                now += 1
                if given != .nothing { watch.took(hasSound: given == .sound) }
                if let cause = watch.due(at: now, isPlaying: isPlaying) {
                    openings.append((Int(now) - 100, cause))
                    if opens { watch.opened(at: now) } else { watch.failed(at: now) }
                }
                if watch.isUnheard { told.append(Int(now) - 100) }
            }
        }
    }

    func testACallThatIsHeardIsLeftAlone() {
        var scene = Scene(.call)
        scene.run(7_200, .sound)
        XCTAssertTrue(scene.openings.isEmpty)
        XCTAssertTrue(scene.told.isEmpty)
        XCTAssertFalse(scene.watch.asksWhoPlays && scene.watch.hasBeenHeard && scene.watch.isUnheard)
    }

    /// With nobody playing there is nothing to hear: no stall, and nothing to tell, for an hour.
    func testAQuietMacIsNoStall() {
        for given in [Second.zeros, .nothing] {
            var scene = Scene(.call)
            scene.run(3_600, given, isPlaying: false)
            scene.run(5, .sound)
            scene.run(3_600, given, isPlaying: false)
            XCTAssertTrue(scene.openings.isEmpty, "\(given)")
            XCTAssertTrue(scene.told.isEmpty, "\(given)")
        }
    }

    /// Without its permission a tap gives zeros from its first moment, or nothing. Tried again after
    /// 10 s, when the user is told, then less and less often.
    func testARefusedTapIsToldOfAndTriedAgain() {
        for (given, why) in [(Second.zeros, CaptureWatch.Cause.zeros), (.nothing, .noBuffers)] {
            var scene = Scene(.call)
            scene.run(120, given)
            XCTAssertEqual(scene.openings.map(\.at), [11, 31, 61, 91], "\(given)")
            XCTAssertEqual(Set(scene.openings.map(\.why)), [why])
            XCTAssertEqual(scene.told, Array(11...120))
            // The permission given, the next opening is heard, and nothing is said any more.
            scene.run(1, .sound)
            XCTAssertFalse(scene.watch.isUnheard)
        }
    }

    /// Once told, it stands until the track is heard, though nothing plays any more.
    func testWhatWasToldStandsUntilTheSound() {
        var scene = Scene(.call)
        scene.run(11, .zeros)
        XCTAssertTrue(scene.watch.isUnheard)
        scene.run(60, .nothing, isPlaying: false)
        XCTAssertTrue(scene.watch.isUnheard)
        scene.run(1, .sound)
        XCTAssertFalse(scene.watch.isUnheard)
    }

    /// Heard before, a tap that gives no more buffers is opened again after 3 s, with the waits doubling
    /// to 30 s, and the user is told after 10 s: something plays, and the tap has none of it.
    func testATapThatGivesOut() {
        var scene = Scene(.call)
        scene.run(20, .sound)
        scene.run(100, .nothing)
        XCTAssertEqual(scene.openings.map(\.at), [24, 30, 42, 66, 96])
        XCTAssertEqual(Set(scene.openings.map(\.why)), [.noBuffers])
        XCTAssertEqual(scene.told.first, 31)
        // Heard again, the waits are short again.
        scene.run(1, .sound)
        scene.run(4, .nothing)
        XCTAssertEqual(scene.openings.last?.at, 125)
    }

    /// A call that was heard and gives zeros is people who listen, or a tap that has died and goes on
    /// giving: tried after 30 s and then ever more rarely, and told of after five minutes.
    func testACallThatFallsSilent() {
        var scene = Scene(.call)
        scene.run(20, .sound)
        scene.run(800, .zeros)
        XCTAssertEqual(scene.openings.map(\.at), [51, 111, 231, 471, 771])
        XCTAssertEqual(Set(scene.openings.map(\.why)), [.zeros])
        XCTAssertEqual(scene.told.first, 321)
        scene.run(1, .sound)
        scene.run(31, .zeros)
        XCTAssertEqual(scene.openings.last?.at, 852)
        XCTAssertFalse(scene.watch.isUnheard)
    }

    /// A lesson of two hours in which the others answer for 10 s and listen for two minutes: nothing
    /// is said of a permission that plainly is there, and the tap is let be for most of it.
    func testALessonIsNotToldOfItsSilences() {
        var scene = Scene(.call)
        for _ in 0..<55 {
            scene.run(10, .sound)
            scene.run(120, .zeros)
        }
        XCTAssertEqual(scene.openings.count, 110)
        XCTAssertTrue(scene.told.isEmpty)
    }

    /// The moment without buffers that every opening has is not taken for a tap that gives none, though
    /// the silence it falls into is older.
    func testAnOpeningInASilenceIsNoStall() {
        var scene = Scene(.call)
        scene.run(20, .sound)
        scene.run(31, .zeros)
        XCTAssertEqual(scene.openings.map(\.at), [51])
        scene.run(2, .nothing)
        scene.run(20, .zeros)
        XCTAssertEqual(scene.openings.map(\.at), [51])
        XCTAssertFalse(scene.watch.isUnheard)
    }

    /// A silence is counted from when something plays: an app that starts to play after an hour of
    /// nothing has its 10 s as any other.
    func testTheWaitBeginsWithTheSound() {
        var scene = Scene(.call)
        scene.run(3_600, .nothing, isPlaying: false)
        scene.run(10, .nothing)
        XCTAssertTrue(scene.openings.isEmpty)
        scene.run(1, .nothing)
        XCTAssertEqual(scene.openings.map(\.at), [3_611])
        // One look at which nothing played begins it again.
        scene = Scene(.call)
        for _ in 0..<20 {
            scene.run(9, .zeros)
            scene.run(1, .zeros, isPlaying: false)
        }
        XCTAssertTrue(scene.openings.isEmpty)
    }

    /// A microphone's zeros are a mute; only its buffers have to come.
    func testAMicrophoneIsJudgedByItsBuffers() {
        var scene = Scene(.microphone)
        scene.run(3_600, .zeros, isPlaying: false)
        XCTAssertTrue(scene.openings.isEmpty)
        XCTAssertTrue(scene.told.isEmpty)
        scene.run(30, .nothing, isPlaying: false)
        XCTAssertEqual(scene.openings.map(\.at), [3_604, 3_610, 3_622])
        XCTAssertEqual(Set(scene.openings.map(\.why)), [.noBuffers])
        XCTAssertEqual(scene.told.first, 3_611, "10 s without it")
        XCTAssertFalse(scene.watch.asksWhoPlays)
    }

    /// A change is followed at once, but never twice in a second, however many are announced.
    func testChangesAreFollowedASecondApart() {
        var watch = CaptureWatch(.call, at: 0)
        watch.opened(at: 0)
        watch.changed()
        XCTAssertNil(watch.due(at: 0.2, isPlaying: false))
        XCTAssertNil(watch.due(at: 0.9, isPlaying: false))
        XCTAssertEqual(watch.due(at: 1, isPlaying: false), .changed)
        watch.opened(at: 1.4)
        XCTAssertNil(watch.due(at: 60, isPlaying: false), "one change, one opening")
        watch.changed()
        watch.changed()
        XCTAssertEqual(watch.due(at: 60.1, isPlaying: false), .changed)
    }

    /// A device that has changed again each time it was opened is opened less and less often, and at
    /// once again after it has stood for 10 s.
    func testADeviceThatDoesNotSettle() {
        var scene = Scene(.microphone)
        for _ in 0..<100 {
            scene.watch.changed()
            scene.run(1, .sound)
        }
        XCTAssertEqual(scene.openings.map(\.at), [1, 3, 7, 15, 31, 61, 91])
        XCTAssertEqual(Set(scene.openings.map(\.why)), [.changed])
        scene.run(20, .sound)
        scene.watch.changed()
        scene.run(1, .sound)
        // The change that was still waiting, and the one after the quiet.
        XCTAssertEqual(scene.openings.map(\.at).suffix(1), [121])
        scene.run(20, .sound)
        scene.watch.changed()
        scene.run(1, .sound)
        XCTAssertEqual(scene.openings.last?.at, 142)
    }

    /// A device that cannot be opened is tried after 1 s, 2, 4 and so on to 30, at once after a
    /// change, and the user is told whether or not anything plays.
    func testADeviceThatCannotBeOpened() {
        for track in CallTrack.allCases {
            var scene = Scene(track)
            scene.run(5, .sound)
            scene.watch.changed()
            scene.run(100, .nothing, isPlaying: false, opens: false)
            XCTAssertEqual(scene.openings.map(\.at), [6, 7, 9, 13, 21, 37, 67, 97], "\(track)")
            XCTAssertEqual(scene.openings.map(\.why), [.changed] + Array(repeating: .failed, count: 7))
            XCTAssertEqual(scene.told.first, track == .call ? 17 : 16)
            scene.watch.changed()
            scene.run(1, .nothing, isPlaying: false)
            XCTAssertEqual(scene.openings.last?.at, 106)
            scene.run(1, .sound)
            XCTAssertFalse(scene.watch.isUnheard)
        }
    }

    /// Every process is asked only where there is a silence to explain.
    func testWhoPlaysIsAskedOnlyInSilence() {
        var watch = CaptureWatch(.call, at: 0)
        XCTAssertFalse(watch.asksWhoPlays, "nothing is open yet")
        watch.opened(at: 0)
        XCTAssertTrue(watch.asksWhoPlays)
        watch.took(hasSound: true)
        XCTAssertFalse(watch.asksWhoPlays)
        _ = watch.due(at: 1, isPlaying: false)
        watch.took(hasSound: false)
        XCTAssertTrue(watch.asksWhoPlays)
    }
}

// MARK: - Who is on the call (CallApps.swift)

// MARK: - Whether the call is over (CallEndWatch.swift)

final class CallEndWatchTests: XCTestCase {

    private let slack = "/Applications/Slack.app", chrome = "/Applications/Google Chrome.app", tool = "/Applications/Dictation.app"
    private func process(_ app: String?, records: Bool = false, plays: Bool = false, pid: Int32 = 1) -> AudioProcess {
        AudioProcess(pid: pid, app: app, isRecording: records, isPlaying: plays)
    }

    /// Looks once a second at what `script` says of that second.
    private func watch(_ seconds: Range<Int>, _ watch: inout CallEndWatch, _ script: (Int) -> [AudioProcess]) -> [CallEndWatch.Verdict] {
        seconds.map { second in
            watch.look(script(second), at: Double(second))
            return watch.verdict(at: Double(second))
        }
    }

    /// The call in Slack of 2026-12-28: it let go of the microphone as it was hung up and its sound went on
    /// for 8 s. It is asked 8 s after that, stops 30 s later, and ended with the microphone.
    func testACallThatIsHungUp() {
        var one = CallEndWatch()
        let verdicts = watch(0..<200, &one) { second in
            // A helper records and the app itself plays.
            [process(slack, records: true, pid: 2), process(slack, plays: true)].filter { $0.isRecording ? second < 100 : second < 108 }
        }
        XCTAssertEqual(verdicts.firstIndex { $0 != .goesOn }, 115)
        XCTAssertEqual(verdicts[115], .asks(30))
        XCTAssertEqual(verdicts[144], .asks(1))
        XCTAssertEqual(verdicts.firstIndex(of: .over), 145)
        XCTAssertEqual(one.endedAt, 99)
    }

    /// What ends no call: a mute that lets go of the microphone, a change of headset, a call that comes
    /// back while it is asked about. One muted for long ended with its sound.
    func testWhatEndsNothing() {
        var one = CallEndWatch()
        XCTAssertEqual(Set(watch(0..<900, &one) { [process(chrome, records: $0 < 60, plays: true)] }.map { "\($0)" }), ["goesOn"])
        XCTAssertEqual(watch(900..<920, &one) { _ in [] }.last, .asks(18))
        XCTAssertEqual(one.endedAt, 899)

        var other = CallEndWatch()
        let verdicts = watch(0..<100, &other) { (30..<36).contains($0) || (50..<65).contains($0) ? [] : [process(slack, records: true, plays: true)] }
        XCTAssertTrue(verdicts[..<57].allSatisfy { $0 == .goesOn })
        XCTAssertEqual(verdicts[60], .asks(27))
        XCTAssertTrue(verdicts[65...].allSatisfy { $0 == .goesOn })
        XCTAssertNil(other.endedAt)
    }

    /// A message that rings after the hang-up, for as long as the app keeps its sound open, changes neither
    /// the question nor when the call ended. One muted that plays again after a gap is on it still.
    func testASoundAfterTheEnd() {
        var one = CallEndWatch()
        let verdicts = watch(0..<200, &one) { second in
            [process(slack, records: second < 100, plays: second < 108 || (112..<121).contains(second) || (130..<140).contains(second))].filter { $0.isRecording || $0.isPlaying }
        }
        XCTAssertEqual(verdicts.firstIndex { $0 != .goesOn }, 115)
        XCTAssertEqual(verdicts.firstIndex(of: .over), 145)
        XCTAssertEqual(one.endedAt, 99)

        var muted = CallEndWatch()
        let others = watch(0..<200, &muted) { second in (60..<70).contains(second) ? [] : [process(slack, records: second < 40, plays: true)] }
        XCTAssertNotEqual(others[80], .goesOn)
        XCTAssertTrue(others[86...].allSatisfy { $0 == .goesOn })
    }

    /// A call that somebody takes long after a recording of something else began is not what is recorded;
    /// one that follows another is.
    func testACallThatComesLater() {
        var room = CallEndWatch()
        XCTAssertTrue(watch(0..<900, &room) { (600..<700).contains($0) ? [process(slack, records: true, plays: true)] : [] }.allSatisfy { $0 == .goesOn })
        var moved = CallEndWatch()
        let verdicts = watch(0..<900, &moved) { $0 < 600 ? [process(slack, records: true, plays: true)] : $0 < 700 ? [process(chrome, records: true, plays: true)] : [] }
        XCTAssertEqual(verdicts.firstIndex(of: .over), 737)
    }

    /// Who is on no call says nothing of one: a video, a dictation tool that plays its sound with a sentence.
    /// Nothing of a tool's keeps a call alive either.
    func testWhoIsOnNoCall() {
        var video = CallEndWatch()
        XCTAssertTrue(watch(0..<200, &video) { $0 < 100 ? [process(chrome, plays: true)] : [] }.allSatisfy { $0 == .goesOn })
        var sentence = CallEndWatch()
        XCTAssertTrue(watch(0..<200, &sentence) { (20..<28).contains($0) ? [process(tool, records: true, plays: true)] : [] }.allSatisfy { $0 == .goesOn })
        var call = CallEndWatch()
        let verdicts = watch(0..<200, &call) { [process(tool, records: true, pid: 3)] + ($0 < 100 ? [process(slack, records: true, plays: true)] : []) }
        XCTAssertEqual(verdicts.firstIndex(of: .over), 137)
    }

    /// Kept, it is not asked about again until somebody is on a call again. A service of the system's is
    /// known by its process.
    func testKeptUntilTheNextCall() {
        var one = CallEndWatch()
        func script(_ second: Int) -> [AudioProcess] { second < 50 || (300..<330).contains(second) ? [process(nil, records: true, plays: true, pid: 9)] : [] }
        XCTAssertEqual(watch(0..<60, &one, script).last, .asks(28))
        one.keep()
        XCTAssertNil(one.endedAt)
        XCTAssertTrue(watch(60..<330, &one, script).allSatisfy { $0 == .goesOn })
        XCTAssertEqual(watch(330..<400, &one, script).firstIndex(of: .over), 37)
    }
}

final class CallAppsTests: XCTestCase {

    private let zoom = "/Applications/zoom.us.app", chrome = "/Applications/Google Chrome.app", tool = "/Applications/Dictation.app"
    private func process(_ pid: Int32, _ app: String?, records: String? = nil, plays: Bool = false) -> AudioProcess {
        AudioProcess(pid: pid, app: app, isRecording: records != nil, isPlaying: plays, microphones: records.map { [$0] } ?? [])
    }

    func testTheAppAProgramIsIn() {
        let helper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/142/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        XCTAssertEqual(CallApps.app(ofProgram: helper), chrome)
        XCTAssertEqual(CallApps.app(ofProgram: "/Applications/zoom.us.app/Contents/MacOS/zoom.us"), zoom)
        XCTAssertEqual(CallApps.app(ofProgram: "/Users/a/My Apps/Call.app/Contents/MacOS/Call"), "/Users/a/My Apps/Call.app")
        for program in ["/usr/libexec/avconferenced", "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU", "/opt/my.application/run", ""] {
            XCTAssertNil(CallApps.app(ofProgram: program), program)
        }
    }

    /// The name is that of the one app that records and plays at once, by itself or with a helper.
    func testWhatACallIsCalled() {
        let names: [(String, [AudioProcess], String)] = [
            ("nobody", [], "Call"),
            ("a player", [process(1, zoom, plays: true)], "Call"),
            ("one app", [process(1, zoom, records: "a", plays: true)], "zoom.us"),
            ("two processes of one app", [process(1, chrome, records: "a"), process(2, chrome, plays: true)], "Google Chrome"),
            ("beside a dictation tool", [process(1, tool, records: "a"), process(2, zoom, records: "b", plays: true)], "zoom.us"),
            ("a dictation tool alone", [process(1, tool, records: "a")], "Call"),
            ("a dictation tool beside a player", [process(1, tool, records: "a"), process(2, chrome, plays: true)], "Call"),
            ("two calls", [process(1, zoom, records: "a", plays: true), process(2, chrome, records: "a", plays: true)], "Call"),
            ("a service of the system's", [process(1, nil, records: "a", plays: true)], "Call"),
            ("a service beside an app", [process(1, nil, records: "a", plays: true), process(2, zoom, records: "a", plays: true)], "Call"),
            ("two services, one of which records", [process(1, nil, records: "a"), process(2, nil, plays: true), process(3, zoom, records: "a", plays: true)], "zoom.us"),
        ]
        for (name, processes, called) in names {
            XCTAssertEqual(CallApps.name(processes), called, name)
            XCTAssertEqual(CallApps.name(processes.reversed()), called, name)
        }
    }

    /// The call app's microphone, whatever else records, and one that moves with it.
    func testTheMicrophoneIsTheCallApps() {
        let connected: Set = ["built-in", "headset", "usb"]
        func chosen(_ processes: [AudioProcess], _ open: String?) -> String? { CallApps.microphone(processes, connected: connected, open: open) }
        let call = process(1, zoom, records: "headset", plays: true), dictation = process(2, tool, records: "built-in")
        XCTAssertEqual(chosen([dictation, call], nil), "headset")
        XCTAssertEqual(chosen([dictation, call], "built-in"), "headset", "the call began after the recording, or moved")
        XCTAssertEqual(chosen([process(1, nil, records: "headset", plays: true)], nil), "headset", "FaceTime and Safari, which no app is known for")
        // Muted, some apps let go of it: the recording stays, and no dictation tool moves it.
        XCTAssertEqual(chosen([], "headset"), "headset")
        XCTAssertEqual(chosen([dictation], "headset"), "headset")
        // Two on a call: no change while one of them is on the one that is open.
        let other = process(3, chrome, records: "usb", plays: true)
        XCTAssertEqual(chosen([call, other], "usb"), "usb")
        XCTAssertEqual(chosen([call, other], "built-in"), "headset")
    }

    func testTheMicrophoneWithNoCallApp() {
        let connected: Set = ["built-in", "usb"]
        func chosen(_ processes: [AudioProcess], _ open: String?) -> String? { CallApps.microphone(processes, connected: connected, open: open) }
        XCTAssertNil(chosen([], nil), "dictation's choice")
        XCTAssertNil(chosen([process(1, zoom, plays: true)], nil))
        XCTAssertNil(chosen([process(1, nil, records: "usb")], nil), "a service that only listens is no call")
        XCTAssertEqual(chosen([process(1, chrome, records: "usb")], nil), "usb", "the first to join, with nobody playing to them")
        // One that has gone is let go, and so is one the app made for itself.
        XCTAssertNil(chosen([], "headset"))
        XCTAssertEqual(chosen([process(1, zoom, records: "headset", plays: true)], "built-in"), "built-in")
        XCTAssertNil(chosen([process(1, zoom, records: "aggregate of its own", plays: true)], nil))
    }
}

// MARK: - A capture (CallTrackCapture.swift)

/// A clock that moves when a test says so.
private final class HandClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 5_000
    var now: TimeInterval { lock.withLock { seconds } }
    func advance(_ by: TimeInterval) { lock.withLock { seconds += by } }
    var clock: CallClock { CallClock(hostTime: { self.now }, date: { Date() }, timeZone: { .current }) }
}

private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [CallAudioBuffer] = []
    var buffers: [CallAudioBuffer] { lock.withLock { list } }
    var samples: [Int16] { buffers.flatMap(\.samples) }
    func add(_ buffer: CallAudioBuffer) { lock.withLock { list.append(buffer) } }
}

/// A device a test plays, in place of a tap or a microphone.
private final class FakeDevice: CallDevice, @unchecked Sendable {
    private let lock = NSCondition()
    private var ring: CaptureRing?
    private var changed: (@Sendable () -> Void)?
    private var isHeld = false, isClosingHeld = false
    private(set) var failure: CallDeviceError?
    private var openings = 0, closings = 0, outdated = false, playing = true
    private let rate: Double

    init(rate: Double = 16_000) { self.rate = rate }

    var counts: (openings: Int, closings: Int) { lock.withLock { (openings, closings) } }
    func fail(_ failure: CallDeviceError?) { lock.withLock { self.failure = failure } }
    func outdate() { lock.withLock { outdated = true } }
    func announce() { lock.withLock { changed }?() }
    /// Keeps an opening from being answered, as macOS does while it asks the user.
    func hold(_ isHeld: Bool) {
        lock.withLock {
            self.isHeld = isHeld
            lock.broadcast()
        }
    }

    /// The same for a closing, as a headset may.
    func holdClosing(_ isHeld: Bool) {
        lock.withLock {
            isClosingHeld = isHeld
            lock.broadcast()
        }
    }

    func open(ring: (Double) throws -> CaptureRing, changed: @escaping @Sendable () -> Void) throws -> String {
        lock.lock()
        openings += 1
        while isHeld { lock.wait() }
        let failure = failure
        lock.unlock()
        if let failure { throw failure }
        let made = try ring(rate)
        lock.withLock { (self.ring, self.changed, outdated) = (made, changed, false) }
        return "a test's"
    }

    func close() {
        lock.withLock {
            closings += 1
            while isClosingHeld { lock.wait() }
            (ring, changed) = (nil, nil)
        }
    }
    func isOutdated() -> Bool { lock.withLock { outdated } }
    func isAnythingPlaying() -> Bool { lock.withLock { playing } }

    /// What the device's thread does. False when it is closed.
    @discardableResult
    func play(_ value: Float, _ count: Int, at hostTime: TimeInterval) -> Bool {
        lock.withLock {
            guard let ring else { return false }
            write([[[Float](repeating: value, count: count)]], to: ring, at: hostTime)
            return true
        }
    }
}

final class CallTrackCaptureTests: XCTestCase {

    private func capture(_ track: CallTrack, _ device: FakeDevice, _ clock: HandClock) -> CallTrackCapture {
        let capture = CallTrackCapture(track, device: device, clock: clock.clock)
        (capture.handOverEvery, capture.lookEvery, capture.patience) = (0.005, 0.005, 5)
        return capture
    }

    private func wait(_ what: String, for condition: () -> Bool, line: UInt = #line) {
        let end = Date(timeIntervalSinceNow: 10)
        while !condition() {
            guard Date() < end else { return XCTFail("never \(what)", line: line) }
            usleep(1_000)
        }
    }

    /// Everything the device gave up to its end is handed over before the stop returns, in order,
    /// and nothing is after it.
    func testTheStopTakesAllThereIs() throws {
        let device = FakeDevice(), clock = HandClock(), heard = Heard()
        let capture = capture(.call, device, clock)
        capture.handOverEvery = 60
        try capture.start { heard.add($0) }
        for number in 0..<50 { device.play(Float(number + 1) / 100, 160, at: 5_000 + Double(number) / 100) }
        XCTAssertTrue(heard.buffers.isEmpty)
        capture.stop()
        XCTAssertEqual(heard.samples.count, 8_000)
        XCTAssertEqual(heard.buffers.first?.hostTime, 5_000)
        XCTAssertEqual(stride(from: 80, to: 8_000, by: 160).map { heard.samples[$0] }, (1...50).map { Int16((Float($0) / 100 * 32_768).rounded()) })
        XCTAssertFalse(device.play(1, 160, at: 5_001))
        XCTAssertEqual(device.counts.openings, 1)
        usleep(20_000)
        XCTAssertEqual(heard.samples.count, 8_000)
    }

    /// The sound goes to the session as it comes, not at the end.
    func testTheSoundIsHandedOverAsItComes() throws {
        let device = FakeDevice(), clock = HandClock(), heard = Heard()
        let capture = capture(.call, device, clock)
        try capture.start { heard.add($0) }
        device.play(0.5, 1_600, at: 5_000)
        wait("handed over", for: { heard.samples.count == 1_600 })
        capture.stop()
    }

    /// A headset goes, the output changes: the device is opened again, the recording goes on, and
    /// the stretch between is silence of its length once the timeline has placed what came.
    func testAChangeOpensTheDeviceAgain() throws {
        let device = FakeDevice(), clock = HandClock(), heard = Heard()
        let capture = capture(.call, device, clock)
        try capture.start { heard.add($0) }
        device.play(0.25, 16_000, at: 5_000)
        clock.advance(1)
        device.outdate()
        device.announce()
        wait("opened again", for: { device.counts.openings == 2 })
        clock.advance(0.4)
        wait("playing again", for: { device.play(0.5, 16_000, at: 5_001.4) })
        capture.stop()

        var timeline = CallTimeline(start: 5_000), track: [Int16] = []
        for buffer in heard.buffers {
            for write in timeline.place(.call, hostTime: buffer.hostTime, frameCount: buffer.samples.count, now: clock.now) {
                switch write {
                case .silence(let count): track += [Int16](repeating: 0, count: count)
                case .frames(let range): track += buffer.samples[range]
                }
            }
        }
        XCTAssertEqual(track, [Int16](repeating: 8_192, count: 16_000) + [Int16](repeating: 0, count: 6_400) + [Int16](repeating: 16_384, count: 16_000))
    }

    /// A change that was never announced is found by looking; one that is announced and changes
    /// nothing opens nothing.
    func testChangesAreLookedForAndNotBelieved() throws {
        let device = FakeDevice(), clock = HandClock()
        let capture = capture(.microphone, device, clock)
        try capture.start { _ in }
        clock.advance(2)
        device.play(0, 160, at: clock.now)
        for _ in 0..<5 { device.announce() }
        usleep(30_000)
        XCTAssertEqual(device.counts.openings, 1)
        device.outdate()
        wait("opened again", for: { device.counts.openings == 2 })
        capture.stop()
        XCTAssertEqual(device.counts.closings, 2)
    }

    /// Zeros while something plays: opened again, and the strip is told; and the first sound takes
    /// that back.
    func testSilenceIsNoticed() throws {
        let device = FakeDevice(), clock = HandClock()
        let capture = capture(.call, device, clock)
        try capture.start { _ in }
        device.play(0, 1_600, at: clock.now)
        for _ in 0..<12 {
            clock.advance(1)
            usleep(15_000)
        }
        wait("opened again", for: { device.counts.openings > 1 })
        wait("told", for: { capture.isUnheard })
        wait("heard", for: {
            device.play(0.5, 160, at: clock.now)
            return !capture.isUnheard
        })
        capture.stop()
    }

    /// Nothing to capture from: the start says why, with everything closed and nothing tried again.
    func testADeviceThatCannotBeOpened() throws {
        let device = FakeDevice(), clock = HandClock(), failure = CallDeviceError.step("AudioDeviceStart", status: 560_947_818)
        device.fail(failure)
        let capture = capture(.call, device, clock)
        XCTAssertThrowsError(try capture.start { _ in XCTFail("nothing can have come") }) { XCTAssertEqual($0 as? CallDeviceError, failure) }
        let counts = device.counts
        XCTAssertEqual(counts.openings, 1)
        XCTAssertGreaterThan(counts.closings, 0)
        clock.advance(100)
        usleep(30_000)
        XCTAssertEqual(device.counts.openings, 1)
        XCTAssertEqual(failure.description, "AudioDeviceStart answered 560947818 (!obj)")
        XCTAssertEqual(CallDeviceError.step("AudioDeviceStart", status: -50).description, "AudioDeviceStart answered -50")
    }

    /// A device lost on the way and not to be had is tried again until it is.
    func testADeviceThatComesBack() throws {
        let device = FakeDevice(), clock = HandClock(), heard = Heard()
        let capture = capture(.microphone, device, clock)
        try capture.start { heard.add($0) }
        device.play(0.25, 1_600, at: 5_000)
        device.fail(.noDevice("no microphone"))
        clock.advance(1)
        device.outdate()
        wait("tried again", for: {
            clock.advance(1)
            return device.counts.openings > 4
        })
        wait("told", for: {
            clock.advance(1)
            return capture.isUnheard
        })
        device.fail(nil)
        let back = clock.now
        wait("playing again", for: {
            clock.advance(5)
            return device.play(0.5, 1_600, at: back)
        })
        capture.stop()
        XCTAssertEqual(heard.samples.count, 3_200)
        XCTAssertFalse(capture.isUnheard)
    }

    /// While macOS asks the user, the start goes on without the track, which begins once there is
    /// an answer.
    func testAStartDoesNotWaitForTheUser() throws {
        let device = FakeDevice(), clock = HandClock(), heard = Heard()
        let capture = capture(.call, device, clock)
        capture.patience = 0.02
        device.hold(true)
        try capture.start { heard.add($0) }
        XCTAssertFalse(device.play(0.5, 160, at: 5_000))
        capture.patience = 5
        device.hold(false)
        wait("opened", for: { device.play(0.5, 160, at: 5_000) })
        capture.stop()
        XCTAssertEqual(heard.samples.count, 160)
    }

    /// Nor does a stop, the Mac being about to sleep: it returns, and the device is closed when it
    /// answers, with nothing handed over any more.
    func testAStopDoesNotWaitForTheUser() throws {
        let device = FakeDevice(), clock = HandClock(), heard = Heard()
        let capture = capture(.call, device, clock)
        capture.patience = 0.02
        device.hold(true)
        try capture.start { heard.add($0) }
        let began = Date()
        capture.stop()
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
        XCTAssertEqual(device.counts.closings, 0)
        device.hold(false)
        wait("closed", for: { device.counts.closings == 1 })
        XCTAssertFalse(device.play(0.5, 160, at: 5_000))
        XCTAssertEqual(device.counts.openings, 1)
        XCTAssertTrue(heard.buffers.isEmpty)
    }

    /// A stop that comes while the device is being opened again finds it closed and leaves it so: the
    /// microphone is not switched on once more after the user has stopped.
    func testAStopWhileTheDeviceIsChanging() throws {
        let device = FakeDevice(), clock = HandClock()
        let capture = capture(.microphone, device, clock)
        try capture.start { _ in }
        capture.patience = 0.02
        device.holdClosing(true)
        clock.advance(1)
        device.outdate()
        wait("closing", for: { device.counts.closings == 1 })
        capture.stop()
        device.holdClosing(false)
        wait("closed", for: { device.counts.closings == 2 })
        XCTAssertEqual(device.counts.openings, 1)
    }

    /// Two real captures through the real session: one loses its device for good in the middle, the
    /// other goes on, and the file has both at their length.
    @MainActor
    func testACallGoesOnWithoutATrack() async throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("CallCaptureTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: support) }
        let clock = HandClock(), voice = FakeDevice(rate: 48_000), sound = FakeDevice(rate: 44_100)
        let captures = [capture(.microphone, voice, clock), capture(.call, sound, clock)]
        let notetaker = Notetaker(support: support, encoder: AACCallEncoder(), clock: clock.clock)
        let session = try await notetaker.start(app: "Call", folder: nil, choices: NoteChoices(style: .markdown), microphone: captures[0], call: captures[1])
        XCTAssertTrue(session.missing.isEmpty)
        for tenth in 0..<40 {
            voice.play(0.25, 4_800, at: 5_000 + Double(tenth) / 10)
            if tenth == 20 {
                sound.fail(.noDevice("gone"))
                sound.outdate()
            }
            if tenth < 20 { sound.play(0.5, 4_410, at: 5_000 + Double(tenth) / 10) }
            clock.advance(0.1)
            usleep(5_000)
        }
        await notetaker.stop()
        let outcome = await notetaker.outcome(of: session)
        XCTAssertEqual(outcome.state, .final)
        let file = try CallAudioReader(XCTUnwrap(outcome.audio))
        var heard: [[Int16]] = [[], []]
        while let next = try file.next(16_000) { for channel in 0..<2 { heard[channel] += next[channel] } }
        XCTAssertEqual(heard.map(\.count), [64_000, 64_000])
        func level(_ samples: ArraySlice<Int16>) -> Int { samples.reduce(0) { $0 + abs(Int($1)) } / samples.count }
        XCTAssertEqual(level(heard[0][1_000..<63_000]), 8_192, accuracy: 100)
        XCTAssertEqual(level(heard[1][1_000..<31_000]), 16_384, accuracy: 200)
        XCTAssertLessThan(level(heard[1][33_000..<63_000]), 10)
    }
}
