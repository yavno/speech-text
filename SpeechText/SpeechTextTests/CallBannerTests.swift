// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import SpeechTextCore

// MARK: - Settings › Notetaker (NotetakerSettings.swift)

final class NotetakerSettingsTests: XCTestCase {

    private func settings(_ stored: [String: Any]) -> NotetakerSettings { NotetakerSettings { stored[$0] } }
    private let nowhere: (URL) -> Bool = { _ in false }

    /// Nothing stored, and a value some later version wrote, are the spec's defaults.
    func testTheDefaultsAreTheSpecs() {
        let unknown = [SettingsKeys.notesFolder: "Vault", SettingsKeys.noteStyle: "wiki", SettingsKeys.noteLayout: "byWeek",
                       SettingsKeys.noteFileName: "  ", SettingsKeys.callAudio: "cloud", SettingsKeys.consentReminder: "never"]
        for stored in [[:], unknown] {
            let settings = settings(stored)
            XCTAssertNil(settings.folder, "a path that is not whole names no folder")
            XCTAssertNil(settings.style)
            XCTAssertEqual(settings.choices(isDirectory: nowhere), NoteChoices(style: .markdown))
            XCTAssertEqual(settings.consentReminder, .once)
            XCTAssertFalse(settings.consentGiven)
        }
    }

    func testWhatIsChosenIsWhatANoteIsWrittenBy() {
        let settings = settings([
            SettingsKeys.notesFolder: "/Users/someone/Calls ", SettingsKeys.noteStyle: "plain", SettingsKeys.noteLayout: "oneFolder",
            SettingsKeys.noteFileName: " {app} {date} ", SettingsKeys.callAudio: "besideNote", SettingsKeys.yourNameInNotes: " Vlad ",
        ])
        XCTAssertEqual(settings.folder?.path, "/Users/someone/Calls ")
        XCTAssertEqual(settings.choices(isDirectory: { _ in true }),
                       NoteChoices(style: .plain, layout: .oneFolder, fileNamePattern: "{app} {date}", audio: .besideNote, yourName: "Vlad"))
    }

    /// A choice that would leave nothing of a call before there are transcripts is not taken from
    /// what is stored either: the audio is kept.
    func testTheAudioIsKeptWhateverIsStored() {
        for audio in NoteAudio.allCases {
            let read = settings([SettingsKeys.callAudio: audio.rawValue]).audio
            XCTAssertEqual(read, [.deleteWhenFinal, .doNotKeep].contains(audio) ? .attachmentsFolder : audio)
        }
        XCTAssertEqual(NoteAudio.offered, [.besideNote, .attachmentsFolder])
    }

    /// The first folder takes what waits; the next one does not.
    func testWhichFolderTakesTheNotesThatWait() {
        XCTAssertTrue(settings([:]).nextFolderTakesWaitingNotes)
        XCTAssertFalse(settings([SettingsKeys.notesFolder: "/Notes"]).nextFolderTakesWaitingNotes)
    }

    /// Notes are called ones that could not be moved only while all of them were tried.
    func testWhenNotesCouldNotBeMoved() {
        let (first, second, new) = (UUID(), UUID(), UUID())
        var status = NotesFolderStatus(isThere: true, style: .markdown, waiting: [first, second])
        XCTAssertFalse(status.couldNotMove)
        status.tried(Notetaker.Moved(left: [first, second]))
        XCTAssertTrue(status.couldNotMove)
        func looked(_ waiting: Set<UUID>) -> Bool { NotesFolderStatus(isThere: true, style: .markdown, waiting: waiting, after: status).couldNotMove }
        XCTAssertTrue(looked([first]))
        XCTAssertFalse(looked([first, second, new]), "a move has something to do again")
        XCTAssertFalse(looked([]))
        // One that went is not among those left, whatever else is.
        var some = NotesFolderStatus(isThere: true, style: .markdown, waiting: [second])
        some.tried(Notetaker.Moved(notes: [first: URL(fileURLWithPath: "/a")], left: [second]))
        XCTAssertTrue(some.couldNotMove)
    }

