// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import AudioToolbox
import Foundation

// MARK: - The file that is kept of a call

/// Makes and reads back the AAC `.m4a` that is kept of a call. The only file of the notetaker's
/// that imports AudioToolbox, and in this package rather than the app because a journal's audio
/// is deleted on the strength of it: what decides that has to be in a test's reach.
///
/// ExtAudioFile rather than AVAudioFile, which closes its file as it is released and has no way
/// to say that the closing failed.
public struct AACCallEncoder: CallAudioEncoder {
    /// For both channels together: 29 MB an hour. Stage 0's starting point, chosen for the final
    /// pass that reads this file (docs/specs/2026-11-25-notetaker.md › Stage 0).
    static let bitRate: UInt32 = 64_000

    /// Frames handled at once: 4 s.
    private static let block = 1 << 16

    /// Its own queue, below dictation's work: two hours take 11 s to encode and 2 s to read back
    /// (macOS 27.0.1, 2026-12-15), and that long on Swift's shared threads would hold one of the
    /// few a dictation's tasks run on.
    private static let queue = DispatchQueue(label: "SpeechText.AACCallEncoder", qos: .utility)

    /// The bytes free on the volume of a folder; nil when it does not say.
    private let room: @Sendable (URL) -> Int?

    public init() {
        self.init { try? $0.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity }
    }

    /// A test's way to a full disk.
    init(room: @escaping @Sendable (URL) -> Int?) { self.room = room }

    public func encode(_ tracks: CallTracks, to url: URL) async throws {
        try await Self.onQueue { try encode(tracks, to: url) }
    }

    public func read(_ url: URL) async throws -> CallAudioFile {
        try await Self.onQueue { try Self.read(url) }
    }

    private static func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { waiter in queue.async { waiter.resume(with: Result(catching: work)) } }
    }

    private func encode(_ tracks: CallTracks, to url: URL) throws {
        let files = try [tracks.microphone, tracks.call].map { try FileHandle(forReadingFrom: $0) }
        defer { for file in files { try? file.close() } }
        do {
            try Self.write(files, samples: tracks.samples, to: url)
        } catch {
            throw isOutOfRoom(for: tracks.samples, at: url) ? POSIXError(.ENOSPC) : error
        }
    }

    private static func write(_ files: [FileHandle], samples: Int, to url: URL) throws {
        var format = AudioStreamBasicDescription()
        format.mSampleRate = Double(CallJournal.sampleRate)
        format.mFormatID = kAudioFormatMPEG4AAC
        format.mChannelsPerFrame = 2
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        var made: ExtAudioFileRef?
        try check(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileM4AType, &format, &layout, AudioFileFlags.eraseFile.rawValue, &made))
        let file = made!
        var isOpen = true
        defer { if isOpen { ExtAudioFileDispose(file) } }

        var client = samplesFormat(rate: Double(CallJournal.sampleRate), channels: 2)
        try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, size(client), &client))
        var converter: AudioConverterRef?
        var converterSize = size(converter)
        try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioConverter, &converterSize, &converter))
        var rate = bitRate
        try check(AudioConverterSetProperty(converter!, kAudioConverterEncodeBitRate, size(rate), &rate))
        // The file takes up its converter's change only when told of one (ExtendedAudioFile.h).
        var configuration: OpaquePointer?
        try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ConverterConfig, size(configuration), &configuration))

        let blocks = Blocks(channels: 2, frames: block)
        var written = 0
        while written < samples {
            let count = min(block, samples - written)
            for (channel, file) in files.enumerated() { try fill(blocks.channel(channel), count, from: file) }
            try check(ExtAudioFileWrite(file, UInt32(count), blocks.list(frames: count)))
            written += count
        }
        isOpen = false
        try check(ExtAudioFileDispose(file))
    }

    /// The track's next `count` samples, and silence once it has no more: after a failed write
    /// or a crash it may be shorter than the recording, or end in half a sample. A read that
    /// fails throws, and is never taken for the end of the track.
    private static func fill(_ channel: UnsafeMutablePointer<Int16>, _ count: Int, from file: FileHandle) throws {
        try autoreleasepool {
            let bytes = UnsafeMutableRawBufferPointer(start: channel, count: count * 2)
            var filled = 0
            while filled < bytes.count, let data = try file.read(upToCount: bytes.count - filled), !data.isEmpty {
                data.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: bytes[filled...]))
                filled += data.count
            }
            if filled < bytes.count { memset(bytes.baseAddress! + filled / 2 * 2, 0, bytes.count - filled / 2 * 2) }
        }
    }

    /// Whether the disk has no room for a recording's file, its first part being there already.
    /// The encoder cannot say so itself: a disk that fills up under it gives -40, an error about
    /// a position in the file, and creating a file on a full one gives `wht?` (macOS 27.0.1,
    /// 2026-12-15).
    private func isOutOfRoom(for samples: Int, at url: URL) -> Bool {
        // A URL of its own, since one keeps the values it was once asked for.
        guard let free = room(URL(fileURLWithPath: url.deletingLastPathComponent().path)) else { return false }
        let there = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        // 8,000 bytes a second, and 64 KB for what the container adds.
        return free + there < samples / 2 + 65_536
    }

    private static func read(_ url: URL) throws -> CallAudioFile {
        let file = try CallAudioReader(url)
        var silent = Set(CallTrack.allCases)
        var samples = 0
        while let heard = try file.next(block) {
            samples += heard[0].count
            for (channel, track) in [CallTrack.microphone, .call].enumerated() where silent.contains(track) && channel < heard.count {
                if isHeard(heard[channel]) { silent.remove(track) }
            }
        }
        return CallAudioFile(channels: file.channels, samples: samples, recorded: try file.recorded(), silent: silent)
    }

    private static func isHeard(_ samples: UnsafeBufferPointer<Int16>) -> Bool {
        // Digital silence is told by comparing it with itself a sample on, as `CallKeeping` does.
        if samples[0] == 0, memcmp(samples.baseAddress!, samples.baseAddress! + 1, (samples.count - 1) * 2) == 0 { return false }
        return samples.contains { $0 > CallKeeping.leak || $0 < -CallKeeping.leak }
    }
}

