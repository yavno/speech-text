// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import os

// MARK: - Off the real-time thread

/// What a device gave in one go, its channels averaged to one, at the device's own rate.
public struct CaptureChunk: Equatable, Sendable {
    /// When its first sample was captured, as `CallAudioBuffer.hostTime`.
    public var hostTime: TimeInterval
    public var samples: [Float]
}

/// Carries a device's sound from its real-time thread to one that may wait: room made
/// beforehand, one thread writing and one reading.
///
/// The writer must never wait, allocate or make a system call, or the device glitches, for the
/// dictation and the call app that read it as well. So the two tell each other how far they are
/// under a lock that both only ever try: whoever finds it taken goes on without, and says so the
/// next time round, with nothing lost, since each keeps its own count. Nobody waiting for it is
/// also what keeps giving it back free of a system call. `Atomic` would say the same in fewer
/// words; it is macOS 15's.
///
/// `@unchecked Sendable`: the writer's fields are touched by the writer alone and the reader's by
/// the reader alone; a sample is read only once the count that covers it has gone through the
/// lock, and written over only once the count that frees it has.
public final class CaptureRing: @unchecked Sendable {
    private struct Header {
        var hostTime: TimeInterval
        var frames: Int
    }

    /// How far each side is, in all since the start: counts only grow.
    private struct Progress: Sendable {
        var written = 0
        var readHeaders = 0
        var readSamples = 0
    }

    /// 10.9 s at 48 kHz, 2 MB: how long the journal's disk may hold the reader up before sound is
    /// lost. A power of two, so that a place in the ring is a mask away. A first guess.
    static let capacity = 1 << 19
    /// As many buffers as that is at 64 frames each, a small buffer for a device.
    static let headerCapacity = capacity / 64

    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
    private let headers = UnsafeMutablePointer<Header>.allocate(capacity: headerCapacity)
    private let progress = OSAllocatedUnfairLock(initialState: Progress())

    // The writer's.
    /// Where a list's first buffer is in it, looked up here and not by the writer.
    private let firstBuffer = MemoryLayout<AudioBufferList>.offset(of: \.mBuffers)!
    private var written = 0
    private var writtenSamples = 0
    private var seen = Progress()
    private var lost = 0

    // The reader's.
    private var read = 0
    private var readSamples = 0

    public init() {
        // Written to here, so that the writer is not the first to touch a page of it.
        samples.initialize(repeating: 0, count: Self.capacity)
        headers.initialize(repeating: Header(hostTime: 0, frames: 0), count: Self.headerCapacity)
    }

    deinit {
        samples.deallocate()
        headers.deallocate()
    }

    // MARK: The writer

    /// Takes one buffer of 32-bit floats, on the device's real-time thread. A list has a buffer for
    /// each of the device's streams, and a buffer as many channels as its stream, interleaved; so
    /// planar sound is many buffers of one channel and needs nothing of its own. One that does not
    /// fit is left out whole, and its stretch is silence in the track, as any other gap.
    ///
    /// The list is read as the C struct it is: `UnsafeMutableAudioBufferListPointer` is not inlined in
    /// a release build, and walks it by way of the Swift runtime, which may allocate. As it is, the
    /// build's only calls out of here try the lock and give it back (Xcode 27.3, 2026-12-17).
    public func write(_ list: UnsafePointer<AudioBufferList>, hostTime: TimeInterval) {
        let buffers = (UnsafeRawPointer(list) + firstBuffer).assumingMemoryBound(to: AudioBuffer.self)
        let count = Int(list.pointee.mNumberBuffers)
        var channels = 0, frames = Int.max
        for index in 0..<count where buffers[index].mData != nil && buffers[index].mNumberChannels > 0 {
            let buffer = buffers[index]
            channels += Int(buffer.mNumberChannels)
            frames = min(frames, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / Int(buffer.mNumberChannels))
        }
        guard channels > 0, frames > 0 else { return }

        if writtenSamples + frames - seen.readSamples <= Self.capacity, written - seen.readHeaders < Self.headerCapacity {
            let start = writtenSamples, share = 1 / Float(channels)
            for frame in 0..<frames { samples[(start + frame) & (Self.capacity - 1)] = 0 }
            for index in 0..<count {
                guard let interleaved = buffers[index].mData?.assumingMemoryBound(to: Float.self) else { continue }
                let stride = Int(buffers[index].mNumberChannels)
                for frame in 0..<frames {
                    var sum: Float = 0
                    for channel in 0..<stride { sum += interleaved[frame * stride + channel] }
                    samples[(start + frame) & (Self.capacity - 1)] += sum * share
                }
            }
            headers[written % Self.headerCapacity] = Header(hostTime: hostTime, frames: frames)
            writtenSamples += frames
            written += 1
        } else {
            lost += frames
        }
        let written = written
        let seen = progress.withLockIfAvailable { progress in
            progress.written = written
            return progress
        }
        if let seen { self.seen = seen }
    }

