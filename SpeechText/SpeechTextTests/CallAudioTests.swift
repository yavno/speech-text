// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import XCTest
@testable import SpeechTextCore

// MARK: - The kept file, really encoded (CallAudioCoder.swift)

/// Samples from nowhere but a seed, so that a failure comes back.
private struct Noise {
    var seed: UInt32 = 1
    mutating func next(_ level: Int) -> Int16 {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        return Int16((Int(seed >> 16) - 32_768) * level / 32_768)
    }
}

private func tone(_ hertz: Double, _ level: Double, _ count: Int) -> [Int16] {
    (0..<count).map { Int16((sin(Double($0) * 2 * .pi * hertz / 16_000) * level).rounded()) }
}

private func noise(_ level: Int, _ count: Int) -> [Int16] {
    var noise = Noise()
    return (0..<count).map { _ in noise.next(level) }
}

private func silence(_ count: Int) -> [Int16] { Array(repeating: 0, count: count) }

private func click(_ level: Int16, at: Int, of count: Int) -> [Int16] {
    var samples = silence(count)
    samples[at] = level
    return samples
}

private func bytes(_ samples: [Int16]) -> Data { samples.withUnsafeBufferPointer { Data(buffer: $0) } }

/// Every sample of each channel of an audio file.
private func decoded(_ url: URL) throws -> [[Int16]] {
    let reader = try CallAudioReader(url)
    var channels = Array(repeating: [Int16](), count: reader.channels)
    while let heard = try reader.next(1 << 16) {
        for (index, samples) in heard.enumerated() { channels[index] += samples }
    }
    return channels
}

private func loudest(_ samples: [Int16]) -> (at: Int, level: Int) {
    samples.indices.reduce((-1, 0)) { abs(Int(samples[$1])) > $0.1 ? ($1, abs(Int(samples[$1]))) : $0 }
}

final class CallAudioTests: XCTestCase {

    private var root: URL!
    private let encoder = AACCallEncoder()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CallAudioTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private var file: URL { root.appendingPathComponent("made.m4a") }

    private func tracks(_ microphone: Data, _ call: Data) throws -> CallTracks {
        let tracks = CallTracks(microphone: root.appendingPathComponent("microphone.pcm"), call: root.appendingPathComponent("call.pcm"),
                                samples: max(microphone.count, call.count) / 2)
        try microphone.write(to: tracks.microphone)
        try call.write(to: tracks.call)
        return tracks
    }

    private func made(_ microphone: [Int16], _ call: [Int16]) async throws -> CallAudioFile {
        try await encoder.encode(tracks(bytes(microphone), bytes(call)), to: file)
        return try await encoder.read(file)
    }

    /// AAC puts 2,112 samples before the sound and fills its last packet of 1,024: what is read
    /// back is as long as what went in all the same, to the sample, on either side of both.
    func testEveryLengthReadsBackToTheSample() async throws {
        for count in [1, 2, 159, 1_023, 1_024, 1_025, 2_111, 2_112, 2_113, 3_199, 15_999, 16_001, 65_535, 65_536, 65_537, 960_007] {
            let read = try await made(tone(300, 6_000, count), noise(6_000, count))
            XCTAssertEqual(read.samples, count)
            XCTAssertEqual(read.recorded.valid, count)
            XCTAssertEqual((count + read.recorded.priming + read.recorded.remainder) % 1_024, 0, "whole packets")
            XCTAssertTrue(read.isWhole(count))
            XCTAssertEqual(read.channels, 2)
        }
    }

    /// Half an hour, as long as most calls: nothing slips on the way to its end.
    func testHalfAnHour() async throws { try await keeps(minutes: 30) }