    /// The style follows the folder, the next folder too, until the user picks one.
    func testTheStyleFollowsTheFolderUntilOneIsPicked() {
        let inVault: (URL) -> Bool = { $0.path == "/Vault/.obsidian" }
        func style(_ folder: String?, _ picked: String?) -> NoteStyle {
            var stored: [String: Any] = [:]
            stored[SettingsKeys.notesFolder] = folder
            stored[SettingsKeys.noteStyle] = picked
            return settings(stored).choices(isDirectory: inVault).style
        }
        XCTAssertEqual(style("/Vault/Calls", nil), .obsidian)
        XCTAssertEqual(style("/Vault/Calls", ""), .obsidian)
        XCTAssertEqual(style("/Notes", nil), .markdown)
        XCTAssertEqual(style(nil, nil), .markdown)
        XCTAssertEqual(style("/Vault/Calls", "markdown"), .markdown)
        XCTAssertEqual(style("/Notes", "obsidian"), .obsidian)
    }

    func testTheExampleIsTheNameACallWouldGet() {
        let started = NoteDate(text: "2026-11-25T14:02:17+02:00")!
        XCTAssertEqual(settings([:]).example(started).note, "2026/11/2026-11-25 14.02 FaceTime.md")
        XCTAssertEqual(settings([SettingsKeys.noteLayout: "oneFolder", SettingsKeys.noteFileName: "{app}/{time}"]).example(started).note,
                       "FaceTime 14.02.md")
    }

    func testTheFolderAsItIsRead() {
        func shown(_ path: String) -> String? { settings([SettingsKeys.notesFolder: path]).folderShown(home: "/Users/someone") }
        XCTAssertEqual(shown("/Users/someone/Documents/Calls"), "~/Documents/Calls")
        XCTAssertEqual(shown("/Users/someone"), "~")
        XCTAssertEqual(shown("/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/Vault"), "iCloud Drive/Vault")
        XCTAssertEqual(shown("/Users/someone-else/Calls"), "/Users/someone-else/Calls")
        XCTAssertEqual(shown("/Volumes/Stick"), "/Volumes/Stick")
        XCTAssertNil(settings([:]).folderShown(home: "/Users/someone"))
    }

    /// Once, unless the user asked for more; and the first time always.
    func testWhenConsentIsDue() {
        XCTAssertTrue(settings([:]).isConsentDue)
        XCTAssertFalse(settings([SettingsKeys.consentGiven: true]).isConsentDue)
        XCTAssertTrue(settings([SettingsKeys.consentReminder: "beforeEveryRecording"]).isConsentDue)
        XCTAssertTrue(settings([SettingsKeys.consentReminder: "beforeEveryRecording", SettingsKeys.consentGiven: true]).isConsentDue)
        for reminder in ConsentReminder.allCases { XCTAssertTrue(reminder.isDue(given: false), "\(reminder)") }
    }
}

// MARK: - The banner (CallBanner.swift)

final class CallBannerTests: XCTestCase {

    private let folder = URL(fileURLWithPath: "/Notes"), note = URL(fileURLWithPath: "/Notes/a.md")

    private func ended(_ state: CallOutcome.State = .final, _ ending: CallEnding = .asked, trouble: CallTrouble? = nil, waits: Bool = false, note: Bool = true,
                       callFolder: Bool = true, folder: Bool = true, isThere: Bool = true, wasLate: Bool = false,
                       isMoving: Bool = false) -> CallBanner {
        CallBanner(callName: "Zoom", ending: ending,
                   outcome: CallOutcome(id: UUID(), state: state, note: note ? self.note : nil, waits: waits, trouble: trouble),
                   callFolder: callFolder ? self.folder : nil, folder: folder ? self.folder : nil, folderIsThere: isThere,
                   folderWasLate: wasLate, isMoving: isMoving)
    }

    private func assertSays(_ banner: CallBanner, _ title: String, time: String? = nil, _ detail: String?, _ buttons: [CallBanner.Button],
                            goes: Bool = false, line: UInt = #line) {
        XCTAssertEqual(banner.title, title, line: line)
        XCTAssertEqual(banner.time, time, line: line)
        XCTAssertEqual(banner.detail, detail, line: line)
        XCTAssertEqual(banner.buttons, buttons, line: line)
        XCTAssertEqual(banner.goesByItself, goes, line: line)
    }

