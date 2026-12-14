// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - One timeline for two tracks

/// What to append to a track's file for one buffer: so many samples of silence, or a run of
/// the buffer's own frames.
public enum TimelineWrite: Equatable, Sendable {
    case silence(Int)
    case frames(Range<Int>)
}

/// Places the buffers of a call's two tracks on one 16 kHz timeline by the host time of each,
/// so that a sample's place in its track's file is its moment in the call, on both tracks
/// alike (docs/specs/2026-11-25-notetaker.md › Capture › One timeline). The buffers come at
/// 16 kHz already: a device's own rate is converted by the capture before they reach this.
///
/// The contract, until stage 0 has measured what a real tap delivers (docs/decisions.md ›
/// One timeline, and a clock it does not take on its word):
/// - No frame is dropped for its time. Every frame handed in for a moment being recorded is
///   written, in order, on its track; a buffer stamped behind where its track has reached
///   goes straight on.
/// - A buffer stamped further ahead of its own track than `tolerance` gets the gap as silence
///   only when its time lies within `vouched` of where either track has reached: the other
///   track, still running, vouches for the clock. Otherwise it goes straight on. Nothing is
///   remembered from one buffer to the next.
/// - A track that ran ahead mends itself: its next real gap is measured from where it is, and
///   comes out shorter by what it overshot.
/// - Nothing before the start and nothing in a pause is written: a buffer wholly there is left
///   out, and one across the edge keeps only its frames on the recorded side.
/// - No silence, in `place` or at `end(at:)`, carries a track more than `vouched` past where
///   either track had reached.
public struct CallTimeline: Equatable, Sendable {
    /// How far, in samples, a buffer may land from where its track ends and still be written
    /// straight after it. A buffer's host time rounds to a sample, and a device's clock
    /// wanders from the host's; without this every buffer would bring a click of silence. 10 ms,
    /// half of a 20 ms buffer, is a first guess until stage 0 measures a real tap's buffers and
    /// the drift between the tap and the microphone.
    static let tolerance = CallJournal.sampleRate / 100

    /// How far, in seconds, a buffer's time may lie past where either track has reached and
    /// still be believed, its gap written as silence. Past it a time is a clock read wrong, and
    /// the buffer goes straight on. 10 s leaves room for a capture the spec rebuilds after a 3 s
    /// stall, expected back well within it, so a stall of both tracks that recovers keeps its
    /// silence. A first guess: stage 0 logs every buffer's host time on both tracks, through
    /// device changes and restarts, and that log sets it.
    static let vouched: TimeInterval = 10

    /// The furthest a time is counted in samples, so that no host time, however wrong, traps
    /// on the way: 68 years.
    private static let farthest = Double(Int32.max)

    private struct Pause: Equatable, Sendable {
        var from: TimeInterval
        var to: TimeInterval
    }

    /// The host time the recording began at, in seconds.
    public let start: TimeInterval
    private var pauses: [Pause] = []
    private var pausedAt: TimeInterval?
    private var endedAt: TimeInterval?
    /// How many samples each track's file holds.
    public private(set) var written: [CallTrack: Int] = [:]

    public init(start: TimeInterval) {
        self.start = start
    }

    public var isPaused: Bool { pausedAt != nil }

    /// The recording's position at a host time, in samples: the time since the start, less
    /// every pause.
    public func frame(at hostTime: TimeInterval) -> Int {
        Self.frames(recordedSeconds(upTo: hostTime))
    }

    /// Seconds as samples, held to `farthest` either way; nothing for a time that is no number.
    private static func frames(_ seconds: TimeInterval) -> Int {
        guard seconds.isFinite else { return 0 }
        return Int((min(max(seconds, -farthest), farthest) * Double(CallJournal.sampleRate)).rounded())
    }

    /// Where a host time falls in the recording, in seconds — a mark's place.
    public func time(at hostTime: TimeInterval) -> TimeInterval {
        Self.time(ofFrame: frame(at: hostTime))
    }

    /// A sample's place in the recording, in seconds — a line's time, from where its
    /// utterance begins in its track.
    public static func time(ofFrame frame: Int) -> TimeInterval {
        Double(frame) / Double(CallJournal.sampleRate)
    }

    public mutating func pause(at hostTime: TimeInterval) {
        guard pausedAt == nil, endedAt == nil, hostTime.isFinite else { return }
        pausedAt = max(hostTime, pauses.last?.to ?? start)
    }

