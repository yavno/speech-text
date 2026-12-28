// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Tells that the call being recorded is over, by the app that holds it: it neither records nor plays
/// any more. It is asked about and not assumed (decision 19): the strip counts down, and whatever shows
/// the call going on calls that off, as does its user.
///
/// The app is whichever was on a call, by what it does and by no list (`CallApps`), for as long as
/// `settled`: a tool that plays a sound as it records a sentence is on none. With no such app in the first
/// `joining`, as when a video or a room is recorded, nothing is ever asked: a short call later on is not
/// what is being recorded. All times are seconds on `CallClock.hostTime`, and every
/// number here is a starting point but where it says otherwise.
public struct CallEndWatch: Sendable {
    public enum Verdict: Equatable, Sendable {
        case goesOn
        /// It seems to be over, and the recording stops in so many seconds.
        case asks(TimeInterval)
        /// Nobody said otherwise.
        case over
    }

    static let settled: TimeInterval = 10
    static let joining: TimeInterval = 300
    /// How long the app has to be silent and deaf before it is asked: longer than the 3 s for which a
    /// call app was once seen to let go of the microphone in the middle of a call (another project's).
    static let grace: TimeInterval = 8
    static let countdown: TimeInterval = 30
    /// How long after it lets go of the microphone an app may go on playing and have hung up as it did. A
    /// call in Slack ended with its sound going on for 8.1 s (2026-12-28). Past this it was muted, and the
    /// call ended with the sound. What the app plays by itself after a silence is the call only once it has
    /// played for longer than this: a message that comes after the hang-up rings too.
    static let farewell: TimeInterval = 15

    /// The apps that record and play, and since when; a service of the system's by its process.
    private var candidates: [String: TimeInterval] = [:]
    private var onCall: Set<String> = []
    private var listened: TimeInterval = 0
    private var played: TimeInterval = 0
    private var askedAt: TimeInterval?
    private var began: TimeInterval?
    /// Since when the app plays without a break, and whether that is the call.
    private var playing: (since: TimeInterval, isCall: Bool)?

    public init() {}

    /// When the call ended, as far as the app shows; nil while it goes on.
    public var endedAt: TimeInterval? {
        askedAt == nil ? nil : played - listened <= Self.farewell ? listened : played
    }

    /// Looks at what records and plays now.
    public mutating func look(_ processes: [AudioProcess], at now: TimeInterval) {
        let calling = Set(CallApps.recorders(processes).map(Self.key))
        candidates = candidates.filter { calling.contains($0.key) }
        for app in calling where candidates[app] == nil { candidates[app] = now }
        let begins = began ?? now
        began = begins
        onCall.formUnion(candidates.filter { now - $0.value >= Self.settled && (!onCall.isEmpty || $0.value - begins <= Self.joining) }.keys)

        let held = processes.filter { onCall.contains(Self.key($0)) }
        let records = held.contains(where: \.isRecording)
        if records { listened = now }
        if held.contains(where: \.isPlaying) {
            let since = playing?.since ?? now
            playing = (since, playing?.isCall == true || records || now - since > Self.farewell)
        } else {
            playing = nil
        }
        if playing?.isCall == true { played = now }
        guard !onCall.isEmpty, !records, playing?.isCall != true else {
            askedAt = nil
            return
        }
        if askedAt == nil, now - max(listened, played) >= Self.grace { askedAt = now }
    }

    public func verdict(at now: TimeInterval) -> Verdict {
        guard let askedAt else { return .goesOn }
        let left = askedAt + Self.countdown - now
        return left > 0 ? .asks(left) : .over
    }

    /// Its user goes on recording: nothing is asked again until an app is on a call again.
    public mutating func keep() { self = CallEndWatch() }

    private static func key(_ process: AudioProcess) -> String { process.app ?? "process \(process.pid)" }
}