    func testTheEndIsAskedAbout() {
        func banner(_ phase: CallPhase, isStopping: Bool = false) -> CallBanner {
            CallBanner(callName: "Slack", phase: phase, recorded: 761, isStopping: isStopping, ending: nil, unheard: [.call], lines: .late, end: .asks(26.4))
        }
        for phase in [CallPhase.recording, .paused] {
            assertSays(banner(phase), "Call ended? · Slack", "Stopping in 27 s. What was recorded after the call isn't kept.", [.keepRecording, .stop])
        }
        XCTAssertEqual(banner(.recording, isStopping: true).state, .saving)
        XCTAssertEqual(banner(.ended).state, .saving)
        assertSays(CallBanner(state: .saved, callName: "Slack", ending: .callEnded), "Notes saved · Slack", "The recording ended with the call.", [], goes: true)
    }

    func testWhileTheCallRuns() {
        func banner(_ phase: CallPhase, isStopping: Bool = false, ending: CallEnding? = nil) -> CallBanner {
            CallBanner(callName: "Zoom", phase: phase, recorded: 761, isStopping: isStopping, ending: ending)
        }
        assertSays(banner(.recording), "Taking notes · Zoom", time: "00:12:41", nil, [.pause, .stop])
        assertSays(banner(.paused), "Paused · Zoom", time: "00:12:41", nil, [.resume, .stop])
        assertSays(banner(.ended, ending: .asked), "Saving notes…", nil, [])
        // A stop shows at once, whatever it still waits for.
        assertSays(banner(.recording, isStopping: true), "Saving notes…", nil, [])
        assertSays(banner(.paused, isStopping: true), "Saving notes…", nil, [])
        assertSays(banner(.ended, ending: .sleep), "Saving notes…", "The recording ended when your Mac went to sleep.", [])
    }

    /// A track nobody hears is said while the call is recorded, and at no other time; and the way to
    /// the permission is offered for the sound that needs it.
    func testATrackThatIsNotHeard() {
        func banner(_ unheard: Set<CallTrack>, _ phase: CallPhase = .recording, isStopping: Bool = false) -> CallBanner {
            CallBanner(callName: "Zoom", phase: phase, recorded: 761, isStopping: isStopping, ending: nil, unheard: unheard)
        }
        assertSays(banner([.call]), "Taking notes · Zoom", time: "00:12:41", """
            Nothing is heard from the call, only your microphone. If someone is speaking, check that SpeechText is on in System Settings › \
            Privacy & Security › Screen & System Audio Recording.
            """, [.openSettings, .pause, .stop])
        assertSays(banner([.microphone]), "Taking notes · Zoom", time: "00:12:41",
                   """
                   Nothing is heard from your microphone, only the call. Check it in System Settings › Sound, and that SpeechText is on in \
                   Privacy & Security › Microphone.
                   """, [.pause, .stop])
        assertSays(banner([.call, .microphone]), "Taking notes · Zoom", time: "00:12:41", """
            Nothing is heard from the call or from your microphone. Check SpeechText's permissions in System Settings › Privacy & Security.
            """, [.openSettings, .pause, .stop])
        for both in [banner([.call], .paused), banner([.call], .ended), banner([.call], isStopping: true)] {
            XCTAssertNil(both.detail)
            XCTAssertFalse(both.buttons.contains(.openSettings))
        }
    }

