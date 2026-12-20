// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - Who is on the call

/// A process that records or plays, as Core Audio lists it, reduced to what a call asks of it.
/// Built by `AudioProcesses` (app target), which leaves this app's own out; the tests build it by hand.
public struct AudioProcess: Equatable, Sendable {
    public var pid: Int32
    /// Where the app is that it runs from, as a path: a browser plays and records in a helper deep
    /// inside its own bundle. Nil for a service of the system's, which is how Safari and FaceTime
    /// do it; only a private call says for whom.
    public var app: String?
    public var isRecording: Bool
    public var isPlaying: Bool
    /// The devices it records from, by UID.
    public var microphones: [String]

    public init(pid: Int32, app: String?, isRecording: Bool, isPlaying: Bool, microphones: [String] = []) {
        (self.pid, self.app, self.isRecording, self.isPlaying, self.microphones) = (pid, app, isRecording, isPlaying, microphones)
    }
}

/// What the processes say of the call that is being recorded. The app that holds it is told by what
/// it does and by no list of names: it records and plays at once, by itself or with a helper. What
/// only records may be a dictation tool, which holds a microphone all day, or a voice note.
public enum CallApps {
    /// The processes that record for a call.
    private static func recorders(_ processes: [AudioProcess]) -> [AudioProcess] {
        processes.filter { one in
            one.isRecording && (one.isPlaying || processes.contains { $0.isPlaying && $0.app != nil && $0.app == one.app })
        }
    }

    /// The outermost app a program runs from, or nil when it is in none.
    public static func app(ofProgram path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.firstIndex { $0.hasSuffix(".app") }.map { parts[...$0].joined(separator: "/") }
    }

    /// What a call is called: the app's name when exactly one is on a call, and *Call* when none or
    /// several are, or the one is a service of the system's. It stands in the strip, in the list, and
    /// in the note's `app` and file name. The name is the app's as it is installed, "zoom.us" from
    /// `zoom.us.app`, which its icon is found by too (`AppIcons`).
    public static func name(_ processes: [AudioProcess]) -> String {
        let apps = Set(recorders(processes).map(\.app))
        guard apps.count == 1, case let app?? = apps.first else { return localized("Call") }
        return ((app as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// The microphone a call is recorded from, by its UID: the one the call app records from
    /// (decision 21), since that is where the user's voice is. Nil when no process names one, and
    /// dictation's choice is taken. `connected` are the devices this app can open: a call app may
    /// name one that it made for itself alone.
    ///
    /// Once one is `open` only a call app moves the recording to another, or its going away: a call
    /// app that lets go of the microphone may be muted, and following every dictation tool that
    /// opens one for a sentence would cut the track each time.
    public static func microphone(_ processes: [AudioProcess], connected: Set<String>, open: String?) -> String? {
        func named(by processes: [AudioProcess]) -> [String] { processes.flatMap(\.microphones).filter(connected.contains) }
        let calls = named(by: recorders(processes))
        if let open, connected.contains(open), calls.isEmpty || calls.contains(open) { return open }
        // Nobody may be playing yet to whoever joined first. A service is no such sign: the one that
        // listens for "Siri" does so all day.
        return calls.first ?? named(by: processes.filter { $0.isRecording && $0.app != nil }).first
    }
}
