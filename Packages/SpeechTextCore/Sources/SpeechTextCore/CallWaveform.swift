// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Accelerate
import Foundation

// MARK: - The picture of a recording

/// How loud each track of a call's recording is, all along it: the loudest sample in each tenth of
/// a second, which for two hours is 144,000 numbers.
public struct CallWaveform: Equatable, Sendable {
    /// The user on the left channel and the others on the right, as `AACCallEncoder` has them.
    let microphone: [UInt16]
    let call: [UInt16]

    /// Both sides at one place along the recording, each from 0 to 1.
    public struct Bar: Equatable, Sendable {
        public var microphone: Double
        public var call: Double
    }

    /// The loudness a track's tallest bar has to have to stand at full height: 1,000 of 32,768,
    /// -30 dB. Each track is drawn by its own loudest bar, since a microphone and a call app are
    /// seldom as loud as each other, and without a least one a track with nobody on it would show
    /// its noise as speech. A starting point, not measured on real calls.
    static let faintest = 1000.0

    private static let step = CallJournal.sampleRate / 10

    /// The whole recording in `count` bars. A bar is the mean of what it covers and not the loudest
    /// of it: in a long call each covers a minute, and some moment of every minute is loud.
    public func bars(_ count: Int) -> [Bar] {
        guard count > 0, !microphone.isEmpty else { return [] }
        func means(_ peaks: [UInt16]) -> [Double] {
            guard !peaks.isEmpty else { return Array(repeating: 0, count: count) }
            let means = (0..<count).map { bar in
                let first = min(bar * peaks.count / count, peaks.count - 1)
                let covered = peaks[first..<max(first + 1, (bar + 1) * peaks.count / count)]
                return Double(covered.reduce(0) { $0 + Int($1) }) / Double(covered.count)
            }
            let tallest = max(Self.faintest, means.max() ?? 0)
            return means.map { $0 / tallest }
        }
        return zip(means(microphone), means(call)).map(Bar.init)
    }

    /// How far along the recording a time is, from 0 to 1, and the time that far along it.
    public static func share(of time: TimeInterval, in length: TimeInterval) -> Double { length > 0 ? min(max(0, time / length), 1) : 0 }
    public static func time(at share: Double, in length: TimeInterval) -> TimeInterval { min(max(0, share), 1) * length }

    /// Reads a recording from its start to its end on a thread of its own, as the encoder does: it
    /// holds none of the few that a dictation's tasks run on. Nil once its task is cancelled. A file on a server that is gone keeps the thread, and nobody waits for it: the
    /// page draws a flat line meanwhile.
    static func read(_ url: URL) async throws -> CallWaveform? {
        let wanted = Wanted()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                DispatchQueue(label: "SpeechText.CallWaveform", qos: .userInitiated).async {
                    waiter.resume(with: Result { try read(url) { wanted.isSo } })
                }
            }
        } onCancel: {
            wanted.no()
        }
    }

    private static func read(_ url: URL, while isWanted: () -> Bool) throws -> CallWaveform? {
        let reader = try CallAudioReader(url)
        var tracks = [Peaks(), Peaks()]
        // 4 s at a time, as the encoder's own blocks are.
        while let heard = try reader.next(step * 40) {
            guard isWanted() else { return nil }
            for (track, samples) in heard.prefix(2).enumerated() { tracks[track].take(samples) }
        }
        return CallWaveform(microphone: tracks[0].whole, call: tracks[1].whole)
    }

    /// One track's peaks as its samples come, however many come at once. Accelerate looks at them: a
    /// loop over a hundred million samples takes a debug build many minutes.
    struct Peaks {
        private var peaks: [UInt16] = []
        private var loudest: UInt16 = 0
        private var count = 0
        private var piece = [Float](repeating: 0, count: step)

        mutating func take(_ samples: UnsafeBufferPointer<Int16>) {
            var at = 0
            while at < samples.count {
                let length = min(step - count, samples.count - at)
                vDSP_vflt16(samples.baseAddress! + at, 1, &piece, 1, vDSP_Length(length))
                var peak: Float = 0
                vDSP_maxmgv(piece, 1, &peak, vDSP_Length(length))
                loudest = max(loudest, UInt16(peak))
                (at, count) = (at + length, count + length)
                if count == step { end() }
            }
        }

        private mutating func end() {
            peaks.append(loudest)
            (loudest, count) = (0, 0)
        }

        /// With the last piece, which may be short.
        var whole: [UInt16] { count > 0 ? peaks + [loudest] : peaks }
    }

    /// Whether the reading is still wanted, for the thread it is made on.
    private final class Wanted: @unchecked Sendable {
        /// Guards `isCancelled`.
        private let lock = NSLock()
        private var isCancelled = false
        var isSo: Bool { lock.withLock { !isCancelled } }
        func no() { lock.withLock { isCancelled = true } }
    }
}