    /// Lines that run late, that cannot be had, and a call that gets none, said while it is recorded
    /// or paused and gone as soon as it is so no more; after a track that nobody hears.
    func testLinesThatAreNotThere() {
        func banner(_ lines: CallLinesTrouble?, _ phase: CallPhase = .recording, unheard: Set<CallTrack> = [], isStopping: Bool = false) -> CallBanner {
            CallBanner(callName: "Zoom", phase: phase, recorded: 761, isStopping: isStopping, ending: nil, unheard: unheard, lines: lines)
        }
        let late = "Lines are running late. The recording goes on, and they come as soon as they can."
        let failing = "The last lines couldn't be transcribed. They're recorded, and tried again once another line gets through and after the recording ends."
        assertSays(banner(.late), "Taking notes · Zoom", time: "00:12:41", late, [.pause, .stop])
        assertSays(banner(.failing), "Taking notes · Zoom", time: "00:12:41", failing, [.pause, .stop])
        assertSays(banner(.noEngine(.batch(.key(.groq)))), "Taking notes · Zoom", time: "00:12:41",
                   "This call is recorded, but it won't have a transcript. Groq needs an API key. Add it in Settings › API Keys.", [.pause, .stop])
        assertSays(banner(.offline), "Taking notes · Zoom", time: "00:12:41", "No connection. The recording goes on, and its lines come once there is one.", [.pause, .stop])
        XCTAssertEqual(banner(.late, .paused).detail, late)
        XCTAssertNil(banner(nil).detail)
        let silence = banner(nil, unheard: [.microphone]).detail, both = banner(.noEngine(.appleRecognizer), unheard: [.microphone]).detail
        XCTAssertEqual(both, (silence ?? "nothing") + " This call is recorded, but it won't have a transcript. " + CallEngine.Lack.appleRecognizer.reason)
        for after in [banner(.late, .ended), banner(.late, isStopping: true)] { XCTAssertNil(after.detail) }

        // Where what is said is sent comes first, while the call is under way.
        func sent(_ phase: CallPhase, _ lines: CallLinesTrouble? = nil) -> String? {
            CallBanner(callName: "Zoom", phase: phase, recorded: 1, isStopping: false, ending: nil, lines: lines, sent: "It goes to Groq.").detail
        }
        XCTAssertEqual([sent(.recording), sent(.recording, .late), sent(.paused), sent(.ended)], ["It goes to Groq.", "It goes to Groq. " + late, "It goes to Groq.", nil])
    }

    func testSaved() {
        assertSays(ended(), "Notes saved · Zoom", nil, [.open], goes: true)
        // `live`, its audio kept until the note is final, is saved too.
        assertSays(ended(.live), "Notes saved · Zoom", nil, [.open], goes: true)
        assertSays(ended(note: false), "Notes saved · Zoom", nil, [], goes: true)
    }

    func testSavedWithNoFolderChosen() {
        assertSays(ended(waits: true, callFolder: false, folder: false), "Where should these notes go?",
                   "They're kept on this Mac until you choose a folder.", [.chooseFolder, .close])
    }

    /// Any other reason to wait: the folder is away, it refused, or it was chosen while the call
    /// ran and did not take the note after it.
    func testSavedOnThisMac() {
        let away = "Your notes folder isn't available. When it's back, move them there in Settings › Notetaker."
        let refused = "SpeechText couldn't write to your notes folder. You can move them there in Settings › Notetaker."
        assertSays(ended(waits: true, isThere: false), "Notes saved on this Mac · Zoom", away, [.open, .close])
        assertSays(ended(waits: true), "Notes saved on this Mac · Zoom", refused, [.open, .close])
        assertSays(ended(waits: true, callFolder: false), "Notes saved on this Mac · Zoom", refused, [.open, .close])
    }

    /// A folder that did not answer as the call began refused nothing: nothing was written to it.
    /// Still away at the end, it is away like any other; a call that had its folder says what
    /// became of the write, late or not.
    func testAFolderThatWasLateIsNotSaidToHaveRefused() {
        let late = "Your notes folder wasn't available when the call began. You can move them there in Settings › Notetaker."
        assertSays(ended(waits: true, wasLate: true), "Notes saved on this Mac · Zoom", late, [.open, .close])
        XCTAssertEqual(ended(waits: true, isThere: false, wasLate: true).state, .keptHere(folderIsThere: false))
        XCTAssertEqual(ended(waits: true).state, .keptHere(folderIsThere: true))
        XCTAssertEqual(ended(wasLate: true).state, .saved)
        // Moved from Settings, its line says so; tried and refused, it says that.
        let (id, other) = (UUID(), UUID())
        var banners = CallBanners()
        banners.show(ended(waits: true, wasLate: true), for: id)
        banners.moved([other: note], folderIsThere: true)
        XCTAssertEqual(banners.shown?.state, .keptHere(folderIsThere: true))
        banners.show(ended(waits: true, wasLate: true), for: id)
        banners.moved([id: note], folderIsThere: true)
        XCTAssertEqual(banners.shown?.state, .saved)
    }