    /// The longest call the spec promises. It writes 460 MB and takes 12 s to show what half an
    /// hour shows, so it is run by hand: `TEST_RUNNER_SPEECHTEXT_LONG_CALL=1 xcodebuild test …`.
    func testTwoHours() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SPEECHTEXT_LONG_CALL"] == "1", "set SPEECHTEXT_LONG_CALL=1 to encode two hours")
        try await keeps(minutes: 120)
    }

    /// A call of noise with a click in the last second of its other track, at the sample it was
    /// put: that track has only the click, which all the zeros before it have to leave standing.
    private func keeps(minutes: Int) async throws {
        let samples = minutes * 60 * CallJournal.sampleRate, at = samples - 4_321
        let tracks = try tracks(Data(), Data())
        let (microphone, call) = (try FileHandle(forWritingTo: tracks.microphone), try FileHandle(forWritingTo: tracks.call))
        let minute = bytes(noise(6_000, 60 * CallJournal.sampleRate))
        for _ in 0..<minutes { try microphone.write(contentsOf: minute) }
        try call.truncate(atOffset: UInt64(samples * 2))
        try call.seek(toOffset: UInt64(at * 2))
        try call.write(contentsOf: bytes([20_000]))
        try await encoder.encode(CallTracks(microphone: tracks.microphone, call: tracks.call, samples: samples), to: file)
        let read = try await encoder.read(file)
        XCTAssertEqual(read.samples, samples)
        XCTAssertTrue(read.isWhole(samples))
        XCTAssertEqual(read.silent, [])
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber).intValue
        XCTAssertEqual(size * 8 / (minutes * 60), 64_000, accuracy: 5_000, "bits a second")

        let reader = try CallAudioReader(file)
        var passed = 0, last: [Int16] = []
        while let heard = try reader.next(1 << 16) {
            passed += heard[1].count
            if passed > samples - CallJournal.sampleRate { last += heard[1] }
        }
        XCTAssertEqual(samples - last.count + loudest(last).at, at)
    }

    /// A click in each track is in its own channel, at its own sample.
    func testAClickIsWhereItWas() async throws {
        let count = 48_000
        for (left, right) in [(0, 47_999), (1, 1_024), (1_023, 30_000), (20_000, 20_001), (47_999, 0)] {
            _ = try await made(click(20_000, at: left, of: count), click(20_000, at: right, of: count))
            let heard = try decoded(file)
            XCTAssertEqual(heard.map(\.count), [count, count])
            XCTAssertEqual(heard.map { loudest($0).at }, [left, right])
            XCTAssertTrue(heard.allSatisfy { loudest($0).level > 15_000 })
        }
    }

    /// The shorter track is silent from its end on, whether a crash cut it, half a sample more
    /// with it, or it never had any sound. It ends inside one of the encoder's blocks, with
    /// others after it.
    func testTracksOfUnequalLength() async throws {
        let whole = noise(6_000, 200_000)
        let half = bytes(Array(whole.prefix(70_000))) + Data([0x7F])
        for (index, short) in [half, Data(), bytes(silence(70_000))].enumerated() {
            for isCall in [true, false] {
                try await encoder.encode(isCall ? tracks(bytes(whole), short) : tracks(short, bytes(whole)), to: file)
                let read = try await encoder.read(file)
                let track = isCall ? CallTrack.call : .microphone
                XCTAssertTrue(read.isWhole(200_000))
                XCTAssertEqual(read.silent, index == 0 ? [] : [track])
                let heard = try decoded(file)[isCall ? 1 : 0]
                if index == 0 { XCTAssertGreaterThan(loudest(Array(heard.prefix(70_000))).level, 4_000) }
                // A packet past its end, where the sound it ended with still rings.
                XCTAssertLessThanOrEqual(loudest(Array(heard.dropFirst(index == 0 ? 72_048 : 0))).level, Int(CallKeeping.leak))
            }
        }
        let read = try await made(silence(20_000), silence(20_000))
        XCTAssertTrue(read.isWhole(20_000))
        XCTAssertEqual(read.silent, [.microphone, .call])
    }

    /// What `CallKeeping.leak` and `audible` stand on. An empty track beside a loud one reads
    /// back as silent, though not as zeros; and a track as loud as `audible` in one sample reads
    /// back as heard, wherever that sample is and whatever is beside it.
    func testSilenceAndTheFaintestSoundAreToldApart() async throws {
        var leaked = 0
        for level in [50, 1_000, 16_000, 32_000] {
            let loud: [[Int16]] = [(0..<32_000).map { $0 % 3_777 == 0 ? Int16(level) : 0 }, tone(440, Double(level), 32_000), noise(level, 32_000),
                                   Array(repeating: Int16(level), count: 32_000)]
            for samples in loud {
                let read = try await made(samples, silence(32_000))
                XCTAssertEqual(read.silent, [.call])
                leaked = max(leaked, loudest(try decoded(file)[1]).level)
                let other = try await made(silence(32_000), samples)
                XCTAssertEqual(other.silent, [.microphone])
            }
        }
        XCTAssertGreaterThan(leaked, 0, "an empty channel no longer reads back with anything in it: `leak` can go")

        for (index, beside) in [silence(24_000), noise(20_000, 24_000), tone(440, 8_000, 24_000)].enumerated() {
            for at in stride(from: 11_000 + index * 13, to: 12_100, by: 59) {
                let read = try await made(click(CallKeeping.audible, at: at, of: 24_000), beside)
                XCTAssertFalse(read.silent.contains(.microphone), "a click at \(at)")
            }
        }
        // A track that only ever goes below zero, as no real one does, is heard by its size.
        for level in [CallKeeping.audible, 6_000] {
            let below = try await made(tone(300, 1, 24_000).map { _ in -level }, silence(24_000))
            XCTAssertEqual(below.silent, [.call])
            XCTAssertLessThanOrEqual(try decoded(file)[0].max() ?? 0, CallKeeping.leak, "it has to have nothing above zero to say anything")
        }
        let quiet = try await made(tone(300, 40, 24_000), noise(20_000, 24_000))
        XCTAssertEqual(quiet.silent, [], "a voice at -58 dB")
    }

    /// Which counts are the recording's: what the container says has to be the length, and what
    /// was decoded that or that with what AAC added, whole, at either end. Not a sample less, nor
    /// a longer file that lacks a packet.
    func testWhatIsWhole() {
        func isWhole(_ samples: Int, valid: Int = 960_000) -> Bool {
            CallAudioFile(channels: 2, samples: samples, recorded: .init(valid: valid, priming: 2_112, remainder: 448), silent: []).isWhole(960_000)
        }
        for samples in [960_000, 960_448, 962_112, 962_560] { XCTAssertTrue(isWhole(samples), "\(samples)") }
        // From a decoder that takes nothing off: one packet gone, two, three.
        for samples in [961_536, 960_512, 959_488] + [959_999, 960_001, 959_424, 962_559, 962_561, 0] { XCTAssertFalse(isWhole(samples), "\(samples)") }
        for valid in [959_999, 960_001, 0] { XCTAssertFalse(isWhole(960_000, valid: valid)) }
    }

    /// A spoiled packet costs what it held and no error, and the container goes on saying the
    /// whole length. In a file whose last packet holds one sample of the recording the file reads
    /// back one sample short: any room for a difference would let it pass.
    func testAPacketGoneIsOneSampleShort() async throws {
        let count = 922_561
        _ = try await made(tone(300, 6_000, count), noise(6_000, count))
        var spoiled = try Data(contentsOf: file)
        spoiled.replaceSubrange(300_000..<300_020, with: Data(repeating: 0xFF, count: 20))
        try spoiled.write(to: file)
        let read = try await encoder.read(file)
        XCTAssertEqual(read.recorded, .init(valid: count, priming: 2_112, remainder: 1_023))
        XCTAssertEqual((count - read.samples) % 1_024, 1)
        XCTAssertFalse(read.isWhole(count))
    }

    /// An encoder that fails on a full disk cannot say so: the room left does.
    func testAFullDiskIsCalledOne() async throws {
        let tracks = try tracks(bytes(noise(6_000, 16_000)), bytes(noise(6_000, 16_000)))
        let nowhere = root.appendingPathComponent("gone/made.m4a")
        for (room, isFull) in [(0, true), (73_535, true), (73_536, false), (nil, false)] as [(Int?, Bool)] {
            do {
                try await AACCallEncoder(room: { _ in room }).encode(tracks, to: nowhere)
                XCTFail("encoded")
            } catch { XCTAssertEqual(CallTrouble(writing: error) == .diskFull, isFull, "\(room as Any)") }
        }
        try await AACCallEncoder(room: { _ in 0 }).encode(tracks, to: file)
    }

    /// A file spoiled after it was closed either cannot be read or is found to be of another
    /// length; never the recording.
    func testASpoiledFileIsNotTheRecording() async throws {
        _ = try await made(tone(300, 6_000, 960_000), noise(6_000, 960_000))
        let whole = try Data(contentsOf: file)
        var spoiled = whole, zeroed = whole
        spoiled.replaceSubrange(300_000..<300_100, with: Data(repeating: 0xFF, count: 100))
        zeroed.replaceSubrange(300_000..<320_000, with: Data(count: 20_000))
        for data in [spoiled, zeroed, whole.prefix(whole.count / 2), whole.dropLast(100), Data()] {
            try data.write(to: file)
            let read = try? await encoder.read(file)
            XCTAssertNotEqual(read?.isWhole(960_000), true)
        }
    }

    /// A file the Mac opens and cannot decode: its container is read and its codec is nobody's.
    /// It is the one way into the reader's second failure, after the file's format is known, and
    /// that is an error like any other. Seen on macOS 27.0, 2026-12-16: it opens, gives two
    /// channels, and refuses the samples' format with 'fmt?'.
    func testAFileNothingDecodesIsNotTheRecording() async throws {
        func bigEndian<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
        var caf = Data("caff".utf8) + bigEndian(UInt16(1)) + bigEndian(UInt16(0))
        caf += Data("desc".utf8) + bigEndian(Int64(32)) + bigEndian(Float64(16_000).bitPattern) + Data("zzzz".utf8)
        caf += [0, 64, 1_024, 2, 0].map { bigEndian(UInt32($0)) }.joined()
        caf += Data("data".utf8) + bigEndian(Int64(4 + 640)) + bigEndian(UInt32(0)) + Data(count: 640)
        try caf.write(to: file)
        do {
            _ = try await encoder.read(file)
            XCTFail("read a file of no known codec")
        } catch {}
        XCTAssertThrowsError(try CallAudioReader(file))
    }

    /// A track that cannot be read is an error, never silence.
    func testATrackThatIsNotThereIsNoSilence() async throws {
        let tracks = try tracks(bytes(noise(6_000, 16_000)), bytes(noise(6_000, 16_000)))
        try FileManager.default.removeItem(at: tracks.call)
        do {
            try await encoder.encode(tracks, to: file)
            XCTFail("encoded without its call")
        } catch {}
    }
}

