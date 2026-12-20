// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import SpeechTextCore

// MARK: - The Notetaker page

/// The main window's Notetaker, with its switch on: the first-use screen for someone who has chosen
/// no notes folder, the calls for everyone else, and in their place the one that was opened
/// (`CallPageView`). What it shows is `NotetakerPage`'s and the rows `ListedCall`'s, both in
/// SpeechTextCore; it writes nothing into the folder.
struct NotetakerPageView: View {
    let notetaker: NotetakerController
    /// Opens Settings › Notetaker.
    let openSettings: () -> Void
    /// Opens Settings where AI Rewrite's model is picked.
    let openModels: () -> Void
    /// Decided as the page opens and not again: choosing the folder on the screen would take the
    /// screen away under the user's eyes.
    @State private var isFirstUse: Bool
    @State private var id = UUID()

    init(notetaker: NotetakerController, openSettings: @escaping () -> Void, openModels: @escaping () -> Void) {
        (self.notetaker, self.openSettings, self.openModels) = (notetaker, openSettings, openModels)
        _isFirstUse = State(initialValue: NotetakerPage.opensOnFirstUse(NotetakerController.settings))
    }

    var body: some View {
        let call = notetaker.callPage.page
        ZStack {
            // It stays under the call that was opened from it, so that the way back leads to where
            // it was, and out of everyone's reach there.
            list
                .opacity(call == nil ? 1 : 0)
                .allowsHitTesting(call == nil)
                .disabled(call != nil)
                .accessibilityHidden(call != nil)
            if let call {
                let heldBack = notetaker.callPage.isHeldBack ? AppState.current?.holdingWordsHelp ?? Text(verbatim: "") : nil
                let wait = call.id.flatMap { id in
                    notetaker.notetaker.waits[id].map { wait in CallWaitNotice(wait: wait) { Task { await notetaker.finish(id) } } }
                }
                CallPageView(model: notetaker.callPage, summaries: notetaker.summaries, page: call, heldBack: heldBack, wait: wait,
                             openNote: NotetakerController.open, openModels: openModels)
            }
        }
        .onAppear { notetaker.pageIsOpen(true, in: id) }
        .onDisappear { notetaker.pageIsOpen(false, in: id) }
        // `onDisappear` does not fire when the window is closed.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if note.object is MainWindow { notetaker.pageIsOpen(false, in: id) }
        }
        // Back from another of the app's own windows, the Dock, or another app, where a note may have
        // been edited or thrown away; and a drive plugged in.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if note.object is MainWindow { notetaker.readCallsIfIdle() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in notetaker.readCallsIfIdle() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in notetaker.readCallsIfIdle() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in notetaker.readCallsIfIdle() }
    }

    private var list: some View {
        ScrollView {
            Group {
                if isFirstUse {
                    NotetakerFirstUse(notetaker: notetaker, openSettings: openSettings) { isFirstUse = false }
                } else { NotetakerCalls(notetaker: notetaker) }
            }
            .frame(maxWidth: HomeView.columnWidth, alignment: .leading)
            .padding(.horizontal, 48)
            .padding(.top, 32)
            .padding(.bottom, 44)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.automatic)
    }
}

/// The folder's row and the one of the notes that wait, on the page's grey panel.
private struct NotetakerFolderPanel: View {
    let notetaker: NotetakerController
    var showsFolder = true
    /// What the choice means, which the first-use screen says under it.
    var styleDetail: LocalizedStringKey?

    var body: some View {
        let status = notetaker.folderStatus
        let waits = status?.waiting.isEmpty == false
        MainPanel(padding: EdgeInsets(top: 3, leading: 18, bottom: 3, trailing: 18)) {
            VStack(alignment: .leading, spacing: 0) {
                if showsFolder {
                    NotesFolderRow(notetaker: notetaker) { NSApp.windows.first { $0 is MainWindow } }
                    if let styleDetail {
                        SettingsDivider()
                        SettingsRow(title: "Note style", detail: styleDetail)
                    }
                    if waits { SettingsDivider() }
                }
                if waits, let status { WaitingNotesRow(notetaker: notetaker, status: status) }
            }
        }
    }
}