    /// A note that goes into the folder after another's says where it is meanwhile; one that waits
    /// for the user, or is owed, has nothing to do with that other move.
    func testANoteWhoseMoveWaitsForAnothers() {
        assertSays(ended(waits: true, callFolder: false, isMoving: true), "Notes saved on this Mac · Zoom",
                   "They go into your notes folder once the notes before them have been moved.", [.open, .close])
        XCTAssertEqual(ended(waits: true, isThere: false, isMoving: true).state, .keptHere(folderIsThere: false))
        XCTAssertEqual(ended(waits: true, callFolder: false, folder: false, isMoving: true).state, .asksForFolder)
        XCTAssertEqual(ended(isMoving: true).state, .saved)
        XCTAssertEqual(ended(.unsaved(.diskFull), waits: true, callFolder: false, isMoving: true).state, .unsaved(.diskFull))
        // Another's move being done does not change its line; its own does.
        let (id, other) = (UUID(), UUID())
        var banners = CallBanners()
        banners.show(ended(waits: true, callFolder: false, isMoving: true), for: id)
        banners.moved([other: note], folderIsThere: true)
        XCTAssertEqual(banners.shown?.state, .waitsToMove)
        banners.moved([id: note], folderIsThere: true)
        XCTAssertEqual(banners.shown?.state, .saved)
    }

    /// *Notes saved* goes after its seconds, counted from when it is first up, and not from under
    /// the pointer; a line that needs the user does not go.
    func testWhenNotesSavedGoes() {
        let id = UUID(), now = Date(timeIntervalSince1970: 0), seconds = CallBanner.closingSeconds
        func shown(_ banner: CallBanner, _ asked: [(at: TimeInterval, isUp: Bool, pointerIsOn: Bool)]) -> Bool {
            var banners = CallBanners()
            banners.show(banner, for: id)
            for ask in asked { banners.leaveInTime(now.addingTimeInterval(ask.at), isUp: ask.isUp, pointerIsOn: ask.pointerIsOn) }
            return banners.shown != nil
        }
        XCTAssertTrue(shown(ended(), [(0, true, false), (seconds - 0.1, true, false)]))
        XCTAssertFalse(shown(ended(), [(0, true, false), (seconds, true, false)]))
        XCTAssertTrue(shown(ended(), [(0, true, false), (seconds, true, true), (seconds + 60, true, true)]))
        XCTAssertFalse(shown(ended(), [(0, true, false), (seconds + 60, true, true), (seconds + 61, true, false)]))
        // Hidden behind the consent question it has its seconds again.
        XCTAssertTrue(shown(ended(), [(0, true, false), (1, false, false), (seconds, true, false)]))
        XCTAssertTrue(shown(ended(.final, .sleep), [(0, true, false), (3_600, true, false)]))
        // The next call's line has seconds of its own.
        var banners = CallBanners()
        banners.show(ended(), for: id)
        banners.leaveInTime(now, isUp: true, pointerIsOn: false)
        banners.close(id)
        banners.show(ended(), for: UUID())
        banners.leaveInTime(now.addingTimeInterval(seconds), isUp: true, pointerIsOn: false)
        XCTAssertNotNil(banners.shown)
    }

    /// A line about an end the user did not ask for says so, and stays.
    func testARecordingThatEndedByItself() {
        assertSays(ended(.final, .sleep), "Notes saved · Zoom", "The recording ended when your Mac went to sleep.", [.open, .close])
        assertSays(ended(.final, .trouble(.diskFull)), "Notes saved · Zoom", "The recording ended early: this Mac's disk is full.",
                   [.open, .close])
        assertSays(ended(.final, .trouble(.writeFailed)), "Notes saved · Zoom",
                   "The recording ended early: SpeechText couldn't write to this Mac's disk.", [.open, .close])
        assertSays(ended(.final, .sleep, waits: true, callFolder: false, folder: false), "Where should these notes go?",
                   "The recording ended when your Mac went to sleep. They're kept on this Mac until you choose a folder.",
                   [.chooseFolder, .close])
    }

