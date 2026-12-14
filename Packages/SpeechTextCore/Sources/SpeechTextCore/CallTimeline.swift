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
/// - A host time less `offset` is a moment on the recording's clock, shared by both tracks;
///   its place is that moment's distance from the start, less every pause.
/// - A buffer whose place lies within `vouched` of where either track has reached is believed:
///   within `tolerance` of its own track's end, or behind it, it goes straight on, whole;
///   further ahead, the gap goes in as silence first. Its frames before the start or inside a
///   pause are left out, and one across such an edge keeps its frames on the recorded side.
/// - A buffer whose place lies further than `vouched` from both tracks, ahead or behind, is
///   not believed: while the recording runs it goes straight on at its own track's end and
///   `offset` moves so that its time reads as that place — or, when its track is more than
///   `vouched` behind the other, in a quiet, as where the other has reached; while it is
///   paused it is left out. No frame is dropped for a time that is not believed, and no
///   silence is written for one.
/// - So no silence carries a track more than `vouched` past where either track had reached,
///   and `end(at:)` gives both tracks one length.
public struct CallTimeline: Equatable, Sendable {
    /// How far, in samples, a buffer may land from where its track ends and still be written
    /// straight after it. A buffer's host time rounds to a sample, and a device's clock
    /// wanders from the host's; without this every buffer would bring a click of silence. 10 ms,
    /// half of a 20 ms buffer, is a first guess until stage 0 measures a real tap's buffers and
    /// the drift between the tap and the microphone.
    static let tolerance = CallJournal.sampleRate / 100

    /// How far, in seconds, a buffer's place may lie from where either track has reached and
    /// still be believed. Past it a time is a clock that stalled or jumped, and the recording's
    /// clock is moved to it instead. 10 s leaves room for a capture the spec rebuilds after a
    /// 3 s stall, expected back well within it, so a stall of both tracks that recovers keeps
    /// its silence. A first guess: stage 0 logs every buffer's host time on both tracks,
    /// through device changes and restarts, and that log sets it.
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
    /// How far, in seconds, the host clock is ahead of the recording's: 0 until a buffer's
    /// time is not believed, then whatever makes that time read as where its buffer went. Not
    /// when its track is more than the bound behind the other, in a quiet: that end is where
    /// the quiet began, and a clock moved there would read every good time of the other track
    /// within the bound of it, so it would never come back and the quiet would never be
    /// filled. Then its time reads as where the other track has reached.
    private(set) var offset: TimeInterval = 0
    /// The pauses, the pause under way and the end, on the recording's clock.
    private var pauses: [Pause] = []
    private var pausedAt: TimeInterval?
    private var endedAt: TimeInterval?
    /// How many samples each track's file holds.
    public private(set) var written: [CallTrack: Int] = [:]

    public init(start: TimeInterval) {
        self.start = start
    }

    public var isPaused: Bool { pausedAt != nil }

    /// The recording's position at a host time, in samples — where a mark placed then is in
    /// the audio.
    public func frame(at hostTime: TimeInterval) -> Int {
        max(0, place(at: hostTime))
    }

    /// A host time's place, through `offset`: the time since the start less every pause, a
    /// time inside a pause where it began, and one before the start counted back from it, so
    /// below zero.
    func place(at hostTime: TimeInterval) -> Int {
        guard hostTime.isFinite else { return 0 }
        return place(ofClock: clock(hostTime))
    }

    /// A host time on the recording's clock, held where seconds still count to a sample.
    private func clock(_ hostTime: TimeInterval) -> TimeInterval {
        Self.held(hostTime, around: start) - offset
    }

    private static func held(_ time: TimeInterval, around start: TimeInterval) -> TimeInterval {
        min(max(time, start - farthest), start + farthest)
    }

