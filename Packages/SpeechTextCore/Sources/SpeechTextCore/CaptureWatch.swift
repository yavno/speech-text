// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - Silence is not success

/// Judges one of a call's captures by what it hands over: when its device is to be opened again,
/// and whether the user has to be told that the track is not heard
/// (docs/specs/2026-11-25-notetaker.md › Capture, *Silence is not success* and *Rebuilt, not
/// trusted*).
///
/// The call's sound is the hard half. A tap without its permission, one that has died and a call
/// in which nobody speaks may all give exact zeros, and nothing Core Audio says tells them apart.
/// So zeros count only while some other process says that it plays; then the tap is opened again,
/// which mends a dead one, less and less often; and the user is told, in words that hold for each of
/// the three. Once the call was heard its zeros are a person who talks for minutes while the others
/// listen, far more often than a dead tap, so they are given longer than buffers that stop coming.
/// A microphone has sound to give for as long as it runs, its own noise or a mute's zeros, so for it
/// only buffers that stop coming count.
///
/// All times are seconds on `CallClock.hostTime`, and every number here is a starting point that no
/// call was measured for: the 3 s and the doubling are the spec's and another recorder's.
public struct CaptureWatch: Equatable, Sendable {
    /// Why a device is opened again.
    public enum Cause: Equatable, Sendable {
        /// What it stood on has changed: the output, the format, the microphone, `coreaudiod`.
        case changed
        /// It could not be opened the last time.
        case failed
        case noBuffers
        case zeros
    }

    /// How long a capture that was heard may go without buffers before it is taken for a stall.
    static let stall: TimeInterval = 3
    /// How long the zeros of a call that was heard may last before the tap is tried all the same.
    /// What a dead tap costs, against a gap in the track for every pause in the talk.
    static let lull: TimeInterval = 30
    /// The same for the call's sound before any was heard, and how long a track is unheard before
    /// the user is told. Longer, since a call begins with its people joining, and since macOS may
    /// just be asking for the permission: opening the tap again would put its question a second time.
    static let patience: TimeInterval = 10
    /// How long a call that was heard may give zeros before the user is told, and the longest wait
    /// between two tries at it meanwhile: people listen, read and think in silence.
    static let quiet: TimeInterval = 300
    /// The least time between two openings, whatever asks for them. Changes that follow on each other
    /// wait longer each time, until an opening has stood for `patience`: a headset that will not
    /// settle, or one whose opening is itself the next change, would else cut the track every second.
    static let apart: TimeInterval = 1
    /// The wait for the next opening doubles each time one brought nothing, and no further than
    /// this: so late is sound heard after its permission was given.
    static let longestWait: TimeInterval = 30

    private let track: CallTrack
    private var isOpen = false
    private var openedAt: TimeInterval
    private var isChanged = false
    private(set) var hasBeenHeard = false
    /// Since the last look.
    private var isHeard = false
    private var gaveBuffers = false
    /// When nothing was heard any more that should have been, as of the first look that saw it.
    private var silentSince: TimeInterval?
    /// The same of buffers, zeros or not.
    private var emptySince: TimeInterval?
    private var stallWait: TimeInterval
    private var lullWait = Self.lull
    private var retryWait = Self.apart
    private var changeWait = Self.apart

    /// Whether to tell the user that this track is not heard. Once told, it stands until it is.
    public private(set) var isUnheard = false

    public init(_ track: CallTrack, at now: TimeInterval) {
        (self.track, openedAt) = (track, now)
        stallWait = track == .call ? Self.patience : Self.stall
    }

    /// Whether `due` needs to know if anything plays, which takes a question to every process that
    /// has to do with sound: only where there is silence to explain.
    public var asksWhoPlays: Bool { track == .call && isOpen && !isHeard }

    // MARK: What happens

    /// The device runs.
    public mutating func opened(at now: TimeInterval) { (isOpen, openedAt, isChanged, retryWait) = (true, now, false, Self.apart) }

    public mutating func failed(at now: TimeInterval) { (isOpen, openedAt, isChanged) = (false, now, false) }

    public mutating func changed() { isChanged = true }

    /// Buffers came. `hasSound` is false when every sample was an exact zero.
    public mutating func took(hasSound: Bool) {
        gaveBuffers = true
        guard hasSound || track == .microphone else { return }
        (isHeard, hasBeenHeard, isUnheard, stallWait, lullWait) = (true, true, false, Self.stall, Self.lull)
    }

    // MARK: What to do

    /// Why the device is to be opened again now, or nil. Asked about once a second, and as soon as
    /// something has changed. `isPlaying` is whether a process other than this app says it plays.
    public mutating func due(at now: TimeInterval, isPlaying: Bool) -> Cause? {
        // A device that could not be opened is heard by nobody, whatever plays.
        let isSilent = !isHeard && (isPlaying || track == .microphone || !isOpen)
        silentSince = isSilent ? silentSince ?? now : nil
        emptySince = isSilent && !gaveBuffers ? emptySince ?? now : nil
        (isHeard, gaveBuffers) = (false, false)
        if let emptySince, now - emptySince >= Self.patience { isUnheard = true }
        if let silentSince, now - silentSince >= (hasBeenHeard ? Self.quiet : Self.patience) { isUnheard = true }

        if isChanged {
            guard now - openedAt >= changeWait else { return nil }
            changeWait = min(changeWait * 2, Self.longestWait)
            return .changed
        }
        if now - openedAt >= Self.patience { changeWait = Self.apart }
        guard isOpen else {
            guard now - openedAt >= retryWait else { return nil }
            retryWait = min(retryWait * 2, Self.longestWait)
            return .failed
        }
        if let emptySince, now - max(emptySince, openedAt) >= stallWait {
            stallWait = min(stallWait * 2, Self.longestWait)
            return .noBuffers
        }
        guard let silentSince, now - max(silentSince, openedAt) >= (hasBeenHeard ? lullWait : stallWait) else { return nil }
        if hasBeenHeard {
            lullWait = min(lullWait * 2, Self.quiet)
        } else {
            stallWait = min(stallWait * 2, Self.longestWait)
        }
        return .zeros
    }
}