    /// A disk that fails while the recording is being ended says so, whoever was ending it.
    func testATroubleInTheStopItself() {
        let full = "This Mac's disk filled up as the recording ended, so its last moments may be missing."
        let failed = "SpeechText couldn't write to this Mac's disk as the recording ended, so its last moments may be missing."
        assertSays(ended(trouble: .diskFull), "Notes saved · Zoom", full, [.open, .close])
        assertSays(ended(trouble: .writeFailed), "Notes saved · Zoom", failed, [.open, .close])
        assertSays(ended(.final, .sleep, trouble: .diskFull), "Notes saved · Zoom",
                   "The recording ended when your Mac went to sleep. \(full)", [.open, .close])
        // The trouble that ended the recording is told once, as its end.
        assertSays(ended(.final, .trouble(.diskFull), trouble: .diskFull), "Notes saved · Zoom",
                   "The recording ended early: this Mac's disk is full.", [.open, .close])
        XCTAssertEqual(ended(.unsaved(.diskFull), trouble: .diskFull).detail,
                       "This Mac's disk is full. The recording is kept on this Mac, and SpeechText tries again the next time it opens.")
        XCTAssertEqual(ended(trouble: .diskFull, waits: true, callFolder: false, folder: false).detail,
                       "\(full) They're kept on this Mac until you choose a folder.")
    }

    func testNotSaved() {
        let kept = "The recording is kept on this Mac, and SpeechText tries again the next time it opens."
        for (trouble, words) in [(CallTrouble.diskFull, "This Mac's disk is full."),
                                 (.writeFailed, "SpeechText couldn't write to this Mac's disk."),
                                 (.encoderFailed, "SpeechText couldn't make the audio file."),
                                 (.wrongFile, "The audio file didn't match the recording."),
                                 (.outOfReach, "Your notes folder isn't available.")] {
            // Whether the note waits is another matter: what is owed is the recording.
            for waits in [false, true] {
                assertSays(ended(.unsaved(trouble), waits: waits), "Notes not saved yet · Zoom", "\(words) \(kept)", [.tryAgain, .close])
            }
        }
        assertSays(ended(.leftAlone, note: false), "Notes not saved yet · Zoom",
                   "SpeechText couldn't write to this Mac's disk. \(kept)", [.tryAgain, .close])
        // The disk that ended the recording, and is in the way of saving it, is named once.
        assertSays(ended(.unsaved(.diskFull), .trouble(.diskFull)), "Notes not saved yet · Zoom", "This Mac's disk is full. \(kept)",
                   [.tryAgain, .close])
        assertSays(ended(.unsaved(.encoderFailed), .sleep), "Notes not saved yet · Zoom",
                   "The recording ended when your Mac went to sleep. SpeechText couldn't make the audio file. \(kept)", [.tryAgain, .close])
    }

    func testTheTimeAsTheMenuWritesIt() {
        XCTAssertEqual([0, 7, 761, 3_600, 36_061].map(recordedTime), ["00:00:00", "00:00:07", "00:12:41", "01:00:00", "10:01:01"])
    }

    // MARK: More than one call

    func testTheCallUnderWayHasTheStrip() {
        let live = CallBanner(state: .recording(1), callName: "Meet"), (first, second) = (UUID(), UUID())
        var banners = CallBanners()
        XCTAssertNil(banners.shown)

        // A question is hidden by the next call, and is back after it.
        let question = ended(waits: true, callFolder: false, folder: false), saved = ended()
        banners.show(question, for: first)
        banners.show(underWay: live)
        XCTAssertEqual(banners.shown, live)
        XCTAssertNil(banners.shownID, "nothing on a running call's line is about an ended one")
        banners.show(CallBanner(state: .saving, callName: "Meet"), for: second)
        banners.show(underWay: nil)
        XCTAssertEqual(banners.shown?.state, .saving)
        banners.show(saved, for: second)
        XCTAssertEqual([banners.shownID, banners.banner(for: second) == saved ? second : nil], [second, second])
        banners.close(second)
        XCTAssertEqual(banners.shown, question)
        banners.close(first)
        XCTAssertNil(banners.shown)
    }