    private func place(ofClock time: TimeInterval) -> Int {
        Self.frames(time < start ? time - start : recordedSeconds(upTo: time))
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

    /// From this moment buffers are left out: one stamped before it, still on its way, is
    /// written up to it, and one whose time is not believed is left out until `resume(at:)`.
    public mutating func pause(at hostTime: TimeInterval) {
        guard pausedAt == nil, endedAt == nil, hostTime.isFinite else { return }
        pausedAt = max(clock(hostTime), pauses.last?.to ?? start)
    }

    /// From this moment buffers are written again: one stamped before it, inside the pause, is
    /// left out up to it, and one whose time is not believed is written.
    public mutating func resume(at hostTime: TimeInterval) {
        guard let from = pausedAt, hostTime.isFinite else { return }
        pauses.append(Pause(from: from, to: max(clock(hostTime), from)))
        pausedAt = nil
    }

    /// What to write to `track`'s file for a buffer of `frameCount` samples whose first one
    /// was captured at `hostTime`: its frames, in order, and silence before them when its time
    /// is believed and ahead of its track.
    public mutating func place(_ track: CallTrack, hostTime: TimeInterval, frameCount: Int) -> [TimelineWrite] {
        guard frameCount > 0, endedAt == nil else { return [] }
        let end = written[track] ?? 0
        let bound = Self.frames(Self.vouched)
        // A time that is no number, or infinite, is no time: never believed, never moving the clock.
        let at = hostTime.isFinite ? clock(hostTime) : .nan
        let place = at.isFinite ? place(ofClock: at) : 0
        guard at.isFinite, CallTrack.allCases.contains(where: { abs(place - (written[$0] ?? 0)) <= bound }) else {
            // Not believed: written where its track ends while the recording runs, and the
            // recording's clock moved so that this time reads as that place, or as where the
            // other track has reached when this one is in a quiet.
            guard pausedAt == nil else { return [] }
            if at.isFinite {
                let reached = CallTrack.allCases.map { written[$0] ?? 0 }.max() ?? 0
                offset = Self.held(hostTime, around: start) - clockTime(ofFrame: reached - end > bound ? reached : end)
            }
            written[track] = end + frameCount
            return [.frames(0..<frameCount)]
        }
        let rate = Double(CallJournal.sampleRate)
        var pieces: [(frames: Range<Int>, position: Int)] = []
        for span in recordedSpans() {
            let from = max(span.from, at), to = min(span.to, at + Double(frameCount) / rate)
            guard to > from else { continue }
            let frames = Self.frames(from - at)..<min(frameCount, Self.frames(to - at))
            if !frames.isEmpty { pieces.append((frames, Self.frames(span.offset + (from - span.from)))) }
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

    /// Ends the recording. Returns the silence each track is owed so that both end at once:
    /// at the end's place, or where the longer one already ends. An end further than
    /// `vouched` past where either track reached is not believed: they end there.
    public mutating func end(at hostTime: TimeInterval) -> [CallTrack: Int] {
        guard endedAt == nil else { return [:] }
        endedAt = max(pausedAt ?? (hostTime.isFinite ? clock(hostTime) : start), start)
        let reached = written.values.max() ?? 0, at = place(ofClock: endedAt!)
        let last = at > reached + Self.frames(Self.vouched) ? reached : max(at, reached)
        var owed: [CallTrack: Int] = [:]
        for track in CallTrack.allCases {
            owed[track] = last - (written[track] ?? 0)
            written[track] = last
        }
        return owed
    }

    /// The stretches of the recording's clock that are recorded, each with the recording's
    /// seconds before it.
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

    private func recordedSeconds(upTo time: TimeInterval) -> TimeInterval {
        recordedSpans().reduce(0) { total, span in total + max(0, min(span.to, time) - span.from) }
    }

    /// The latest moment on the recording's clock whose place is `frame`: past a pause that
    /// ends there, since the recording goes on from its end. A span is judged by the sample
    /// its end rounds to, as a place is.
    private func clockTime(ofFrame frame: Int) -> TimeInterval {
        let seconds = Self.time(ofFrame: frame)
        let spans = recordedSpans()
        for (index, span) in spans.enumerated()
        where index == spans.count - 1 || frame < Self.frames(span.offset + (span.to - span.from)) {
            return span.from + max(0, seconds - span.offset)
        }
        return start + seconds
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
