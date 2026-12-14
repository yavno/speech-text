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
/// The host time on a buffer is the system's one monotonic clock, the same for both tracks,
/// and is trusted (docs/decisions.md › One timeline, by a clock held inside real time). What
/// cannot be true is ruled out by the present moment, which the caller always knows:
/// - A time is read as given between the start and `now` plus `lead`, and brought to the
///   nearer of the two outside it. Nothing else is ever done to a time.
/// - While recording, no frame is dropped or trimmed for its time: a buffer stamped behind
///   its track's end is written straight on, whole, and one stamped ahead of it by more than
///   `tolerance` has the gap written as silence first. So no silence carries a track past
///   real time.
/// - A pause is cut out of both tracks by host time: a buffer wholly inside one is left out,
///   and one across its edge keeps its frames on the recorded side.
public struct CallTimeline: Equatable, Sendable {
    /// How far, in samples, a buffer may land from where its track ends and still be written
    /// straight after it. A buffer's host time rounds to a sample, and a device's clock
    /// wanders from the host's; without this every buffer would bring a click of silence. 10 ms,
    /// half of a 20 ms buffer, is a first guess until stage 0 measures a real tap's buffers and
    /// the drift between the tap and the microphone.
    static let tolerance = CallJournal.sampleRate / 100

    /// How far, in seconds, a buffer's time may lie ahead of the present: an output device
    /// stamps a buffer with when it will be heard, ahead of now by its latency. Half a second
    /// is a starting point, not a measurement: stage 0 measures how far ahead real taps stamp,
    /// through Bluetooth too, and this has to stay above that — or every buffer of the call
    /// track is brought back to it — and as small as it can, since a stamp wrongly ahead costs
    /// up to this much silence.
    static let lead: TimeInterval = 0.5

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

    /// A host time as the timeline reads it, `now` being the present: as given between the
    /// start and `now` plus `lead`, and brought to the nearer of the two outside it. A time
    /// that is no number is the present.
    private func reading(_ hostTime: TimeInterval, now: TimeInterval) -> TimeInterval {
        let latest = max(start, now.isFinite ? now + Self.lead : start)
        return hostTime.isNaN ? min(max(now, start), latest) : min(max(hostTime, start), latest)
    }

    /// Where a host time falls in the recording, in samples, read as a buffer's time is — a
    /// mark's place: the time since the start less every pause, a time inside a pause where
    /// it began.
    public func frame(at hostTime: TimeInterval, now: TimeInterval) -> Int {
        Self.frames(recordedSeconds(upTo: reading(hostTime, now: now)))
    }

    /// Seconds as samples, held to `farthest` either way.
    private static func frames(_ seconds: TimeInterval) -> Int {
        guard seconds.isFinite else { return 0 }
        return Int((min(max(seconds, -farthest), farthest) * Double(CallJournal.sampleRate)).rounded())
    }

    /// Where a host time falls in the recording, in seconds — a mark's place.
    public func time(at hostTime: TimeInterval, now: TimeInterval) -> TimeInterval {
        Self.time(ofFrame: frame(at: hostTime, now: now))
    }

    /// A sample's place in the recording, in seconds — a line's time, from where its
    /// utterance begins in its track.
    public static func time(ofFrame frame: Int) -> TimeInterval {
        Double(frame) / Double(CallJournal.sampleRate)
    }

    /// From this host time on, nothing is recorded until `resume(at:)`: a buffer stamped before
    /// it, still on its way, is written up to it. A second pause, or one after the end, changes
    /// nothing; one stamped before the last resume, or before the start, begins there.
    public mutating func pause(at hostTime: TimeInterval) {
        guard pausedAt == nil, endedAt == nil, hostTime.isFinite else { return }
        pausedAt = max(hostTime, pauses.last?.to ?? start)
    }

    /// Recording goes on from this host time: a buffer stamped before it, inside the pause, is
    /// left out up to it. A resume without a pause changes nothing; one stamped before its
    /// pause ends it where it began.
    public mutating func resume(at hostTime: TimeInterval) {
        guard let from = pausedAt, hostTime.isFinite else { return }
        pauses.append(Pause(from: from, to: max(hostTime, from)))
        pausedAt = nil
    }

    /// What to write to `track`'s file for a buffer of `frameCount` samples whose first one
    /// was captured at `hostTime`, handed over at `now`: its frames in recorded time, in order,
    /// and silence before them when it is ahead of its track. A buffer with no time at all is
    /// written straight on, with no silence, unless the recording is paused.
    public mutating func place(_ track: CallTrack, hostTime: TimeInterval, frameCount: Int, now: TimeInterval) -> [TimelineWrite] {
        guard frameCount > 0, endedAt == nil else { return [] }
        let end = written[track] ?? 0
        guard !hostTime.isNaN else {
            guard pausedAt == nil else { return [] }
            written[track] = end + frameCount
            return [.frames(0..<frameCount)]
        }
        let at = reading(hostTime, now: now)
        let rate = Double(CallJournal.sampleRate)
        var pieces: [(frames: Range<Int>, position: Int)] = []
        for span in recordedSpans() {
            let from = max(span.from, at), to = min(span.to, at + Double(frameCount) / rate)
            guard to > from else { continue }
            let frames = Self.frames(from - at)..<min(frameCount, Self.frames(to - at))
            if !frames.isEmpty { pieces.append((frames, Self.frames(span.elapsed + (from - span.from)))) }
        }
        guard let first = pieces.first else { return [] }
        var writes: [TimelineWrite] = []
        if first.position > end + Self.tolerance { writes.append(.silence(first.position - end)) }
        for piece in pieces { Self.add(.frames(piece.frames), to: &writes) }
        written[track] = end + writes.reduce(0) { total, write in
            switch write {
            case .silence(let count): total + count
            case .frames(let range): total + range.count
            }
        }
        return writes
    }

    /// Ends the recording at `hostTime`, read as a buffer's time is — or where a pause under
    /// way began. Returns the silence each track is owed so that both end at once: at the
    /// end's place, or where the longer one already ends.
    public mutating func end(at hostTime: TimeInterval, now: TimeInterval) -> [CallTrack: Int] {
        guard endedAt == nil else { return [:] }
        endedAt = pausedAt ?? max(reading(hostTime, now: now), pauses.last?.to ?? start)
        let last = max(Self.frames(recordedSeconds(upTo: endedAt!)), written.values.max() ?? 0)
        var owed: [CallTrack: Int] = [:]
        for track in CallTrack.allCases {
            owed[track] = last - (written[track] ?? 0)
            written[track] = last
        }
        return owed
    }

    /// The stretches of host time that are recorded, each with the recording's seconds before it.
    private func recordedSpans() -> [(from: TimeInterval, to: TimeInterval, elapsed: TimeInterval)] {
        var spans: [(from: TimeInterval, to: TimeInterval, elapsed: TimeInterval)] = []
        var from = start
        var elapsed: TimeInterval = 0
        for pause in pauses {
            spans.append((from, pause.from, elapsed))
            elapsed += pause.from - from
            from = pause.to
        }
        spans.append((from, pausedAt ?? endedAt ?? .infinity, elapsed))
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