// MARK: - A scripted call (ScriptedCall.swift)

@MainActor
final class ScriptedCallTests: XCTestCase {

    private var root: URL!
    private var folder: URL { root.appendingPathComponent("Scripted") }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ScriptedCallTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// A file a person might put there: any rate, any number of channels.
    private func write(_ name: String, rate: Double, _ channels: [[Int16]]) throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: AVAudioChannelCount(channels.count), interleaved: false))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(channels[0].count)))
        buffer.frameLength = buffer.frameCapacity
        for (index, samples) in channels.enumerated() {
            for (at, sample) in samples.enumerated() { buffer.int16ChannelData![index][at] = sample }
        }
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        try AVAudioFile(forWriting: folder.appendingPathComponent(name), settings: settings, commonFormat: .pcmFormatInt16, interleaved: false).write(from: buffer)
    }

    /// The file's samples in their order, each buffer stamped with when its first one was due,
    /// silence after the file's end, and at the stop everything up to that moment.
    func testAFilePlaysInRealTime() throws {
        let sound = noise(6_000, 20_000)
        try write("microphone.wav", rate: 16_000, [sound])
        let clock = HandClock()
        let source = ScriptedCallSource(.microphone, in: folder, clock: clock.clock)
        let heard = Heard()
        try source.start { heard.add($0) }
        for _ in 0..<15 { clock.advance(0.1) }
        clock.advance(0.0125)
        source.stop()
        let buffers = heard.buffers
        XCTAssertEqual(buffers.flatMap(\.samples), sound + silence(24_200 - 20_000))
        var at = 0
        for buffer in buffers {
            XCTAssertEqual(buffer.hostTime, 5_000 + Double(at) / 16_000, accuracy: 0.000_01)
            at += buffer.samples.count
        }
        clock.advance(1)
        Thread.sleep(forTimeInterval: 0.06)
        XCTAssertEqual(heard.buffers.count, buffers.count, "nothing after the stop")
    }

    /// Two files as they come, of other rates and channels, through the whole of it on the Mac's
    /// own clock: each on its own channel, and as far apart in the kept file as their own host
    /// times and their places in their files say, however late a busy Mac started either.
    func testACallOfTwoFiles() async throws {
        let microphone = click(20_000, at: 22_050, of: 44_100), call = click(20_000, at: 12_000, of: 24_000)
        try write("microphone.wav", rate: 44_100, [microphone])
        try write("call.aiff", rate: 48_000, [call, call])
        let notetaker = Notetaker(support: root.appendingPathComponent("Support"), encoder: AACCallEncoder())
        let sources = [CallTrack.microphone, .call].map { Stamped(ScriptedCallSource($0, in: folder)) }
        let session = try await notetaker.start(app: "Scripted call", folder: nil, choices: NoteChoices(style: .markdown),
                                                microphone: sources[0], call: sources[1])
        // Both files are over a second after the later one began: what is due is handed over at
        // the stop, whenever that comes.
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(notetaker.isRecording)
        await notetaker.stop()
        let outcome = await notetaker.outcome(of: session)
        XCTAssertEqual(outcome.state, .final)
        XCTAssertTrue(outcome.waits)
        let heard = try decoded(XCTUnwrap(outcome.audio))
        XCTAssertTrue(heard.allSatisfy { loudest($0).level > 2_000 })
        let due = [try XCTUnwrap(sources[0].began) + 0.5, try XCTUnwrap(sources[1].began) + 0.25]
        let apart = Double(loudest(heard[0]).at - loudest(heard[1]).at)
        // Each track's first buffer may be written where the track stands when it is no further
        // ahead than the timeline's tolerance; and a sample for each rounding.
        XCTAssertEqual(apart, (due[0] - due[1]) * 16_000, accuracy: Double(CallTimeline.tolerance + 4))
    }

    /// A call is a scripted one only while both of its files are there.
    func testWhenACallIsScripted() throws {
        XCTAssertFalse(ScriptedCallSource.isSetUp(in: root.appendingPathComponent("nowhere")))
        XCTAssertFalse(ScriptedCallSource.isSetUp(in: folder))
        try write("call.aiff", rate: 16_000, [[0, 0]])
        XCTAssertFalse(ScriptedCallSource.isSetUp(in: folder))
        try write("microphone 2.wav", rate: 16_000, [[0, 0]])
        XCTAssertFalse(ScriptedCallSource.isSetUp(in: folder))
        try write("microphone.wav", rate: 16_000, [[0, 0]])
        XCTAssertTrue(ScriptedCallSource.isSetUp(in: folder))
    }

    /// With nothing set up there is nothing to record, and nothing is left on the disk; with one
    /// of the two files the call is recorded without the other.
    func testWithNoFilesNothingStarts() async throws {
        for missing in [folder, root.appendingPathComponent("nowhere")] {
            let support = root.appendingPathComponent("Support")
            let notetaker = Notetaker(support: support, encoder: AACCallEncoder())
            do {
                _ = try await notetaker.start(app: "Scripted call", folder: nil, choices: NoteChoices(style: .markdown),
                                              microphone: ScriptedCallSource(.microphone, in: missing), call: ScriptedCallSource(.call, in: missing))
                XCTFail("started")
            } catch { XCTAssertEqual(error as? CallStartError, .nothingToRecord) }
            XCTAssertFalse(notetaker.isRecording)
            // The folder the journals go in stays, empty.
            XCTAssertEqual((try? FileManager.default.subpathsOfDirectory(atPath: support.path)) ?? [], ["Journals"])
        }
        try write("call.wav", rate: 16_000, [noise(6_000, 1_600)])
        let notetaker = Notetaker(support: root.appendingPathComponent("Support"), encoder: AACCallEncoder())
        let session = try await notetaker.start(app: "Scripted call", folder: nil, choices: NoteChoices(style: .markdown),
                                                microphone: ScriptedCallSource(.microphone, in: folder), call: ScriptedCallSource(.call, in: folder))
        XCTAssertEqual(session.missing, [.microphone])
        await notetaker.stop()
        _ = await notetaker.outcome(of: session)
    }
}

/// A clock that moves when a test says so.
private final class HandClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 5_000
    func advance(_ by: TimeInterval) { lock.withLock { seconds += by } }
    var clock: CallClock { CallClock(hostTime: { self.lock.withLock { self.seconds } }, date: { Date() }, timeZone: { .current }) }
}

/// A source, with the time it stamped its first buffer.
private final class Stamped: CallAudioSource, @unchecked Sendable {
    private let source: CallAudioSource
    private let heard = Heard()
    var began: TimeInterval? { heard.buffers.first?.hostTime }

    init(_ source: CallAudioSource) { self.source = source }

    func start(_ deliver: @escaping @Sendable (CallAudioBuffer) -> Void) throws {
        try source.start { [heard] in
            heard.add($0)
            deliver($0)
        }
    }

    func stop() { source.stop() }
}

/// What a source handed over, from its own thread.
private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [CallAudioBuffer] = []
    var buffers: [CallAudioBuffer] { lock.withLock { list } }
    func add(_ buffer: CallAudioBuffer) { lock.withLock { list.append(buffer) } }
}