// MARK: - First use

/// What has to be known before the first call, on one page: where the notes go, that the others
/// have to be told, and who is sent what is said. The permission for the call's sound is asked for by
/// the first call itself, until this screen has a step for it.
private struct NotetakerFirstUse: View {
    let notetaker: NotetakerController
    let openSettings: () -> Void
    let finish: () -> Void
    @AppStorage(SettingsKeys.notesFolder) private var folder = ""
    @AppStorage(SettingsKeys.noteStyle) private var style = ""
    @AppStorage(SettingsKeys.consentGiven) private var consentGiven = false
    @State private var copied = false

    private var settings: NotetakerSettings {
        let stored = [SettingsKeys.notesFolder: folder, SettingsKeys.noteStyle: style]
        return NotetakerSettings { stored[$0] }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            MainPageTitle(.notetaker)
            VStack(alignment: .leading, spacing: 12) {
                MainSectionHeader("Where notes go")
                NotetakerFolderPanel(notetaker: notetaker, styleDetail: settings.styleDetail(notetaker.folderStatus))
            }
            VStack(alignment: .leading, spacing: 12) {
                MainSectionHeader(Text(verbatim: CallConsentWords.title))
                consent
            }
            NotetakerSpeechLine(openSettings: openSettings)
            Button("Start Using Notetaker", action: finish)
                .buttonStyle(SetupButtonStyle(kind: .primary))
                .disabled(settings.folder == nil)
                .help(settings.folder == nil ? Text("Choose a folder first.") : Text(verbatim: ""))
                .padding(.leading, 4)
        }
    }

    /// The strip's question, in its words. Its own button starts the recording; here there is none
    /// to start, so this one says the half that it does.
    private var consent: some View {
        MainPanel(padding: EdgeInsets(top: 16, leading: 18, bottom: 16, trailing: 18)) {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: CallConsentWords.detail)
                    .font(.system(size: 13))
                    .foregroundStyle(MainColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Text(verbatim: CallConsentWords.sentence)
                        .font(.system(size: 13.5))
                        .foregroundStyle(MainColor.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HomeCopyButton(text: CallConsentWords.sentence, title: "Copy", copied: $copied)
                        .fixedSize()
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MainColor.card))
                if consentGiven {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(MainColor.okInk)
                            .accessibilityHidden(true)
                        Text("You'll tell the others before you record.")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MainColor.ink)
                    }
                    .frame(height: 30)
                } else {
                    Button("I'll Tell the Others") { notetaker.giveConsent() }
                        .buttonStyle(SetupButtonStyle(kind: .secondary, height: 30))
                        .disabled(notetaker.asksConsent)
                }
            }
        }
    }
}

/// Where a call's speech goes, or why it goes nowhere, in one line and in the words Settings has for
/// it (`CallEngine.line`). Nothing to decide here: calls have the engine dictation has until another
/// is picked there.
private struct NotetakerSpeechLine: View {
    let openSettings: () -> Void
    @State private var engine = CallEngine.current(NotetakerController.settings.engine)

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: engine.line)
                .foregroundStyle(MainColor.ink2)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Settings", action: openSettings)
                .buttonStyle(SetupInlineLinkStyle(size: 12.5))
                .fixedSize()
                .pointingHandCursor()
        }
        .font(.system(size: 12.5))
        .padding(.leading, 4)
        // Back from Settings, where it, its key or its model may have been changed.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if note.object is MainWindow { engine = CallEngine.current(NotetakerController.settings.engine) }
        }
    }
}

// MARK: - A call that waits

/// On the page of a call: what its missing lines wait for, and, where that may never come, the
/// button that ends the wait.
struct CallWaitNotice: View {
    let wait: CallWait
    let finish: () -> Void
    @State private var isAsking = false

