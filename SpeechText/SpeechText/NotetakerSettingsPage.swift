// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import SpeechTextCore

/// Settings › Notetaker: where a call's note goes and what it looks like, what transcribes a call,
/// and how often the user is asked to tell the others. Reached only with the Notetaker's switch on
/// (`SettingsCategory.shown`).
struct NotetakerSettingsPage: View {
    let notetaker: NotetakerController
    let window: SetupWindowRef

    @AppStorage(SettingsKeys.notesFolder) private var folder = ""
    @AppStorage(SettingsKeys.noteStyle) private var style = ""
    @AppStorage(SettingsKeys.noteLayout) private var layout = ""
    @AppStorage(SettingsKeys.noteFileName) private var fileName = ""
    @AppStorage(SettingsKeys.callAudio) private var audio = ""
    @AppStorage(SettingsKeys.yourNameInNotes) private var yourName = ""
    @AppStorage(SettingsKeys.consentReminder) private var consentReminder = ""

    /// What the stored values mean, defaults included, so that no picker is ever left blank.
    private var settings: NotetakerSettings {
        let stored = [SettingsKeys.notesFolder: folder, SettingsKeys.noteStyle: style, SettingsKeys.noteLayout: layout,
                      SettingsKeys.noteFileName: fileName, SettingsKeys.callAudio: audio, SettingsKeys.yourNameInNotes: yourName,
                      SettingsKeys.consentReminder: consentReminder]
        return NotetakerSettings { stored[$0] }
    }

    private var status: NotesFolderStatus? { notetaker.folderStatus }

    var body: some View {
        Group {
            SettingsGroup(title: "Notes") {
                NotesFolderRow(notetaker: notetaker) { window.window }
                if let status, !status.waiting.isEmpty {
                    SettingsDivider()
                    WaitingNotesRow(notetaker: notetaker, status: status)
                }
                SettingsDivider()
                styleRow
                SettingsDivider()
                layoutRow
                SettingsDivider()
                fileNameRow
                SettingsDivider()
                audioRow
                SettingsDivider()
                SettingsRow(title: "Your name", detail: "How notes name you. Left empty, you are “Me”.") {
                    NotetakerField(text: $yourName, prompt: "Me", label: "Your name")
                }
            }
            SettingsGroup(title: "Transcript") {
                CallEngineRow(isRecording: notetaker.isRecording)
            }
            SettingsGroup(title: "Summary") {
                CallSummaryRow()
            }
            SettingsGroup(title: "When a call starts") {
                consentRow
            }
        }
        .task(id: folder) { await notetaker.look() }
        // A drive plugged in, or a note taken care of, while the user was in another app.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in look() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in look() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in look() }
    }

    private func look() { Task { await notetaker.look() } }

    // MARK: Rows