    /// *Notes saved* does not wait behind a call to be told an hour later, whichever came first;
    /// a line that needs the user does.
    func testALineThatGoesByItselfDoesNotWait() {
        let live = CallBanner(state: .recording(1), callName: "Meet"), first = UUID()
        var banners = CallBanners()
        banners.show(ended(), for: first)
        banners.show(underWay: live)
        banners.show(underWay: nil)
        XCTAssertNil(banners.shown)

        banners.show(CallBanner(state: .saving, callName: "Zoom"), for: first)
        banners.show(underWay: live)
        banners.show(ended(), for: first)
        banners.show(underWay: nil)
        XCTAssertNil(banners.shown)

        banners.show(underWay: live)
        banners.show(ended(.unsaved(.encoderFailed)), for: first)
        banners.show(underWay: nil)
        XCTAssertEqual(banners.shown?.state, .unsaved(.encoderFailed))
    }

    /// Nor behind an ended call's line, whether it was saved there or moved.
    func testNotesSavedDoesNotWaitBehindANewerLine() {
        let (first, second) = (UUID(), UUID())
        for asks in [false, true] {
            var banners = CallBanners()
            banners.show(asks ? ended(waits: true, callFolder: false, folder: false) : CallBanner(state: .saving, callName: "Zoom"), for: first)
            banners.show(ended(.unsaved(.encoderFailed)), for: second)
            if asks { banners.moved([first: note], folderIsThere: true) } else { banners.show(ended(), for: first) }
            XCTAssertEqual(banners.shownID, second)
            banners.close(second)
            XCTAssertNil(banners.shown, "asks: \(asks)")
        }
        // Nor does one on top come back from under the next.
        var banners = CallBanners()
        banners.show(ended(), for: first)
        banners.show(ended(.unsaved(.encoderFailed)), for: second)
        banners.close(second)
        XCTAssertNil(banners.shown)
    }

    /// One folder answers for every note that waited, and one line says so.
    func testAFolderChosenAnswersEveryQuestion() {
        let question = ended(.final, .sleep, waits: true, callFolder: false, folder: false)
        let (first, second, owed) = (UUID(), UUID(), UUID())
        var asked = CallBanners()
        asked.show(ended(.unsaved(.diskFull)), for: owed)
        asked.show(question, for: first)
        asked.show(question, for: second)

        var banners = asked
        banners.moved([first: note, second: note], folderIsThere: true)
        XCTAssertEqual(banners.shown, CallBanner(state: .saved, callName: "Zoom", note: note))
        XCTAssertEqual(banners.shown?.goesByItself, true)
        XCTAssertNil(banners.banner(for: first))
        banners.close(second)
        XCTAssertEqual(banners.shownID, owed, "moving notes says nothing of a recording still owed")

        banners = asked
        banners.moved([first: note], folderIsThere: true)
        XCTAssertEqual(banners.shown?.state, .keptHere(folderIsThere: true))
        XCTAssertNil(banners.banner(for: first))

        banners = asked
        banners.moved([:], folderIsThere: false)
        XCTAssertEqual([first, second].map { banners.banner(for: $0)?.state }, [.keptHere(folderIsThere: false), .keptHere(folderIsThere: false)])
    }
}

// MARK: - Where the strip goes (OverlayPlacement.swift)

final class NotetakerPlacementTests: XCTestCase {

    private var screen = CGRect(x: 0, y: 60, width: 1_470, height: 860)
    private let size = CGSize(width: 400, height: 60)
    private let geometry = OverlayGeometry(strip: CGSize(width: 300, height: 44), transcriptWidth: 300, maxTranscriptHeight: 112)
    private var recordWindow: CGRect { CGRect(x: screen.midX - 190, y: screen.midY - 130, width: 380, height: 260) }