    var body: some View {
        MainEmptyNote {
            Text(verbatim: wait.detail)
            if case .engine = wait {
                Button("Finish Without Them…") { isAsking = true }
                    .buttonStyle(SetupButtonStyle(kind: .secondary, height: 28))
            }
        }
        .confirmationDialog("Finish this call without the lines it's missing?", isPresented: $isAsking) {
            Button("Finish Without Them", role: .destructive, action: finish)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("What was said in them will never be transcribed, and the transcript says that it's missing. The call's recording stays where it is.")
        }
    }
}

// MARK: - The calls

private struct NotetakerCalls: View {
    let notetaker: NotetakerController
    @AppStorage(SettingsKeys.notesFolder) private var folder = ""
    /// When the days were last named: a page left open overnight names them again.
    @State private var now = Date()

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 12) {
                MainPageTitle(.notetaker) { button }
                if listing?.answer != .away { NotetakerFolderLine(folder: settings.folder) }
            }
            NotetakerAboveTheDays(notetaker: notetaker, folder: settings.folder)
            if let listing {
                ForEach(CallDay.group(listing.calls, now: now)) { day in
                    VStack(alignment: .leading, spacing: 12) {
                        MainSectionHeader(Text(verbatim: day.title))
                        MainTable {
                            ForEach(day.calls) { call in
                                if call.id != day.calls.first?.id { MainRule() }
                                CallRow(call) { notetaker.callPage.open(call) }
                            }
                        }
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in now = Date() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in now = Date() }
    }

    private var settings: NotetakerSettings { NotetakerSettings { [SettingsKeys.notesFolder: folder][$0] } }
    private var listing: CallListing? { notetaker.page.listing?.of(settings.folder) }

    /// The menu's item, saying what a click does now as that does.
    private var button: some View {
        let isRecording = notetaker.isRecording
        return Button(isRecording ? "Stop Taking Notes" : "Take Notes") {
            Task { if isRecording { await notetaker.stop() } else { await notetaker.takeNotes() } }
        }
        .buttonStyle(SetupButtonStyle(kind: isRecording ? .secondary : .primary, height: 34))
        .fixedSize()
        .pointingHandCursor()
    }
}

/// Where the notes go, in one quiet line under the title; in its place, when the folder is away,
/// stands the row that offers another.
private struct NotetakerFolderLine: View {
    let folder: URL?

    var body: some View {
        if let folder, let shown = NotetakerSettings({ [SettingsKeys.notesFolder: folder.path][$0] }).folderShown(home: NSHomeDirectory()) {
            HStack(spacing: 8) {
                Text("Notes folder: \(shown)")
                    .foregroundStyle(MainColor.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(Text(verbatim: folder.path))
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    .buttonStyle(SetupInlineLinkStyle(size: 12.5))
                    .fixedSize()
                    .pointingHandCursor()
            }
            .font(.system(size: 12.5))
        }
    }
}

/// What stands over the days: the folder when it is away and the notes that wait, the calls in
/// hand, a line when there is something to say in place of the rest, and what was left out, said
/// here since nobody scrolls to the end of a long list to learn that it is not whole. Apart from
/// the days, so that the time counting redraws this and not them.
private struct NotetakerAboveTheDays: View {
    let notetaker: NotetakerController
    let folder: URL?