    private var styleRow: some View {
        SettingsRow(title: "Note style", detail: settings.styleDetail(status)) {
            Picker("Note style", selection: $style.known(settings.style?.rawValue ?? "")) {
                Text("Automatic").tag("")
                Divider()
                Text(verbatim: "Obsidian").tag(NoteStyle.obsidian.rawValue)
                Text(verbatim: "Markdown").tag(NoteStyle.markdown.rawValue)
                Text("Plain").tag(NoteStyle.plain.rawValue)
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var example: NotePlaces { settings.example(NoteDate(Date(), in: .current)) }

    private var layoutRow: some View {
        SettingsRow(title: "Layout", detailText: example.folder.isEmpty ? Text("All notes are in the folder itself.")
            : Text("A note made today goes into \(example.folder).")) {
            Picker("Layout", selection: $layout.known(settings.layout.rawValue)) {
                Text("One folder").tag(NoteLayout.oneFolder.rawValue)
                Text("By year").tag(NoteLayout.byYear.rawValue)
                Text("By year and month").tag(NoteLayout.byYearAndMonth.rawValue)
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var fileNameRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow(title: "File name", detailText: Text("For example, \(example.name).md")) {
                NotetakerField(text: $fileName, prompt: NoteChoices.defaultFileNamePattern, label: "File name")
            }
            SettingsNote("Use {date}, {time}, {app} and {title}. The title is the call's when it has one, and the app's name when it doesn't.")
                .padding(.bottom, 11)
        }
    }

    private var audioRow: some View {
        SettingsRow(title: "Audio", detail: "One file a call, with you on the left and the others on the right.") {
            Picker("Audio", selection: $audio.known(settings.audio.rawValue)) {
                // `NoteAudio.offered`, which says why there are two.
                Text("Beside the note").tag(NoteAudio.besideNote.rawValue)
                Text("In an attachments folder").tag(NoteAudio.attachmentsFolder.rawValue)
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var consentRow: some View {
        SettingsRow(title: "Consent reminder",
                    detail: "Many places require everyone on a call to agree to being recorded, so SpeechText reminds you to tell the others before it records.") {
            Picker("Consent reminder", selection: $consentReminder.known(settings.consentReminder.rawValue)) {
                Text("Once").tag(ConsentReminder.once.rawValue)
                Text("Before every recording").tag(ConsentReminder.beforeEveryRecording.rawValue)
            }
            .labelsHidden()
            .fixedSize()
        }
    }
}

/// The engine that transcribes calls, what it is sent and what that costs, or why calls have no
/// transcript (`CallEngine`). A view of its own, so that the Dictionary and the keys are not read
/// again for every letter typed into the page's fields.
struct CallEngineRow: View {
    let isRecording: Bool
    @AppStorage(SettingsKeys.callEngine) private var stored = ""

    var body: some View {
        let picked = NotetakerSettings { [SettingsKeys.callEngine: stored][$0] }.engine, engines = CallEngine.choices(picked)
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow(title: "Speech engine") {
                Picker("Speech engine", selection: $stored.known(picked?.rawValue ?? "")) {
                    Text("Same as dictation (\(engines.dictations.name))").tag("")
                    Divider()
                    ForEach(engines.offered) { engine in Text(verbatim: engine.name).tag(engine.id.rawValue) }
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsNote(Text(verbatim: engines.calls.detail))
                .padding(.bottom, isRecording ? 4 : 11)
            if isRecording {
                SettingsNote("A change is for the next call. The one being recorded keeps the engine it began with.")
                    .padding(.bottom, 11)
            }
        }
    }
}

/// Settings › Privacy & Data: what of a call leaves this Mac, with the engine calls have now, and
/// that a call from before a change is not held to it: whoever changed it to have nothing sent looks here.
struct CallsSentRow: View {
    var body: some View {
        SettingsRow(title: "Your calls", detailText: Text(verbatim: CallEngine.current(NotetakerController.settings.engine).sent + " ")
            + Text("A call begun with an engine is finished with it, or with a model on this Mac, whatever you pick later.") + Text(verbatim: " ")
            + Text("The recording and the note are kept on this Mac, in the folder you choose. If a cloud service syncs that folder, they go there too."))
    }
}

// MARK: - What the Notetaker page shows as well

/// The notes folder and the button that chooses it, in Settings and on the Notetaker page.
/// `window` is the one the open panel is a sheet on.
struct NotesFolderRow: View {
    let notetaker: NotetakerController
    let window: () -> NSWindow?
    @AppStorage(SettingsKeys.notesFolder) private var folder = ""

    var body: some View {
        SettingsRow(title: "Folder", detailText: detail) {
            Button("Choose…") { notetaker.chooseFolder(in: window()) }
                .buttonStyle(SetupButtonStyle(kind: .secondary, height: 28))
        }
    }

    private var detail: Text {
        guard let shown = NotetakerSettings({ [SettingsKeys.notesFolder: folder][$0] }).folderShown(home: NSHomeDirectory()) else {
            return Text("Not chosen yet. Notes are kept on this Mac, and SpeechText asks where they go after a call.")
        }
        if notetaker.folderStatus?.isThere == false { return Text("\(shown) — not available now. New notes are kept on this Mac.") }
        return notetaker.folderStatus?.isWritable != false ? Text(verbatim: shown)
            : Text("\(shown) — SpeechText isn't allowed to write there. Choose another folder. New notes are kept on this Mac.")
    }
}

/// How many notes wait on this Mac, and the button that moves them into the folder.
struct WaitingNotesRow: View {
    let notetaker: NotetakerController
    let status: NotesFolderStatus
    @AppStorage(SettingsKeys.notesFolder) private var folder = ""

    var body: some View {
        SettingsRow(title: "Notes kept on this Mac", detailText: detail) {
            Button("Move to Folder") { Task { await notetaker.moveWaitingNotes() } }
                .buttonStyle(SetupButtonStyle(kind: .secondary, height: 28))
                // Not for a folder that can't be written to: the year's or the month's in it may take them.
                .disabled(!status.isThere || notetaker.isMoving)
        }
    }

    private var detail: Text {
        if NotetakerSettings({ [SettingsKeys.notesFolder: folder][$0] }).folder == nil { return Text("\(status.waiting.count) notes wait here until you choose a folder.") }
        if !status.isThere { return Text("\(status.waiting.count) notes can be moved once your folder is available.") }
        if !status.isWritable { return Text("\(status.waiting.count) notes can be moved once you choose a folder SpeechText can write to.") }
        return status.couldNotMove ? Text("\(status.waiting.count) notes couldn't be moved and are still on this Mac.")
            : Text("\(status.waiting.count) notes can be moved to your folder.")
    }
}

extension NotetakerSettings {
    /// What the note style is, and why, where it follows the folder.
    func styleDetail(_ status: NotesFolderStatus?) -> LocalizedStringKey {
        switch style {
        case .obsidian: "With links to people and the audio playing inside the note, as Obsidian has them."
        case .markdown: "With a link to the audio that any Markdown app opens."
        case .plain: "Names and files are written out, with no links."
        case nil where folder == nil || status == nil: "Follows the folder: Obsidian in an Obsidian vault, Markdown anywhere else."
        case nil where status?.isThere == false: "Follows the folder, which isn't available now."
        case nil: status?.style == .obsidian ? "Obsidian now, because the folder is in an Obsidian vault."
            : "Markdown now, because the folder isn't in an Obsidian vault."
        }
    }
}

private extension Binding<String> {
    /// Reads as `value`, what the stored string means, and writes what is picked.
    func known(_ value: String) -> Binding<String> {
        Binding(get: { value }, set: { wrappedValue = $0 })
    }
}

/// A line of text beside a setting's name, in the dress of Settings' other fields.
private struct NotetakerField: View {
    @Binding var text: String
    let prompt: LocalizedStringKey
    let label: LocalizedStringKey
    @FocusState private var focused: Bool
    @Environment(\.setupTint) private var tint
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 9) }

    init(text: Binding<String>, prompt: LocalizedStringKey, label: LocalizedStringKey) {
        (_text, self.prompt, self.label) = (text, prompt, label)
    }

    /// A prompt that is no word: the pattern.
    @_disfavoredOverload
    init(text: Binding<String>, prompt: String, label: LocalizedStringKey) {
        self.init(text: text, prompt: LocalizedStringKey(prompt), label: label)
    }

    var body: some View {
        TextField(text: $text, prompt: Text(prompt).foregroundStyle(SetupColor.label3)) { EmptyView() }
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .focused($focused)
            .autocorrectionDisabled()
            .accessibilityLabel(label)
            .padding(.horizontal, 10)
            .frame(width: 190, height: 28)
            .background(shape.fill(SetupColor.control))
            .overlay(shape.strokeBorder(focused ? tint.accent : SettingsColor.panelBorder, lineWidth: focused ? 1.5 : 1))
    }
}