    public mutating func resume(at hostTime: TimeInterval) {
        guard let from = pausedAt, hostTime.isFinite else { return }
        pauses.append(Pause(from: from, to: max(hostTime, from)))
        pausedAt = nil
    }

    /// What to write to `track`'s file for a buffer of `frameCount` samples whose first one
    /// was captured at `hostTime`: its recorded frames, in order, and silence before them when
    /// the gap is vouched for.
    public mutating func place(_ track: CallTrack, hostTime: TimeInterval, frameCount: Int) -> [TimelineWrite] {
        guard frameCount > 0, hostTime.isFinite, endedAt == nil else { return [] }
        let rate = Double(CallJournal.sampleRate)
        // A time past any clock is held where seconds still count to a sample.
        let hostTime = min(max(hostTime, start - Self.farthest), start + Self.farthest)
        var pieces: [(frames: Range<Int>, position: Int)] = []
        for span in recordedSpans() {
            let from = max(span.from, hostTime), to = min(span.to, hostTime + Double(frameCount) / rate)
            guard to > from else { continue }
            let frames = Self.frames(from - hostTime)..<min(frameCount, Self.frames(to - hostTime))
            if !frames.isEmpty { pieces.append((frames, Self.frames(span.offset + (from - span.from)))) }
        }
        guard let first = pieces.first else { return [] }
        let end = written[track] ?? 0
        let reached = written.values.max() ?? 0
        var writes: [TimelineWrite] = []
        if first.position > end + Self.tolerance, first.position <= reached + Self.frames(Self.vouched) {
            writes.append(.silence(first.position - end))
        }
        for piece in pieces { Self.add(.frames(piece.frames), to: &writes) }
        written[track] = end + writes.reduce(0) { total, write in
            switch write {
            case .silence(let count): total + count
            case .frames(let range): total + range.count
            }
        }
        return writes
    }

    /// Ends the recording. Returns the silence each track is owed so that both end at once:
    /// at the end's place, or where the longer one already ends. An end further than
    /// `vouched` past where either track reached is not believed: they end there.
    public mutating func end(at hostTime: TimeInterval) -> [CallTrack: Int] {
        guard endedAt == nil else { return [:] }
        endedAt = max(pausedAt ?? (hostTime.isFinite ? hostTime : start), start)
        let reached = written.values.max() ?? 0, at = frame(at: endedAt!)
        let last = at > reached + Self.frames(Self.vouched) ? reached : max(at, reached)
        var owed: [CallTrack: Int] = [:]
        for track in CallTrack.allCases {
            owed[track] = last - (written[track] ?? 0)
            written[track] = last
        }
        return owed
    }

    /// The stretches of host time that are recorded, each with the recording's seconds before it.
    private func recordedSpans() -> [(from: TimeInterval, to: TimeInterval, offset: TimeInterval)] {
        var spans: [(from: TimeInterval, to: TimeInterval, offset: TimeInterval)] = []
        var from = start
        var offset: TimeInterval = 0
        for pause in pauses {
            spans.append((from, pause.from, offset))
            offset += pause.from - from
            from = pause.to
        }
        spans.append((from, pausedAt ?? endedAt ?? .infinity, offset))
        return spans.filter { $0.to > $0.from }
    }

    private func recordedSeconds(upTo hostTime: TimeInterval) -> TimeInterval {
        recordedSpans().reduce(0) { total, span in total + max(0, min(span.to, hostTime) - span.from) }
    }

    private static func add(_ write: TimelineWrite, to writes: inout [TimelineWrite]) {
        switch (writes.last, write) {
        case (.silence(let a)?, .silence(let b)):
            writes[writes.count - 1] = .silence(a + b)
        case (.frames(let a)?, .frames(let b)) where a.upperBound == b.lowerBound:
            writes[writes.count - 1] = .frames(a.lowerBound..<b.upperBound)
        default:
            writes.append(write)
        }
    }
}

extension CallJournalWriter {
    /// Writes what the timeline placed for one buffer of `samples` to `track`.
    public func append(_ writes: [TimelineWrite], of samples: UnsafeBufferPointer<Int16>, to track: CallTrack) throws {
        for write in writes {
            switch write {
            case .silence(let count): try appendSilence(count, to: track)
            case .frames(let range): try append(UnsafeBufferPointer(rebasing: samples[range]), to: track)
            }
        }
    }
}