/// An audio file of any kind the Mac reads, opened and decoded to 16-bit samples at 16 kHz, one
/// run of them for each of its channels. Read by one thread at a time.
final class CallAudioReader {
    let channels: Int
    private let file: ExtAudioFileRef
    private var blocks: Blocks?

    init(_ url: URL) throws {
        var opened: ExtAudioFileRef?
        try check(ExtAudioFileOpenURL(url as CFURL, &opened))
        file = opened!
        // `channels` is set only once nothing more can throw: an initializer that throws with
        // every property set runs `deinit`, which would dispose of the file a second time.
        let count: Int
        do {
            var format = AudioStreamBasicDescription()
            var formatSize = size(format)
            try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &formatSize, &format))
            count = Int(format.mChannelsPerFrame)
            var client = samplesFormat(rate: Double(CallJournal.sampleRate), channels: count)
            try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, size(client), &client))
        } catch {
            ExtAudioFileDispose(opened!)
            throw error
        }
        channels = count
    }

    deinit { ExtAudioFileDispose(file) }

    /// What the container says of its length. A kind of file that keeps no such record throws.
    func recorded() throws -> CallAudioFile.Recorded {
        var container: AudioFileID?
        var containerSize = size(container)
        try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioFile, &containerSize, &container))
        var table = AudioFilePacketTableInfo()
        var tableSize = size(table)
        try check(AudioFileGetProperty(container!, kAudioFilePropertyPacketTableInfo, &tableSize, &table))
        return CallAudioFile.Recorded(valid: Int(table.mNumberValidFrames), priming: Int(table.mPrimingFrames), remainder: Int(table.mRemainderFrames))
    }

    /// Up to `frames` samples of each channel, good until the next call; nil at the end.
    func next(_ frames: Int) throws -> [UnsafeBufferPointer<Int16>]? {
        if blocks.map({ $0.frames < frames }) ?? true { blocks = Blocks(channels: channels, frames: frames) }
        let blocks = blocks!
        var count = UInt32(frames)
        try check(ExtAudioFileRead(file, &count, blocks.list(frames: frames)))
        guard count > 0 else { return nil }
        return (0..<channels).map { UnsafeBufferPointer(start: blocks.channel($0), count: Int(count)) }
    }
}

/// Room for a run of samples of each channel, with the list that hands it to AudioToolbox.
private final class Blocks {
    let frames: Int
    private let channels: Int
    private let samples: UnsafeMutablePointer<Int16>
    private let buffers: UnsafeMutableAudioBufferListPointer

    init(channels: Int, frames: Int) {
        (self.channels, self.frames) = (channels, frames)
        samples = .allocate(capacity: channels * frames)
        samples.initialize(repeating: 0, count: channels * frames)
        buffers = AudioBufferList.allocate(maximumBuffers: channels)
    }

    deinit {
        samples.deallocate()
        free(buffers.unsafeMutablePointer)
    }

    func channel(_ index: Int) -> UnsafeMutablePointer<Int16> { samples + index * frames }

    /// Set anew for every call, since a read writes into it how much it read.
    func list(frames: Int) -> UnsafeMutablePointer<AudioBufferList> {
        for index in 0..<channels {
            buffers[index] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 2), mData: channel(index))
        }
        return buffers.unsafeMutablePointer
    }
}

/// 16-bit samples, each channel in a run of its own.
private func samplesFormat(rate: Double, channels: Int) -> AudioStreamBasicDescription {
    AudioStreamBasicDescription(
        mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 16, mReserved: 0)
}

private func size<T>(_ value: T) -> UInt32 { UInt32(MemoryLayout<T>.size) }

private func check(_ status: OSStatus) throws {
    guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
}
