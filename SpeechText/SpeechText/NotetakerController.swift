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
/// and everything the Notetaker does in the app goes through it: the menu's items, its page in the
/// main window, its category in Settings, the strip, the launch recovery, the questions and the sleep observer are all
/// asked of an optional that is nil.
@MainActor @Observable
final class NotetakerController {
    let notetaker: Notetaker
    /// Where the two files of a scripted call are put by hand: with both there they are the call,
    /// and nothing real is recorded (`ScriptedCallSource.isSetUp`). Never made by the app.
    private let scripted: URL
    /// The user has asked for the end already, so a quit right after it asks nothing.
    @ObservationIgnored private var isStopping = false

    /// Nil until it was looked at, so that nothing is called missing before anyone has looked.
    private(set) var folderStatus: NotesFolderStatus?
    private(set) var isMoving = false

    /// Whether a call is being recorded, for a view: `Notetaker.isRecording` as `refresh` last saw
    /// it, since a session that ends by itself is not observable.
    private(set) var isRecording = false
    /// Told when that changes, whoever ended the recording: for the menu bar icon.
    @ObservationIgnored var recordingChanged: () -> Void = {}

    static func ifSwitchedOn() -> NotetakerController? {
        UserDefaults.standard.bool(forKey: SettingsKeys.notetaker) ? NotetakerController() : nil
    }

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(E2EMode.supportFolderName, isDirectory: true)
            .appendingPathComponent("Notetaker", isDirectory: true)
        notetaker = Notetaker(support: support, encoder: AACCallEncoder(), hears: { CallEngine.current(Self.settings.engine).hearing },
                              hearsAgain: { CallEngine.hearing(again: $0) })
        page = NotetakerPageModel(notetaker, folder: { Self.settings.folder })
        callPage = CallPageModel(page, folder: { Self.settings.folder }, yourName: { Self.settings.yourName })
        summaries = CallSummaries(notetaker, support: support, model: CallSummaryModel.current,
                                  settings: { CallSummarySettings { UserDefaults.standard.object(forKey: $0) } }, yourName: { Self.settings.yourName }, turn: {
            // Asked again and again and not observed: it changes with several things, and nobody is kept
            // waiting by a quarter of a second between two pieces that take the better part of a minute.
            while AppState.current?.isDictatingOrEditing == true { try? await Task.sleep(for: .milliseconds(250)) }
        })
        scripted = support.appendingPathComponent("Scripted", isDirectory: true)
        notetaker.linesCame = { [weak self] outcome in
            guard let self else { return }
            if let outcome { page.saved(notetaker.asItIs(outcome)) }
            readCalls()
        }
        // With no queue the block runs where the notification is posted, before the post
        // returns, and the Mac waits for that before it sleeps: so the stop is made here, on the
        // main thread, the one place it may hold it up. Anything handed on would run after waking.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.callPage.player.pause()
                guard self.notetaker.isRecording else { return }
                dlog("Notetaker", "the Mac is going to sleep, ending the recording")
                self.notetaker.stopBeforeSleep()
                self.refresh()
            }
        }
        summaries.ended = { [weak self] in
            self?.readCalls()
            await self?.callPage.isRead()
        }
        watchWhoListens()
        dlog("Notetaker", "switched on")
    }

    /// Keeps a call's recording from being played while the app listens, since the microphone would
    /// hear the loudspeakers. `AppState.isHoldingWords` says so from the first moment of a
    /// dictation, plain or AI, and of an edit, through their pauses and to their end; for as long as
    /// the Record Window is open, whose engine is its own; and of a call being recorded. Each says
    /// so before its microphone is opened, which is off the main thread, so a turn of the run loop
    /// later is soon enough.
    private func watchWhoListens() {
        holdBack(withObservationTracking { isListening } onChange: { [weak self] in
            // Told before the change is made.
            Task { @MainActor in self?.watchWhoListens() }
        })
    }

    /// The call is asked of its own notetaker, since the app's state has this controller only after
    /// the first look.
    private var isListening: Bool { notetaker.isRecording || AppState.current?.isHoldingWords == true }

    private func holdBack(_ isHeldBack: Bool) {
        if callPage.isHeldBack != isHeldBack { callPage.isHeldBack = isHeldBack }
    }

    /// Saves what a crash, a quit or a full disk left in a journal. Nobody waits for it, and it
    /// says nothing: a strip at every launch for a call that is still in the way would be about
    /// something the user was told when it happened.
    func recover() {
        Task(priority: .utility) {
            _ = await notetaker.recover(choices: await Self.choices(Self.settings))
            readCalls()
            _ = await countedCalls()
        }
    }

    /// The calls Usage counts. Reading them lets go of those that History's setting does not keep, as
    /// History lets go of its dictations: so it is asked for at launch and when that setting changes
    /// too. Off the main thread, since each call is a file.
    func countedCalls() async -> [CallUse] {
        await Self.calls(in: notetaker.ledger, kept: TranscriptionHistory.shared.retention)
    }

    private nonisolated static func calls(in ledger: CallLedger, kept retention: HistoryRetention) async -> [CallUse] {
        ledger.calls(kept: retention)
    }

    // MARK: A call

    /// *Take Notes*, in the menu and on the page: what could not be started is said in a notice.
    func takeNotes() async {
        // From the click on, however long the question takes: the call's microphone would hear it.
        callPage.player.pause()
        do {
            try await start()
        } catch CallStartError.nothingToRecord {
            AppState.current?.showStatus(icon: "waveform.slash", title: String(localized: "Nothing to record"),
                                         detail: String(localized: "SpeechText couldn't open your microphone or this Mac's sound. Check its permissions in System Settings › Privacy & Security."),
                                         tint: .orange, duration: 8)
        } catch {
            let detail = switch (error as? CallStartError, CallTrouble(writing: error)) {
            case (.recording?, _): String(localized: "A call is being recorded already.")
            case (_, .diskFull): String(localized: "This Mac's disk is full.")
            default: String(localized: "SpeechText couldn't make the recording's files on this Mac.")
            }
            AppState.current?.showStatus(icon: "exclamationmark.triangle.fill", title: String(localized: "Couldn't start taking notes"),
                                         detail: detail, tint: .orange, duration: 8)
        }
    }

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
        let app: String, microphone: CallAudioSource, sound: CallAudioSource
        var captures: [CallTrackCapture] = []
        if ScriptedCallSource.isSetUp(in: scripted) {
            dlog("Notetaker", "a scripted call: both of its files are there")
            app = "Scripted call"
            (microphone, sound) = (ScriptedCallSource(.microphone, in: scripted), ScriptedCallSource(.call, in: scripted))
        } else {
            app = await Self.callName()
            let choice = MicrophoneChoice(stored: UserDefaults.standard.string(forKey: SettingsKeys.microphone) ?? "")
            captures = [CallTrackCapture(.microphone, device: CallMicrophone(choice)), CallTrackCapture(.call, device: MacSound())]
            (microphone, sound) = (captures[0], captures[1])
        }
        guard let call = try await notetaker.start(app: app, settings: { Self.settings }, consents: consents, microphone: microphone, call: sound)
        else { return }
        self.captures = captures
        recording = call
        endWatch = CallEndWatch()
        // As a dictation's start does: loaded by the time the first line is cut.
        let engine = CallEngine.current(Self.settings.engine)
        if engine.id == .local, engine.lack == nil { LocalSTT.prewarm(engine.modelID) }
        page.took(call)
        refresh()
        Task {
            // The list has the note's place from the folder, so it is read once the note is there.
            await call.notesWritten()
            readCalls()
        }
        Task {
            let outcome = await notetaker.outcome(of: call)
            dlog("Notetaker", "the call is \(outcome.state), trouble: \(outcome.trouble.map { "\($0)" } ?? "none")")
            // Its last line may have come already.
            page.saved(notetaker.asItIs(outcome))
            refresh()
            readCalls()
            await land(call, outcome)
        }
    }

    /// Off the main thread, as everything that asks Core Audio: it may take its time to answer.
    private nonisolated static func callName() async -> String { CallApps.name(AudioProcesses.all()) }

    func stop(_ ending: CallEnding = .asked) async {
        isStopping = true
        refresh()
        await notetaker.stop(ending)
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
    /// What `recording` is recorded with, to ask whether it is heard; none for a scripted call.
    @ObservationIgnored private var captures: [CallTrackCapture] = []
    /// Whether the app that holds the call still does; a scripted call has none.
    @ObservationIgnored private var endWatch = CallEndWatch()
    @ObservationIgnored private var isLookingForEnd = false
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
            CallBanner(callName: call.name, ending: call.ending ?? .asked, outcome: outcome, callFolder: call.chosenFolder,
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
        let choices = await Self.choices(settings)
        // What was seen is of the folder chosen now, which may be another by then.
        let isThere = folderStatus?.isThere == true && settings.folder == Self.settings.folder
        outcome = await notetaker.placed(outcome, of: call, folder: isThere ? settings.folder : nil, choices: choices)
        await look()
        // Nothing is waited for from here, so no move can come between.
        outcome = notetaker.asItIs(outcome)
        page.saved(outcome)
        // A line the user closed meanwhile is not shown again.
        if isEarly, banners.banner(for: outcome.id) == nil {
            readCalls()
            return
        }
        ended[outcome.id] = Ended(call: call, outcome: outcome)
        banners.show(says(outcome, false), for: outcome.id)
        refresh()
        readCalls()
    }

    /// Ends a call's wait for its engine, which was asked about (`CallWaitNotice`).
    func finish(_ id: UUID) async {
        do {
            try await notetaker.finish(id, choices: await Self.choices(Self.settings))
        } catch {
            dlog("Notetaker", "a call that waits could not be finished (\((error as NSError).code))", level: .error)
            AppState.current?.showStatus(icon: "exclamationmark.triangle.fill", title: String(localized: "Couldn't finish this call"),
                                         detail: String(localized: "SpeechText couldn't write its note. Check that your notes folder is available, then try again."),
                                         tint: .orange, duration: 8)
        }
        readCalls()
    }

    private func press(_ button: CallBanner.Button) {
        let id = banners.shownID
        switch button {
        case .pause: change { $0.pause() }
        case .resume: change { $0.resume() }
        case .stop: Task { await stop() }
        case .keepRecording:
            endWatch.keep()
            change { $0.goesOn() }
            refresh()
        case .open:
            if let note = id.flatMap({ banners.banner(for: $0)?.note }) { Self.open(note) }
            id.map(close)
        case .chooseFolder: chooseFolder()
        case .tryAgain: if let id { Task { await tryAgain(id) } }
        case .close: id.map(close)
        case .openSettings: NSWorkspace.shared.open(Self.soundSettings)
        }
    }

    /// System Settings › Privacy & Security › Screen & System Audio Recording, at its second list,
    /// *System Audio Recording Only*. The anchor is in the Privacy & Security extension's binary
    /// (macOS 27.0.1, 2026-12-17) beside `Privacy_Microphone`, which works, and is yet to be tried.
    private static let soundSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!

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
        banners.show(CallBanner(state: .saving, callName: asked.call.name), for: id)
        page.took(asked.call)
        refresh()
        var found = await notetaker.recover(choices: await Self.choices(Self.settings))
        // Left out when it is being worked on already: still as it was, then.
        if !found.contains(where: { $0.id == id }) { found.append(asked.outcome) }
        for outcome in found {
            if let call = ended[outcome.id]?.call { await land(call, outcome) }
        }
    }

    /// With the app that opens Markdown on this Mac; shown in the Finder when there is none.
    static func open(_ note: URL) {
        NSWorkspace.shared.open(note, configuration: NSWorkspace.OpenConfiguration()) { @Sendable _, error in
            guard error != nil else { return }
            Task { @MainActor in NSWorkspace.shared.activateFileViewerSelecting([note]) }
        }
    }

    // MARK: The strip

    @ObservationIgnored private var strip: NotetakerStripPanel?
    @ObservationIgnored private var ticker: Timer?

    /// Asks what records and plays, off the main thread as everything that asks Core Audio, and goes by
    /// what that says of the call's end (docs/decisions.md › The end of a call is asked about).
    private func lookForEnd(of call: CallSession) {
        guard !isLookingForEnd, !captures.isEmpty else { return }
        isLookingForEnd = true
        Task {
            let processes = await Task.detached(priority: .utility) { AudioProcesses.all() }.value
            isLookingForEnd = false
            guard recording === call, !isStopping else { return }
            let now = CallClock.system.hostTime(), before = endWatch.endedAt
            endWatch.look(processes, at: now)
            switch (before, endWatch.endedAt) {
            case (nil, let time?):
                dlog("Notetaker", "the call seems to be over since \(Int(now - time)) s")
                presses.async { call.seemsOver(since: time) }
            case (_?, nil):
                dlog("Notetaker", "the call goes on after all")
                presses.async { call.goesOn() }
            default: break
            }
            if endWatch.verdict(at: now) == .over { await stop(.callEnded) } else if (before == nil) != (endWatch.endedAt == nil) { refresh() }
        }
    }

    /// Has the strip show what there is to show now. Everything that changes that calls it, and
    /// while the strip is up so does a timer, once a second: for the time recorded, for a
    /// recording that ended by itself, and for a strip something has come to stand on.
    private func refresh() {
        page.refresh(stopping: isStopping ? recording : nil)
        if let call = recording {
            if call.phase != .ended { lookForEnd(of: call) }
            let banner = CallBanner(callName: call.name, phase: call.phase, recorded: call.recorded, isStopping: isStopping,
                                    ending: call.ending, unheard: call.missing.union(captures.filter(\.isUnheard).map(\.track)),
                                    lines: notetaker.linesTrouble(of: call), sent: call.sent,
                                    end: endWatch.verdict(at: CallClock.system.hostTime()))
            if call.phase == .ended {
                (recording, captures) = (nil, [])
                banners.show(underWay: nil)
                banners.show(banner, for: call.start.id)
            } else {
                banners.show(underWay: banner)
            }
        }
        banners.leaveInTime(Date(), isUp: consent == nil, pointerIsOn: strip?.frame.contains(NSEvent.mouseLocation) == true)
        ended = ended.filter { banners.banner(for: $0.key) != nil }

        // The engine as it is now, which Settings may change while the question stands.
        if let shown = consent != nil ? NotetakerStrip.consent(CallEngine.current(Self.settings.engine).line) : banners.shown.map(NotetakerStrip.banner) {
            let panel = strip ?? NotetakerStripPanel()
            strip = panel
            panel.show(shown, press: { [weak self] in self?.press($0) }, answer: { [weak self] in self?.answer($0) })
        } else {
            strip?.close()
            strip = nil
        }
        tick(strip != nil)
        if isRecording != notetaker.isRecording {
            isRecording.toggle()
            // A session that ended by itself is not observed (`watchWhoListens`).
            holdBack(isListening)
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
    /// The same for the first-use screen, whose own button waits while the strip asks: the question
    /// is being answered there.
    private(set) var asksConsent = false

    /// Asks the user to tell the others (decision 35); when, and what waits for it, is
    /// `Notetaker.start`'s. *Cancel* stores nothing.
    private func consents() async -> Bool {
        let agreed = await withCheckedContinuation {
            consent = $0
            asksConsent = true
            refresh()
        }
        guard agreed else { return false }
        giveConsent()
        Task { refresh() }
        return true
    }

    /// The button was pressed, on the strip or on the first-use screen.
    func giveConsent() { UserDefaults.standard.set(true, forKey: SettingsKeys.consentGiven) }

    private func answer(_ agreed: Bool) {
        consent?.resume(returning: agreed)
        consent = nil
        asksConsent = false
        refresh()
    }

    // MARK: The page

    /// What the page shows, and when it is read.
    let page: NotetakerPageModel
    /// The one call that is open on it, if any, and the player of its recording.
    let callPage: CallPageModel
    /// The calls' summaries, on a page or not.
    let summaries: CallSummaries

    /// The views that show the page now. A closed window's may say it is gone only after the next
    /// window's has come.
    @ObservationIgnored private var pagesInSight: Set<UUID> = []

    /// The page came into sight or went out of it, in the view `view`.
    func pageIsOpen(_ isOpen: Bool, in view: UUID) {
        #if DEBUG
        guard !isPosing else { return }
        #endif
        if isOpen { pagesInSight.insert(view) } else { pagesInSight.remove(view) }
        guard page.isOpen == pagesInSight.isEmpty else { return }
        page.isOpen = isOpen
        if isOpen { Task { await lookForPage() } } else { callPage.close() }
    }

    /// Reads the page anew, if it is open, whenever a call starts, ends, is saved or is moved.
    func readCalls() {
        guard page.isOpen else { return }
        page.read()
        callPage.read()
        Task { await lookForPage() }
    }

    /// The same as the page comes into sight in any way, which several notices may tell of at once:
    /// a reading of the list that is under way will do.
    func readCallsIfIdle() { if page.isReading { callPage.read() } else { readCalls() } }

    /// The page's look at the folder for the rows it shares with Settings. One without an answer
    /// says nothing of the folder, which Settings and a call ask for themselves.
    private func lookForPage() async {
        let settings = Self.settings, seen = await Notetaker.lookForPage(settings)
        let waiting = Set(await notetaker.waitingNotes().map(\.id))
        guard settings.folder == Self.settings.folder, let seen = seen ?? folderStatus.map({ ($0.isThere, $0.isWritable, $0.style) }) else { return }
        folderStatus = NotesFolderStatus(isThere: seen.0, isWritable: seen.1, style: seen.2, waiting: waiting, after: folderStatus)
    }

    #if DEBUG
    /// For `scripts/window-snapshots.sh`: what the page shows, made up, with nothing read and no
    /// call recorded. Nil goes back to what there is, and a page still in sight is not read either.
    @ObservationIgnored private var isPosing = false
    func pose(_ pose: (status: NotesFolderStatus, listing: CallListing?, inHand: [CallInHand])?) {
        isPosing = pose != nil
        pagesInSight = []
        page.isOpen = false
        folderStatus = pose?.status
        page.pose(pose?.listing, pose?.inHand ?? [])
        isRecording = pose?.inHand.contains { $0.state == .recording } == true
    }
    #endif

    // MARK: The notes folder

    static var settings: NotetakerSettings { NotetakerSettings { UserDefaults.standard.object(forKey: $0) } }

    /// Off the main thread and for no longer than `Notetaker.folderPatience`, as everything that
    /// asks the folder: it may be on a server that does not answer.
    private static func choices(_ settings: NotetakerSettings) async -> NoteChoices {
        let style = await Notetaker.look(settings).style
        return settings.choices(folderStyle: style)
    }

    /// Looks at the folder and at the notes that wait, for Settings.
    func look() async {
        let settings = Self.settings, (isThere, isWritable, style) = await Notetaker.look(settings)
        let waiting = Set(await notetaker.waitingNotes().map(\.id))
        // Another folder may have been chosen, and answered, while this one took its time.
        guard settings.folder == Self.settings.folder else { return }
        folderStatus = NotesFolderStatus(isThere: isThere, isWritable: isWritable, style: style, waiting: waiting, after: folderStatus)
    }

    @ObservationIgnored private var picker: NSOpenPanel?

    /// Asks for the notes folder: a sheet on the window it was asked in, or from the strip a panel of its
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
        // What was seen of the folder before says nothing of this one.
        folderStatus = nil
        UserDefaults.standard.set(folder.path, forKey: SettingsKeys.notesFolder)
        dlog("Notetaker", "a notes folder was chosen, the first: \(takesNotes)")
        Task {
            if takesNotes { await moveWaitingNotes() } else { await look() }
            readCalls()
        }
    }

    func moveWaitingNotes() async {
        let settings = Self.settings
        guard let folder = settings.folder, !isMoving else { return }
        isMoving = true
        await look()
        let choices = await Self.choices(settings)
        // A folder that does not answer would hold every move after this one, and one that is
        // away has refused nothing. Nor is one moved into that is no longer the chosen one.
        let moved = folderStatus?.isThere == true && folder == Self.settings.folder
            ? await notetaker.moveWaitingNotes(to: folder, choices: choices)
            : Notetaker.Moved()
        await look()
        isMoving = false
        if var status = folderStatus {
            status.tried(moved)
            folderStatus = status
        }
        banners.moved(moved.notes, folderIsThere: folderStatus?.isThere == true)
        refresh()
        readCalls()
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