    // MARK: The reader

    /// What was written since the last reading, as far as the writer has told.
    public func take() -> [CaptureChunk] {
        let (read, readSamples) = (read, readSamples)
        let written = progress.withLockIfAvailable { progress in
            (progress.readHeaders, progress.readSamples) = (read, readSamples)
            return progress.written
        }
        return chunks(upTo: written ?? read)
    }

    /// The rest, once the device has stopped and nothing writes any more, and how many frames in
    /// all found no room.
    public func rest() -> (chunks: [CaptureChunk], lost: Int) {
        (chunks(upTo: written), lost)
    }

    private func chunks(upTo written: Int) -> [CaptureChunk] {
        (read..<written).map { index in
            let header = headers[index % Self.headerCapacity], start = readSamples
            read += 1
            readSamples += header.frames
            return CaptureChunk(hostTime: header.hostTime, samples: (0..<header.frames).map { samples[(start + $0) & (Self.capacity - 1)] })
        }
    }
}

// MARK: - To a track's samples

/// Turns a device's sound into a track's, 16 kHz and 16 bits, each buffer stamped with when its
/// own first sample was captured.
///
/// No sample is lost or added however long the call is: the system's converter, fed buffer by
/// buffer, gave for two hours of 24, 44.1 and 48 kHz exactly as many samples as the length comes
/// to, with a click a second before the end at its own sample (macOS 27.0.1, 2026-12-17). It holds
/// some back, 6 samples or several hundred by the size of the buffers, so a stamp is worked out
/// from the place of a sample and not taken from the buffer that happened to push it out.
final class TrackConverter {
    /// How far a chunk may be stamped from where the one before it ended and still be its
    /// continuation. Past it there is a gap, or a device that began anew: what the converter holds
    /// belongs before that, so it is let out there, and the next chunk begins one of its own. The
    /// timeline's, which decides the same of a buffer.
    private static let tolerance = TimeInterval(CallTimeline.tolerance) / TimeInterval(CallJournal.sampleRate)

    /// Sound without a gap.
    private struct Run {
        let downsampler: PCMDownsampler
        /// Samples given to the converter, and when the last of them ended.
        var fed = 0
        var end: TimeInterval
        /// Samples it has given back.
        var out = 0
    }

    private let rate: Double
    private let format: AVAudioFormat
    private var run: Run?

    init?(rate: Double) {
        guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return nil }
        (self.rate, self.format) = (rate, format)
    }

    /// The chunks as buffers of a track, one for each stretch without a gap. A chunk with no stamp
    /// goes on from the one before it.
    func convert(_ chunks: [CaptureChunk]) -> [CallAudioBuffer] {
        var made: [CallAudioBuffer] = []
        // Whether the next samples out belong to the last buffer made here.
        var goesOn = false
        for chunk in chunks {
            let hostTime = chunk.hostTime.isNaN ? run?.end ?? .nan : chunk.hostTime
            if let end = run?.end, abs(hostTime - end) > Self.tolerance {
                add(run?.downsampler.flush(), to: &made, goesOn: goesOn)
                (run, goesOn) = (nil, false)
            }
            guard let input = buffer(chunk.samples) else { continue }
            if run == nil {
                run = PCMDownsampler(sourceFormat: format, targetRate: Double(CallJournal.sampleRate)).map { Run(downsampler: $0, end: hostTime) }
            }
            run?.fed += chunk.samples.count
            run?.end = hostTime + Double(chunk.samples.count) / rate
            if add(run?.downsampler.convert(input), to: &made, goesOn: goesOn) { goesOn = true }
        }
        return made
    }

    /// What the converter still holds, once nothing more comes.
    func finish() -> [CallAudioBuffer] {
        var made: [CallAudioBuffer] = []
        add(run?.downsampler.flush(), to: &made, goesOn: false)
        run = nil
        return made
    }

    /// Adds what came out of the converter to the last buffer, or as a new one, stamped by how far
    /// its first sample is, in the sound that went in, from where that ends now. False for nothing.
    @discardableResult
    private func add(_ bytes: Data?, to made: inout [CallAudioBuffer], goesOn: Bool) -> Bool {
        guard let bytes, !bytes.isEmpty, let run else { return false }
        let samples = bytes.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        if goesOn {
            made[made.count - 1].samples += samples
        } else {
            let behind = Double(run.fed) / rate - Double(run.out) / Double(CallJournal.sampleRate)
            made.append(CallAudioBuffer(hostTime: run.end - behind, samples: samples))
        }
        self.run?.out += samples.count
        return true
    }

    private func buffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        return buffer
    }
}
