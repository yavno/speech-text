// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// How long a recording is, as the menu and the banner both write it: 00:12:41.
public func recordedTime(_ seconds: TimeInterval) -> String {
    Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond(padHourToLength: 2)))
}

// MARK: - The banner

/// What is wrong with a call's lines, said while it is recorded.
public enum CallLinesTrouble: Equatable, Sendable {
    /// None will come: there is nothing to transcribe the call with.
    case noEngine(CallEngine.Lack)
    case late
    /// There is no network, and they wait for one.
    case offline
    /// The last lines could not be transcribed: the network is gone, the vendor refuses.
    case failing
}

/// What the notetaker's strip says about one call, from its first second to its closing line
/// (decision 34, docs/specs/2026-11-25-notetaker.md › Where it shows). The one state both skins
/// draw; they decide nothing.
public struct CallBanner: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case recording(TimeInterval)
        case paused(TimeInterval)
        /// The call seems to be over, and the recording stops in so many seconds.
        case ending(TimeInterval)
        /// The recording has ended, and its file and note are being made.
        case saving
        /// In the notes folder.
        case saved
        /// On this Mac, with no notes folder chosen yet.
        case asksForFolder
        /// On this Mac because the notes folder did not take the note: it is not there, or it is
        /// and refused.
        case keptHere(folderIsThere: Bool)
        /// On this Mac because the notes folder did not answer as the call began, and it is
        /// there now: nothing was written to it, so it refused nothing.
        case folderWasLate
        /// On this Mac while another note is being moved, and into the folder after it.
        case waitsToMove
        /// Still owed by its journal (`CallOutcome.State.unsaved`).
        case unsaved(CallTrouble)
    }

    public enum Button: String, CaseIterable, Sendable {
        case pause, resume, stop, keepRecording, open, chooseFolder, tryAgain, close, openSettings
    }

    /// How long a line that goes by itself stays. A first guess: long enough to read it and
    /// reach *Open*, and no measurement behind it.
    public static let closingSeconds: TimeInterval = 6

    public var state: State
    /// The call's title, or its app when no calendar named it.
    public var callName: String
    public var ending: CallEnding
    /// What the disk did not take while the recording was being ended by someone else's doing.
    public var lateTrouble: CallTrouble?
    public var note: URL?
    /// The tracks that could not be opened or give no sound, said only while a call is recorded.
    public var unheard: Set<CallTrack>
    /// Said while a call is recorded or paused.
    public var lines: CallLinesTrouble?
    /// Where what is said is sent (`CallSession.sent`), said while a call is recorded or paused.
    public var sent: String?

    public init(state: State, callName: String, ending: CallEnding = .asked, lateTrouble: CallTrouble? = nil, note: URL? = nil,
                unheard: Set<CallTrack> = [], lines: CallLinesTrouble? = nil, sent: String? = nil) {
        (self.state, self.callName, self.ending, self.lateTrouble, self.note) = (state, callName, ending, lateTrouble, note)
        (self.unheard, self.lines, self.sent) = (unheard, lines, sent)
    }

    /// A call whose note is not written yet. `isStopping` is a stop the user asked for that the
    /// session has not made yet: it waits for the captures and the disk, and the click has to
    /// show at once. `end` is what the call app says of the call. `unheard` is the session's `missing` with what `CallTrackCapture.isUnheard` says.
    public init(callName: String, phase: CallPhase, recorded: TimeInterval, isStopping: Bool, ending: CallEnding?, unheard: Set<CallTrack> = [],
                lines: CallLinesTrouble? = nil, sent: String? = nil, end: CallEndWatch.Verdict = .goesOn) {
        let state: State = switch phase {
        case _ where isStopping: .saving
        case .recording: .recording(recorded)
        case .paused: .paused(recorded)
        case .ended: .saving
        }
        // Asked over everything else: what is wrong with a call that has ended mends nothing.
        let left: TimeInterval? = switch end {
        case .goesOn: nil
        case .asks(let left): left
        case .over: 0
        }
        if let left, phase != .ended, !isStopping {
            self.init(state: .ending(left), callName: callName)
            return
        }
        self.init(state: state, callName: callName, ending: ending ?? .asked, unheard: unheard, lines: lines, sent: sent)
    }

    /// A call that has its outcome. `callFolder` is the notes folder it was started with, and
    /// `folder` the one chosen now: a call started without one asks where its note should go
    /// only while there still is none. `isMoving` is another note's move under way, which this
    /// one's waits for and its line does not.
    /// `folderWasLate` is a call that began without the folder chosen for it
    /// (`CallSession.beganWithoutItsFolder`).
    public init(callName: String, ending: CallEnding, outcome: CallOutcome, callFolder: URL?, folder: URL?, folderIsThere: Bool,
                folderWasLate: Bool = false, isMoving: Bool = false) {
        let state: State = switch outcome.state {
        case .unsaved(let trouble): .unsaved(trouble)
        // Nothing the app reads is left of it, which after a stop is a disk that lost the journal.
        case .leftAlone: .unsaved(.writeFailed)
        case _ where isMoving && outcome.goes(into: folder, chosenAtStart: callFolder): .waitsToMove
        case .final, .live:
            !outcome.waits ? .saved : callFolder == nil && folder == nil ? .asksForFolder
                : folderWasLate && folderIsThere ? .folderWasLate : .keptHere(folderIsThere: folderIsThere)
        }
        var lateTrouble = outcome.trouble
        if case .trouble = ending { lateTrouble = nil }
        self.init(state: state, callName: callName, ending: ending, lateTrouble: lateTrouble, note: outcome.note)
    }

    /// Whether the line goes after `closingSeconds`. One about something the user did does; one
    /// about something they did not, or that asks them something, stays until it is closed.
    public var goesByItself: Bool { state == .saved && (ending == .asked || ending == .callEnded) && lateTrouble == nil }

    public var buttons: [Button] {
        let open: [Button] = note == nil ? [] : [.open]
        return switch state {
        // The permission is the one thing about a silent call that the user can look at and mend.
        case .recording: unheard.contains(.call) ? [.openSettings, .pause, .stop] : [.pause, .stop]
        case .paused: [.resume, .stop]
        case .ending: [.keepRecording, .stop]
        case .saving: []
        case .saved: goesByItself ? open : open + [.close]
        case .asksForFolder: [.chooseFolder, .close]
        case .keptHere, .folderWasLate, .waitsToMove: open + [.close]
        case .unsaved: [.tryAgain, .close]
        }
    }

    // MARK: Words

    public var title: String {
        switch state {
        case .recording: localized("Taking notes · \(callName)")
        case .paused: localized("Paused · \(callName)")
        case .ending: localized("Call ended? · \(callName)")
        case .saving: localized("Saving notes…")
        case .saved: localized("Notes saved · \(callName)")
        case .asksForFolder: localized("Where should these notes go?")
        case .keptHere, .folderWasLate, .waitsToMove: localized("Notes saved on this Mac · \(callName)")
        case .unsaved: localized("Notes not saved yet · \(callName)")
        }
    }

    /// The recording's length, apart from the title: a long name is cut and the time never is.
    public var time: String? {
        switch state {
        case .recording(let seconds), .paused(let seconds): recordedTime(seconds)
        default: nil
        }
    }

    /// The second line: what ended the recording when the user did not, then what is wrong.
    public var detail: String? {
        var sentences: [String] = []
        switch (state, ending) {
        case (.recording, _), (.paused, _), (.ending, _), (_, .asked): break
        case (_, .callEnded): sentences.append(localized("The recording ended with the call."))
        case (_, .sleep): sentences.append(localized("The recording ended when your Mac went to sleep."))
        // Said once when the disk that ended the recording is what is in the way of saving it.
        case (.unsaved(let trouble), .trouble(let same)) where trouble == same: break
        case (_, .trouble(.diskFull)): sentences.append(localized("The recording ended early: this Mac's disk is full."))
        case (_, .trouble): sentences.append(localized("The recording ended early: SpeechText couldn't write to this Mac's disk."))
        }
        switch (state, lateTrouble) {
        case (_, nil): break
        case (.unsaved(let trouble), let same) where trouble == same: break
        case (_, .diskFull):
            sentences.append(localized("This Mac's disk filled up as the recording ended, so its last moments may be missing."))
        case (_, _):
            sentences.append(localized("SpeechText couldn't write to this Mac's disk as the recording ended, so its last moments may be missing."))
        }
        switch state {
        case .recording: sentences += [sent, Self.silence(of: unheard), Self.words(for: lines)].compactMap { $0 }
        case .paused: sentences += [sent, Self.words(for: lines)].compactMap { $0 }
        case .ending(let left):
            sentences.append(localized("Stopping in \(Int(left.rounded(.up))) s. What was recorded after the call isn't kept."))
        case .saving, .saved: break
        case .asksForFolder:
            sentences.append(localized("They're kept on this Mac until you choose a folder."))
        case .keptHere(folderIsThere: false):
            sentences.append(localized("Your notes folder isn't available. When it's back, move them there in Settings › Notetaker."))
        case .keptHere(folderIsThere: true):
            sentences.append(localized("SpeechText couldn't write to your notes folder. You can move them there in Settings › Notetaker."))
        case .folderWasLate:
            sentences.append(localized("Your notes folder wasn't available when the call began. You can move them there in Settings › Notetaker."))
        case .waitsToMove:
            sentences.append(localized("They go into your notes folder once the notes before them have been moved."))
        case .unsaved(let trouble):
            sentences.append(Self.inTheWay(trouble))
            sentences.append(localized("The recording is kept on this Mac, and SpeechText tries again the next time it opens."))
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// What is missing from a recording under way. Nothing tells a call in which nobody speaks from
    /// one that macOS keeps from the app, so the words have to hold for both.
    private static func silence(of unheard: Set<CallTrack>) -> String? {
        switch (unheard.contains(.call), unheard.contains(.microphone)) {
        case (true, false):
            localized("Nothing is heard from the call, only your microphone. If someone is speaking, check that SpeechText is on in System Settings › Privacy & Security › Screen & System Audio Recording.")
        case (false, true):
            localized("Nothing is heard from your microphone, only the call. Check it in System Settings › Sound, and that SpeechText is on in Privacy & Security › Microphone.")
        case (true, true):
            localized("Nothing is heard from the call or from your microphone. Check SpeechText's permissions in System Settings › Privacy & Security.")
        case (false, false): nil
        }
    }

    private static func words(for lines: CallLinesTrouble?) -> String? {
        switch lines {
        case .noEngine(let lack): localized("This call is recorded, but it won't have a transcript.") + " " + lack.reason
        case .offline: localized("No connection. The recording goes on, and its lines come once there is one.")
        case .late: localized("Lines are running late. The recording goes on, and they come as soon as they can.")
        case .failing: localized("The last lines couldn't be transcribed. They're recorded, and tried again once another line gets through and after the recording ends.")
        case nil: nil
        }
    }

    /// Why a recording is not saved yet.
    private static func inTheWay(_ trouble: CallTrouble) -> String {
        switch trouble {
        case .diskFull: localized("This Mac's disk is full.")
        case .writeFailed: localized("SpeechText couldn't write to this Mac's disk.")
        case .encoderFailed: localized("SpeechText couldn't make the audio file.")
        case .wrongFile: localized("The audio file didn't match the recording.")
        case .outOfReach: localized("Your notes folder isn't available.")
        }
    }
}

extension CallBanner.Button {
    public var title: String {
        switch self {
        case .pause: localized("Pause")
        case .resume: localized("Resume")
        case .stop: localized("Stop")
        case .keepRecording: localized("Keep Recording")
        case .open: localized("Open")
        case .chooseFolder: localized("Choose Folder…")
        case .tryAgain: localized("Try Again")
        case .close: localized("Close")
        case .openSettings: localized("Open System Settings")
        }
    }
}

// MARK: - More than one call

/// Which call the strip speaks of, since there is one strip and a call can begin before the one
/// before it has been answered for. The call under way has it; behind it wait the lines of ended
/// calls, the newest first, and each comes back when what hid it is closed. A line that goes by
/// itself waits behind nothing, a call or another line: by the time that is closed it is no news.
public struct CallBanners: Equatable, Sendable {
    private struct Ended: Equatable, Sendable {
        var id: UUID
        var banner: CallBanner
    }

    private var ended: [Ended] = []
    /// The call being recorded, or one whose recording is just ending.
    public private(set) var underWay: CallBanner?

    /// When the line that goes by itself does, and which.
    private var leaving: (id: UUID, at: Date)?

    public init() {}

    public static func == (one: CallBanners, other: CallBanners) -> Bool { one.ended == other.ended && one.underWay == other.underWay }

    /// Lets a line that goes by itself go once it has been up for `CallBanner.closingSeconds`.
    /// Asked every second, with whether the strip shows these lines at all, and whether the
    /// pointer is on it: then the line stays, since someone is reading it or on the way to its
    /// button, and goes when the pointer has left.
    public mutating func leaveInTime(_ now: Date, isUp: Bool, pointerIsOn: Bool) {
        guard isUp, let id = shownID, shown?.goesByItself == true else {
            leaving = nil
            return
        }
        guard let due = leaving, due.id == id else {
            leaving = (id, now.addingTimeInterval(CallBanner.closingSeconds))
            return
        }
        if due.at <= now, !pointerIsOn {
            close(id)
            leaving = nil
        }
    }

    public var shown: CallBanner? { underWay ?? ended.last?.banner }
    /// The ended call the strip speaks of; nil while one is under way.
    public var shownID: UUID? { underWay == nil ? ended.last?.id : nil }

    public mutating func show(underWay banner: CallBanner?) {
        underWay = banner
        dropOldNews()
    }

    private mutating func dropOldNews() {
        let shown = shownID
        ended.removeAll { $0.banner.goesByItself && $0.id != shown }
    }

    /// An ended call's line, in place of the one it had.
    public mutating func show(_ banner: CallBanner, for id: UUID) {
        if let index = ended.firstIndex(where: { $0.id == id }) {
            ended[index].banner = banner
        } else {
            ended.append(Ended(id: id, banner: banner))
        }
        dropOldNews()
    }

    public func banner(for id: UUID) -> CallBanner? { ended.first { $0.id == id }?.banner }

    public mutating func close(_ id: UUID) { ended.removeAll { $0.id == id } }

    /// What the lines about waiting notes become once those notes were moved, or were tried:
    /// `moved` is where each is now. The newest one moved says so, and the others it answers for
    /// go without a word of their own.
    public mutating func moved(_ moved: [UUID: URL], folderIsThere: Bool) {
        let waiting = ended.filter { entry in
            switch entry.banner.state {
            case .asksForFolder, .keptHere, .folderWasLate: true
            // Its own move is still ahead of it.
            case .waitsToMove: moved[entry.id] != nil
            default: false
            }
        }
        let newest = waiting.last { moved[$0.id] != nil }?.id
        for entry in waiting {
            if let note = moved[entry.id] {
                guard entry.id == newest else { close(entry.id); continue }
                // However the recording ended, the user has read it and answered.
                show(CallBanner(state: .saved, callName: entry.banner.callName, note: note), for: entry.id)
            } else {
                var banner = entry.banner
                banner.state = .keptHere(folderIsThere: folderIsThere)
                show(banner, for: entry.id)
            }
        }
    }
}

// MARK: - Before the first recording

/// The words of the strip that stands before a recording while consent is due (decision 35).
public enum CallConsentWords {
    public static var title: String { localized("Before you take notes") }
    public static var detail: String {
        localized("Many places require everyone on a call to agree to being recorded. Tell the others first.")
    }
    /// What the user may say or paste into the meeting's chat, in the app's language.
    public static var sentence: String {
        localized("I'm taking notes on this call with an app that records it. Is that OK with everyone?")
    }
    public static var start: String { localized("Start Taking Notes") }
    public static var cancel: String { localized("Cancel") }
    public static var copy: String { localized("Copy") }
    public static var copied: String { localized("Copied") }
}
