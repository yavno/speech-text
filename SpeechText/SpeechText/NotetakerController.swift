// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SpeechTextCore

/// The Notetaker in the running app: what starts a call's recording, what the strip on the
/// screen says of it, and what ends one that the user did not — a quit, an update, the Mac going
/// to sleep. How a call is recorded, saved and recovered is `Notetaker`'s, and what the strip
/// says and asks is `CallBanner`'s, both in SpeechTextCore.
///
/// There is one only with the hidden switch on (`SettingsKeys.notetaker`), read once at launch,
/// and everything the Notetaker does in the app goes through it: the menu's items, its category
/// in Settings, the strip, the launch recovery, the questions and the sleep observer are all
/// asked of an optional that is nil.
@MainActor @Observable
final class NotetakerController {
    let notetaker: Notetaker
    /// Where the two files of a scripted call are put by hand (`ScriptedCallSource`), since
    /// there is no capture of a real one yet. Never made by the app.
    private let scripted: URL
    /// The user has asked for the end already, so a quit right after it asks nothing.
    @ObservationIgnored private var isStopping = false

    /// Nil until it was looked at, so that nothing is called missing before anyone has looked.
    private(set) var folderStatus: NotesFolderStatus?
    private(set) var isMoving = false

    /// Told when a call begins or ends being recorded, whoever ended it: for the menu bar icon.
    @ObservationIgnored var recordingChanged: () -> Void = {}
    @ObservationIgnored private var wasRecording = false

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
                guard let self, self.notetaker.isRecording else { return }
                dlog("Notetaker", "the Mac is going to sleep, ending the recording")
                self.notetaker.stopBeforeSleep()
                self.refresh()
            }
        }
        dlog("Notetaker", "switched on")
    }

    /// Saves what a crash, a quit or a full disk left in a journal. Nobody waits for it, and it
    /// says nothing: a strip at every launch for a call that is still in the way would be about
    /// something the user was told when it happened.
    func recover() {
        Task(priority: .utility) { _ = await notetaker.recover(choices: await Self.choices(Self.settings)) }
    }

    // MARK: A call

    /// Records a call, once the user has been asked to tell the others where that is due. Throws
    /// when nothing could be recorded; a *Cancel* is no error.
    ///
    /// From the click on there is one start, however long its question or its folder takes: a
    /// second click while it is under way does nothing.
    func start() async throws {
        guard !isStarting else { return }
        isStarting = true
        defer {
            isStarting = false
            refresh()
        }
        // Runs once the start waits for its folder: the icon is red from there.
        Task { refresh() }
        guard let call = try await notetaker.start(
            app: "Scripted call", settings: { Self.settings }, consents: consents,
            microphone: ScriptedCallSource(.microphone, in: scripted), call: ScriptedCallSource(.call, in: scripted))
        else { return }
        recording = call
        refresh()
        Task {
            let outcome = await notetaker.outcome(of: call)
            dlog("Notetaker", "the call is \(outcome.state), trouble: \(outcome.trouble.map { "\($0)" } ?? "none")")
            refresh()
            await land(call, outcome)
        }
    }

    func stop() async {
        isStopping = true
        refresh()
        await notetaker.stop()
        isStopping = false
        refresh()
    }

    /// A call that has ended, for as long as the strip has a line about it.
    private struct Ended {
        var call: CallSession
        var outcome: CallOutcome
    }

    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var recording: CallSession?
    @ObservationIgnored private var ended: [UUID: Ended] = [:]
    @ObservationIgnored private var banners = CallBanners()
    /// Pauses and resumes, one after the other and off the main thread: each waits for the
    /// journal's disk (`CallSession.pause`).
    @ObservationIgnored private let presses = DispatchQueue(label: "SpeechText.NotetakerController.presses", qos: .userInitiated)

    /// What became of a call goes on the strip, with its note where it is by then.
    private func land(_ call: CallSession, _ outcome: CallOutcome) async {
        let settings = Self.settings
        var outcome = outcome
        // A second attempt at saving it knows nothing of how the recording went.
        outcome.trouble = call.trouble
        await look()
        // Its own move is no wait to speak of; somebody else's may be, and the line does not wait.
        let says = { (outcome: CallOutcome, isMoving: Bool) in
            CallBanner(callName: Self.callName(call), ending: call.ending ?? .asked, outcome: outcome, callFolder: call.chosenFolder,
                       folder: Self.settings.folder, folderIsThere: self.folderStatus?.isThere == true,
                       folderWasLate: call.beganWithoutItsFolder, isMoving: isMoving)
        }
        let first = says(outcome, notetaker.isMoving)
        let isEarly = first.state == .waitsToMove
        ended[outcome.id] = Ended(call: call, outcome: outcome)
        if isEarly {
            banners.show(first, for: outcome.id)
            refresh()
        }
        outcome = await notetaker.placed(outcome, of: call, folder: folderStatus?.isThere == true ? settings.folder : nil,
                                         choices: await Self.choices(settings))
        await look()
        // Nothing is waited for from here, so no move can come between.
        outcome = notetaker.asItIs(outcome)
        // A line the user closed meanwhile is not shown again.
        if isEarly, banners.banner(for: outcome.id) == nil { return }
        ended[outcome.id] = Ended(call: call, outcome: outcome)
        banners.show(says(outcome, false), for: outcome.id)
        refresh()
    }

    private static func callName(_ call: CallSession) -> String { call.start.title ?? call.start.app }

    private func press(_ button: CallBanner.Button) {
        let id = banners.shownID
        switch button {
        case .pause: change { $0.pause() }
        case .resume: change { $0.resume() }
        case .stop: Task { await stop() }
        case .open:
            if let note = id.flatMap({ banners.banner(for: $0)?.note }) { Self.open(note) }
            id.map(close)
        case .chooseFolder: chooseFolder()
        case .tryAgain: if let id { Task { await tryAgain(id) } }
        case .close: id.map(close)
        }
    }

    private func change(_ press: @escaping @Sendable (CallSession) -> Void) {
        guard let call = recording else { return }
        presses.async {
            press(call)
            Task { @MainActor in self.refresh() }
        }
    }

    private func close(_ id: UUID) {
        banners.close(id)
        refresh()
    }

    /// The journals on the disk are gone through again, as at launch, so another call still owed
    /// its file may be saved by the way.
    private func tryAgain(_ id: UUID) async {
        guard let asked = ended[id] else { return }
        banners.show(CallBanner(state: .saving, callName: Self.callName(asked.call)), for: id)
        refresh()
        var found = await notetaker.recover(choices: await Self.choices(Self.settings))
        // Left out when it is being worked on already: still as it was, then.
        if !found.contains(where: { $0.id == id }) { found.append(asked.outcome) }
        for outcome in found {
            if let call = ended[outcome.id]?.call { await land(call, outcome) }
        }
    }

    /// With the app that opens Markdown on this Mac; shown in the Finder when there is none.
    private static func open(_ note: URL) {
        NSWorkspace.shared.open(note, configuration: NSWorkspace.OpenConfiguration()) { @Sendable _, error in
            guard error != nil else { return }
            Task { @MainActor in NSWorkspace.shared.activateFileViewerSelecting([note]) }
        }
    }

    // MARK: The strip

    @ObservationIgnored private var strip: NotetakerStripPanel?
    @ObservationIgnored private var ticker: Timer?

    /// Has the strip show what there is to show now. Everything that changes that calls it, and
    /// while the strip is up so does a timer, once a second: for the time recorded, for a
    /// recording that ended by itself, and for a strip something has come to stand on.
    private func refresh() {
        if let call = recording {
            let banner = CallBanner(callName: Self.callName(call), phase: call.phase, recorded: call.recorded, isStopping: isStopping,
                                    ending: call.ending)
            if call.phase == .ended {
                recording = nil
                banners.show(underWay: nil)
                banners.show(banner, for: call.start.id)
            } else {
                banners.show(underWay: banner)
            }
        }
        banners.leaveInTime(Date(), isUp: consent == nil, pointerIsOn: strip?.frame.contains(NSEvent.mouseLocation) == true)
        ended = ended.filter { banners.banner(for: $0.key) != nil }

        if let shown = consent != nil ? NotetakerStrip.consent : banners.shown.map(NotetakerStrip.banner) {
            let panel = strip ?? NotetakerStripPanel()
            strip = panel
            panel.show(shown, press: { [weak self] in self?.press($0) }, answer: { [weak self] in self?.answer($0) })
        } else {
            strip?.close()
            strip = nil
        }
        tick(strip != nil)
        if wasRecording != notetaker.isRecording {
            wasRecording.toggle()
            recordingChanged()
        }
    }

    private func tick(_ ticks: Bool) {
        guard ticks != (ticker != nil) else { return }
        ticker?.invalidate()
        ticker = nil
        guard ticks else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // An open menu runs the loop in a mode of its own, which a scheduled timer is not in.
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    // MARK: Consent

    /// Whoever waits for the button; not nil exactly while the strip asks.
    @ObservationIgnored private var consent: CheckedContinuation<Bool, Never>?

    /// Asks the user to tell the others (decision 35); when, and what waits for it, is
    /// `Notetaker.start`'s. *Cancel* stores nothing.
    private func consents() async -> Bool {
        let agreed = await withCheckedContinuation {
            consent = $0
            refresh()
        }
        guard agreed else { return false }
        UserDefaults.standard.set(true, forKey: SettingsKeys.consentGiven)
        Task { refresh() }
        return true
    }

    private func answer(_ agreed: Bool) {
        consent?.resume(returning: agreed)
        consent = nil
        refresh()
    }

    // MARK: The notes folder

    private static var settings: NotetakerSettings { NotetakerSettings { UserDefaults.standard.object(forKey: $0) } }

    /// Off the main thread and for no longer than `Notetaker.folderPatience`, as everything that
    /// asks the folder: it may be on a server that does not answer.
    private static func choices(_ settings: NotetakerSettings) async -> NoteChoices {
        let style = await Notetaker.look(settings).style
        return settings.choices(folderStyle: style)
    }

    /// Looks at the folder and at the notes that wait, for Settings.
    func look() async {
        let (isThere, style) = await Notetaker.look(Self.settings)
        let waiting = Set(await notetaker.waitingNotes().map(\.id))
        folderStatus = NotesFolderStatus(isThere: isThere, style: style, waiting: waiting, after: folderStatus)
    }

    @ObservationIgnored private var picker: NSOpenPanel?

    /// Asks for the notes folder: a sheet on Settings' window, or from the strip a panel of its
    /// own, after which the app the user was in has the front again.
    func chooseFolder(in window: NSWindow? = nil) {
        if let picker {
            // Asked for again, it is behind whatever the user went to meanwhile.
            NSApp.activate(ignoringOtherApps: true)
            (picker.sheetParent ?? picker).makeKeyAndOrderFront(nil)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = Self.settings.folder
        panel.message = String(localized: "Choose the folder for your call notes.")
        panel.prompt = String(localized: "Choose")
        picker = panel
        let front = NSWorkspace.shared.frontmostApplication
        let chosen: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            self?.picker = nil
            if window == nil, let front, front != .current { front.activate() }
            guard response == .OK, let url = panel.url else { return }
            self?.use(url)
        }
        // Neither runs the loop in a mode of its own, as `runModal` would: the shortcuts and the
        // recording's time go on while it is open.
        if let window {
            panel.beginSheetModal(for: window, completionHandler: chosen)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            panel.begin(completionHandler: chosen)
        }
    }

    /// The first folder ever chosen is what the notes that wait were waiting for, so they go
    /// there. Another one later moves nothing by itself: what waits then, waits because a folder
    /// was away, and Settings offers the move.
    private func use(_ folder: URL) {
        let takesNotes = Self.settings.nextFolderTakesWaitingNotes
        UserDefaults.standard.set(folder.path, forKey: SettingsKeys.notesFolder)
        dlog("Notetaker", "a notes folder was chosen, the first: \(takesNotes)")
        Task { if takesNotes { await moveWaitingNotes() } else { await look() } }
    }

    func moveWaitingNotes() async {
        let settings = Self.settings
        guard let folder = settings.folder, !isMoving else { return }
        isMoving = true
        await look()
        // A folder that does not answer would hold every move after this one, and one that is
        // away has refused nothing.
        let moved = folderStatus?.isThere == true
            ? await notetaker.moveWaitingNotes(to: folder, choices: await Self.choices(settings))
            : Notetaker.Moved()
        await look()
        isMoving = false
        if var status = folderStatus {
            status.tried(moved)
            folderStatus = status
        }
        banners.moved(moved.notes, folderIsThere: folderStatus?.isThere == true)
        refresh()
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