    var body: some View {
        let calls = notetaker.page.callsInHand, listing = notetaker.page.listing?.of(folder)
        let page = NotetakerPage(listing: listing, status: notetaker.folderStatus, hasCallInHand: !calls.isEmpty)
        if page.showsFolder || page.offersMove { NotetakerFolderPanel(notetaker: notetaker, showsFolder: page.showsFolder) }
        if !calls.isEmpty {
            MainTable {
                ForEach(calls) { call in
                    if call.id != calls.first?.id { MainRule() }
                    CallRow(call, note: call.outcome?.note ?? listing?.atWork[call.id]) { notetaker.callPage.open(call) }
                }
            }
        }
        if let line = page.line { self.line(line) }
        let omissions = listing.map(NotetakerPage.omissions) ?? []
        if !omissions.isEmpty {
            Text(verbatim: omissions.joined(separator: "\n"))
                .font(.system(size: 12.5))
                .foregroundStyle(MainColor.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func line(_ line: NotetakerPage.Line) -> some View {
        MainEmptyNote {
            switch line {
            case .reading: Text("Reading your notes…")
            case .away: Text("The calls in your notes folder are listed once it's available.")
            case .silent: Text("Your notes folder is taking too long to answer. The list is read again once it does.")
            case .empty: Text("No calls found in this folder. When you're on a call, press Take Notes here or in the menu bar.")
            }
        }
    }
}

/// One call. A click opens its page; its note opens from there, or from the menu here.
private struct CallRow: View {
    let name: String
    let app: String?
    let details: String
    let state: CallState
    var time: String?
    var isWaiting = false
    let note: URL?
    let open: () -> Void
    @State private var hovering = false
    /// The icon's name that was last looked for: this row is known by its file, and the app in it is
    /// the note's to change.
    @State private var lookedFor: String?

    init(_ call: ListedCall, open: @escaping () -> Void) {
        (name, app, details, state) = (call.name, call.app, call.details(), call.state)
        (isWaiting, note, self.open) = (call.isWaiting, call.note, open)
    }

    /// `note` is nil until the list has been read since the call began.
    init(_ call: CallInHand, note: URL?, open: @escaping () -> Void) {
        (name, app, details, state) = (call.banner.callName, call.app, call.details(), call.state)
        (time, isWaiting, self.note, self.open) = (call.banner.time, call.isWaiting, note, open)
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                mark
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: name)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(MainColor.ink)
                        .lineLimit(1)
                    if !details.isEmpty {
                        Text(verbatim: details)
                            .font(.system(size: 12))
                            .foregroundStyle(MainColor.ink2)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let time {
                    // Red, as the menu bar icon and the strip are, and for the same reason.
                    if state == .recording { Circle().fill(AccentColor.transport(AccentColor.neutral)).frame(width: 8, height: 8) }
                    Text(verbatim: time)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(MainColor.ink)
                        .monospacedDigit()
                        .fixedSize()
                }
                if isWaiting { HomeTag(title: "Kept on this Mac", tint: .neutral) }
                HomeTag(symbol: state == .paused ? "pause.fill" : nil, verbatim: state.title, tint: [.unfinished, .unsaved].contains(state) ? .problem : .neutral)
            }
            .padding(.leading, 14)
            .padding(.trailing, 16)
            .padding(.vertical, 12)
            .background(hovering ? MainColor.panel : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor { hovering = $0 }
        .help(Text(verbatim: state.meaning ?? ""))
        .contextMenu {
            if let note {
                Button("Open Note") { NotetakerController.open(note) }
                Button("Show in Finder") { reveal(note) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: spoken))
        .accessibilityValue(Text(verbatim: time ?? ""))
        .accessibilityHint(Text("Opens the call"))
        .accessibilityAction(.default, open)
        .accessibilityAction(named: Text("Open Note")) { note.map(NotetakerController.open) }
        .accessibilityAction(named: Text("Show in Finder")) { note.map(reveal) }
    }

    private var spoken: String {
        [name, details, isWaiting ? String(localized: "Kept on this Mac") : "", state.title].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func reveal(_ note: URL) { NSWorkspace.shared.activateFileViewerSelecting([note]) }

    /// The app's icon, as History marks a dictation; the page's own symbol for a note with no app,
    /// and until the icon has been looked for, off the main thread.
    @ViewBuilder
    private var mark: some View {
        // Read, so that the look's end redraws the row. Only a known name is drawn by `HomeAppMark`,
        // which looks for any other there and then, on the main thread.
        let _ = lookedFor
        if let app, AppIcons.isKnown(app) {
            HomeAppMark(app: app)
        } else {
            Image(systemName: MainPage.notetaker.symbol)
                .font(.system(size: 13))
                .foregroundStyle(MainColor.ink2)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MainColor.panel))
                .accessibilityHidden(true)
                .task(id: app) {
                    guard let app else { return }
                    await AppIcons.prepare(app)
                    lookedFor = app
                }
        }
    }
}