    private func reserved(_ saved: CGPoint?) -> CGRect {
        let placed = OverlayPlacement.placement(saved: saved, geometry, screens: [screen], main: screen)!
        return OverlayPlacement.reserved(placed, geometry, noticeWidth: 340, in: screen)
    }

    private func place(_ onScreen: [CGRect] = [], reserved: CGRect? = nil, current: CGRect? = nil, _ size: CGSize? = nil) -> CGRect {
        CGRect(origin: OverlayPlacement.notetakerOrigin(size ?? self.size, in: screen, onScreen: onScreen, reserved: reserved, current: current),
               size: size ?? self.size)
    }

    func testTheTopRightCornerUnderTheMenuBar() {
        XCTAssertEqual(place([recordWindow], reserved: reserved(nil)), CGRect(x: 1_050, y: 840, width: 400, height: 60))
    }

    /// Wherever the user left the overlay, the strip opens on none of what may come up there: the
    /// overlay bare or with its transcript, and beside either a notice of one line or of six,
    /// each where its own panel puts it; nor on a Record Window where that opens.
    func testClearOfTheOverlayWhereverItIs() {
        assertClear()
        // A small display, where a notice reaches into the corner across from its overlay.
        screen = CGRect(x: 0, y: 0, width: 1_280, height: 640)
        assertClear()
    }

    private func assertClear() {
        for x in stride(from: screen.minX, through: screen.maxX - 300, by: 45) {
            for y in stride(from: screen.minY, through: screen.maxY - 44, by: 32) {
                let saved = CGPoint(x: x, y: y), placed = OverlayPlacement.placement(saved: saved, geometry, screens: [screen], main: screen)!
                var comes = [recordWindow]
                for transcript in [0, 112] as [CGFloat] {
                    let overlay = OverlayPlacement.frame(strip: placed.strip, geometry, growth: placed.growth, transcriptHeight: transcript)
                    comes.append(overlay)
                    for notice in [60, 120] as [CGFloat] {
                        let size = CGSize(width: 340, height: notice)
                        comes.append(CGRect(origin: OverlayPlacement.noticeOrigin(size, beside: overlay, in: screen), size: size))
                    }
                }
                for height in [60, 130] as [CGFloat] {
                    let strip = place([recordWindow], reserved: reserved(saved), CGSize(width: 400, height: height))
                    XCTAssertTrue(screen.contains(strip))
                    for other in comes { XCTAssertFalse(strip.intersects(other), "\(x),\(y): \(other)") }
                }
            }
        }
    }

    /// Where the user put it, it stays, partly off the screen and where the overlay would open
    /// too, until something really comes up there.
    func testItStaysWhereItWasPut() {
        let overlay = CGRect(x: 1_150, y: 80, width: 300, height: 44)
        for put in [CGRect(x: 300, y: 440, width: 400, height: 60), CGRect(x: 1_050, y: 80, width: 400, height: 60),
                    CGRect(x: 1_300, y: 30, width: 400, height: 60)] {
            XCTAssertEqual(place([], reserved: reserved(nil), current: put), put)
        }
        let corner = CGRect(x: 1_050, y: 80, width: 400, height: 60)
        XCTAssertEqual(place([overlay], reserved: reserved(nil), current: corner).origin, CGPoint(x: 1_050, y: 840))
        XCTAssertEqual(place([recordWindow], current: CGRect(x: 600, y: 440, width: 400, height: 60)).origin, CGPoint(x: 1_050, y: 840))
        // Its display unplugged.
        XCTAssertEqual(place(current: CGRect(x: 5_000, y: 0, width: 400, height: 60)).origin, CGPoint(x: 1_050, y: 840))
    }

    /// Its buttons stay near the pointer when it has more or less to say.
    func testItGrowsFromItsTopRightCorner() {
        let put = CGRect(x: 300, y: 440, width: 400, height: 60)
        XCTAssertEqual(place(current: put, CGSize(width: 400, height: 130)), CGRect(x: 300, y: 370, width: 400, height: 130))
        let low = place(current: CGRect(x: 300, y: 70, width: 400, height: 60), CGSize(width: 400, height: 130))
        XCTAssertEqual(low, CGRect(x: 300, y: 60, width: 400, height: 130), "all of it on the screen")
    }
}
