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
/// alike (docs/specs/2026-11-25-notetaker.md › Capture › One timeline). A stretch with no
/// buffers — a call app that played nothing — is written as silence; a pause the user makes
/// is cut out of both tracks; a line's time is its place in the recording, so `[00:12:41]`
/// in the note is where to listen in the audio. The buffers come at 16 kHz already: a
/// device's own rate is converted by the capture before they reach this.
///
/// A track's file is only ever appended to. A buffer that lands earlier than where its track
/// ends — late, or overlapping the one before — loses the frames already covered; one that
/// lands later is preceded by silence.
public struct CallTimeline: Equatable, Sendable {
    /// How far, in samples, a buffer may land from where its track ends and still be written
    /// straight after it. A buffer's host time rounds to a sample, and a device's clock
    /// wanders from the host's; without this every buffer would bring a click of silence or
    /// lose a sample. Past it, the track is put back on the host's clock, which is what keeps
    /// two devices together over two hours. 10 ms, half the 20 ms buffer a tap delivers, is
    /// a first guess: the drift between the tap and the microphone is measured in stage 0.
    static let tolerance = CallJournal.sampleRate / 100

    /// How far past where either track has reached the end of the recording may fall and
    /// still be believed. The end's time is the app's own, read at the stop, but past every
    /// buffer it means both tracks delivered nothing for that long — no buffers at all, which
    /// is not a quiet call: the microphone delivers all the time, and the spec rebuilds a
    /// capture that stalls for 3 s. Ten minutes is the spec's backstop for a call with both
    /// tracks quiet, taken as a first guess for one with both tracks gone.
    static let latestEnd: TimeInterval = 10 * 60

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
    /// Where a track's next buffer would land if the jump its last buffer made were true.
    private var jumps: [CallTrack: Int] = [:]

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
    /// was captured at `hostTime`. A part that falls in a pause, before the start or after
    /// the end is left out.
    ///
    /// A buffer that lands further from where its track ends than `tolerance` has jumped, and
    /// a jump is not believed on its own word: the buffer is written straight on, and the jump
    /// is remembered. If the next buffer lands where the jump said it would, the jump was true
    /// — a stretch with no buffers, or one covered twice — and the next buffer is placed by it:
    /// the silence goes in before it, or what was covered is left out of it. If the next
    /// buffer carries on from where the track ends, the jump was a clock read wrong, and is
    /// forgotten. So one wrong time costs neither the audio after it nor the silence after it;
    /// a true gap puts its first buffer one buffer early, ahead of its silence.
    public mutating func place(_ track: CallTrack, hostTime: TimeInterval, frameCount: Int) -> [TimelineWrite] {
        guard frameCount > 0, hostTime.isFinite, endedAt == nil else { return [] }
        let rate = Double(CallJournal.sampleRate)
        var end = written[track] ?? 0
        let claimed = hostTime < start ? Self.frames(hostTime - start) : frame(at: hostTime)
        if abs(claimed - end) > Self.tolerance, jumps[track].map({ abs(claimed - $0) > Self.tolerance }) ?? true {
            guard pausedAt == nil else { return [] }
            jumps[track] = claimed + frameCount
            written[track] = end + frameCount
            return [.frames(0..<frameCount)]
        }
        jumps[track] = nil
        var writes: [TimelineWrite] = []
        for span in recordedSpans() {
            let from = max(span.from, hostTime), to = min(span.to, hostTime + Double(frameCount) / rate)
            guard to > from else { continue }
            var frames = Self.frames(from - hostTime)..<min(frameCount, Self.frames(to - hostTime))
            guard !frames.isEmpty else { continue }
            var position = Self.frames(span.offset + from - span.from)
            if abs(position - end) <= Self.tolerance { position = end }
            if position > end {
                Self.add(.silence(position - end), to: &writes)
            } else if position < end {
                frames = min(frames.upperBound, frames.lowerBound + end - position)..<frames.upperBound
                guard !frames.isEmpty else { continue }
            }
            Self.add(.frames(frames), to: &writes)
            end = max(position, end) + frames.count
        }
        written[track] = end
        return writes
    }

    /// Ends the recording. Returns the silence each track is owed so that both end at once:
    /// at the end's place, or where the longer one already ends. An end further than
    /// `latestEnd` past where either track reached is not believed: they end there.
    public mutating func end(at hostTime: TimeInterval) -> [CallTrack: Int] {
        guard endedAt == nil else { return [:] }
        endedAt = max(pausedAt ?? (hostTime.isFinite ? hostTime : start), start)
        let reached = written.values.max() ?? 0, at = frame(at: endedAt!)
        let last = at > reached + Self.frames(Self.latestEnd) ? reached : max(at, reached)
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
