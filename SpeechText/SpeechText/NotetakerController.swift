// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SpeechTextCore

/// The Notetaker in the running app: what starts a call's recording, and what ends one that the
/// user did not — a quit, an update, the Mac going to sleep. How a call is recorded, saved and
/// recovered is `Notetaker`'s, in SpeechTextCore.
///
/// There is one only with the hidden switch on (`SettingsKeys.notetaker`), read once at launch,
/// and everything the Notetaker does in the app goes through it: the menu's items, the launch
/// recovery, the questions and the sleep observer are all asked of an optional that is nil.
@MainActor
final class NotetakerController {
    let notetaker: Notetaker
    /// Where the two files of a scripted call are put by hand (`ScriptedCallSource`), since
    /// there is no capture of a real one yet. Never made by the app.
    private let scripted: URL
    /// The user has asked for the end already, so a quit right after it asks nothing.
    private var isStopping = false

    /// What Settings › Notetaker will say once there is one; with no folder chosen, a note is a
    /// plain Markdown one (docs/specs/2026-11-25-notetaker.md › What is configured).
    private static let choices = NoteChoices(style: .markdown)

    static func ifSwitchedOn() -> NotetakerController? {
        UserDefaults.standard.bool(forKey: SettingsKeys.notetaker) ? NotetakerController() : nil
    }

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(E2EMode.supportFolderName, isDirectory: true)
            .appendingPathComponent("Notetaker", isDirectory: true)
        notetaker = Notetaker(support: support, encoder: AACCallEncoder())
        scripted = support.appendingPathComponent("Scripted", isDirectory: true)
        // With no queue the block runs where the notification is posted, before the post
        // returns, and the Mac waits for that before it sleeps: so the stop is made here, on the
        // main thread, the one place it may hold it up. Anything handed on would run after waking.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let notetaker = self?.notetaker, notetaker.isRecording else { return }
                dlog("Notetaker", "the Mac is going to sleep, ending the recording")
                notetaker.stopBeforeSleep()
            }
        }
        dlog("Notetaker", "switched on")
    }

    /// Saves what a crash, a quit or a full disk left in a journal. Nobody waits for it.
    func recover() {
        Task(priority: .utility) { _ = await notetaker.recover(choices: Self.choices) }
    }

    func start() async throws {
        let call = try await notetaker.start(
            app: "Scripted call", folder: nil, choices: Self.choices,
            microphone: ScriptedCallSource(.microphone, in: scripted), call: ScriptedCallSource(.call, in: scripted))
        Task {
            let outcome = await notetaker.outcome(of: call)
            dlog("Notetaker", "the call is \(outcome.state), trouble: \(outcome.trouble.map { "\($0)" } ?? "none")")
        }
    }

    func stop() async {
        isStopping = true
        await notetaker.stop()
        isStopping = false
    }

    // MARK: Asked before the app goes

    /// `NSApplicationDelegate.applicationShouldTerminate`: a quit asks while a call is recorded,
    /// and one that goes ahead waits for the journal to be closed. Nothing asks at a logout, a
    /// restart or a shutdown: the user has answered macOS's own question, a second one would hold
    /// the Mac up for as long as nobody is there to answer it, and the call app is going too.
    func shouldTerminate() -> NSApplication.TerminateReply {
        guard notetaker.isRecording else { return .terminateNow }
        guard isStopping || Self.isSessionEnding
            || Self.asks(String(localized: "SpeechText is taking notes on a call. Quit anyway?"), yes: String(localized: "Quit"))
        else { return .terminateCancel }
        Task {
            await stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Whether an update may be installed, which quits the app: asked while a call is recorded.
    /// After a yes the caller ends the recording (`stop`) before it installs, so that the quit
    /// has nothing left to ask.
    func allowsInstalling() -> Bool {
        guard notetaker.isRecording, !isStopping else { return true }
        return Self.asks(String(localized: "SpeechText is taking notes on a call. Install the update anyway?"),
                         yes: String(localized: "Install and Relaunch"))
    }

    /// Never from a `Task` or a block on the main queue: the alert's own run loop does not go on
    /// with that queue there, and the shortcuts' presses, which come through it, would wait for
    /// the answer.
    private static func asks(_ question: String, yes: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = question
        alert.informativeText = String(localized: "The recording ends, and what was recorded is kept.")
        alert.addButton(withTitle: yes)
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Whether the quit being handled comes from the login session ending: its event says why
    /// (`kAEQuitReason`, AERegistry.h), and an ordinary quit's does not.
    private static var isSessionEnding: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let key = AEKeyword(kAEQuitReason)
        guard let reason = event?.attributeDescriptor(forKeyword: key) ?? event?.paramDescriptor(forKeyword: key) else { return false }
        return [kAEReallyLogOut, kAERestart, kAEShutDown].contains { OSType($0) == reason.enumCodeValue }
    }
}
