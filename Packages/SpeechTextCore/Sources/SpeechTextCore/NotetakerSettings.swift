// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - Settings › Notetaker, as values

/// How often the app asks the user to tell the others, before it records a call (decision 35).
/// There is no "never": the first recording is always asked about.
public enum ConsentReminder: String, CaseIterable, Sendable {
    case once
    case beforeEveryRecording

    /// Whether a recording about to start waits for the button. `given` is whether it was ever
    /// pressed, which *Before every recording* stores too, so that going back to *Once* does not
    /// ask again.
    public func isDue(given: Bool) -> Bool { self == .beforeEveryRecording || !given }
}

extension NoteAudio {
    /// The choices Settings offers. The other two keep no audio, or only until the note is final,
    /// and wait for the final pass: before it they would leave a call with no engine, or with lines
    /// that failed, with nothing to make them from, and audio no one could finish with.
    public static let offered: [NoteAudio] = [.besideNote, .attachmentsFolder]
}

/// What Settings › Notetaker says of the notes folder, as it was last looked at.
public struct NotesFolderStatus: Equatable, Sendable {
    /// There is a folder, and it answers.
    public var isThere: Bool
    /// Notes can be written there: a folder of another account's, or of the system's, can be read all the same.
    public var isWritable: Bool
    /// The style *Automatic* gives.
    public var style: NoteStyle
    /// The notes that wait on this Mac.
    public var waiting: Set<UUID>
    /// Those a move has been tried for and has left.
    public private(set) var refused: Set<UUID> = []

    public init(isThere: Bool, isWritable: Bool = true, style: NoteStyle, waiting: Set<UUID>, after earlier: NotesFolderStatus? = nil) {
        (self.isThere, self.isWritable, self.style, self.waiting) = (isThere, isWritable, style, waiting)
        refused = (earlier?.refused ?? []).intersection(waiting)
    }

    public mutating func tried(_ moved: Notetaker.Moved) {
        refused = refused.union(moved.left).intersection(waiting)
    }

    /// Whether the notes that wait are ones that could not be moved. With a newer one among them
    /// a move has something to do again.
    public var couldNotMove: Bool { !waiting.isEmpty && refused == waiting }
}

/// What is stored of Settings › Notetaker. The notes folder is stored as its path: the app is
/// not sandboxed, so there is no security scope a bookmark would carry, and the call's journal
/// names the folder by its path too. What a bookmark would add is following a folder the user
/// renamed or put in the Trash; a path that leads nowhere is "not available" instead, the note
/// waits, and the user says where the folder is now.
public struct NotetakerSettings: Equatable, Sendable {
    /// Nil until one is chosen: every note waits on this Mac.
    public var folder: URL?
    /// Nil while the user has picked none: the style follows the folder.
    public var style: NoteStyle?
    public var layout: NoteLayout
    public var fileNamePattern: String
    public var audio: NoteAudio
    /// The engine picked for calls; nil for the one dictation uses.
    public var engine: STTProviderType?
    public var yourName: String
    public var consentReminder: ConsentReminder
    public var consentGiven: Bool

    /// Reads the settings through `stored`, which answers for a key as `UserDefaults` does. A
    /// value that is absent, or that this version does not know, is the default: the spec's
    /// table, which `NoteChoices` holds.
    public init(_ stored: (String) -> Any?) {
        func text(_ key: String) -> String { (stored(key) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let defaults = NoteChoices(style: .markdown)
        // Not trimmed: a folder's name may end in a space.
        let path = stored(SettingsKeys.notesFolder) as? String ?? ""
        folder = path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
        style = NoteStyle(rawValue: text(SettingsKeys.noteStyle))
        layout = NoteLayout(rawValue: text(SettingsKeys.noteLayout)) ?? defaults.layout
        let pattern = text(SettingsKeys.noteFileName)
        fileNamePattern = pattern.isEmpty ? defaults.fileNamePattern : pattern
        audio = NoteAudio(rawValue: text(SettingsKeys.callAudio)).flatMap { NoteAudio.offered.contains($0) ? $0 : nil } ?? defaults.audio
        engine = STTProviderType(rawValue: text(SettingsKeys.callEngine)).flatMap { $0 == .apple ? nil : $0 }
        yourName = text(SettingsKeys.yourNameInNotes)
        consentReminder = ConsentReminder(rawValue: text(SettingsKeys.consentReminder)) ?? .once
        consentGiven = stored(SettingsKeys.consentGiven) as? Bool ?? false
    }

    /// Whether the notes that wait go into a folder the user chooses now: the first one is what
    /// they waited for. Another one later moves nothing by itself.
    public var nextFolderTakesWaitingNotes: Bool { folder == nil }

    public var isConsentDue: Bool { consentReminder.isDue(given: consentGiven) }

    /// The style the folder asks for, which *Automatic* follows. It looks at the folder and at
    /// every one above it, so it is never asked on the main thread.
    public func folderStyle(isDirectory: (URL) -> Bool) -> NoteStyle {
        folder.map { NoteStyle.defaultStyle(for: $0, isDirectory: isDirectory) } ?? .markdown
    }

    /// What a call is started with and a note moved by.
    public func choices(isDirectory: (URL) -> Bool) -> NoteChoices {
        choices(folderStyle: style ?? folderStyle(isDirectory: isDirectory))
    }

    /// The same with the folder looked at already.
    public func choices(folderStyle: NoteStyle) -> NoteChoices {
        NoteChoices(style: style ?? folderStyle, layout: layout, fileNamePattern: fileNamePattern,
                    audio: audio, yourName: yourName)
    }

    /// Where a call that began at `started` would have its note, for the example in Settings.
    /// The app named is one every Mac has.
    public func example(_ started: NoteDate) -> NotePlaces {
        NotePlaces(started: started, app: "FaceTime", title: nil,
                   choices: NoteChoices(style: .markdown, layout: layout, fileNamePattern: fileNamePattern, audio: audio)) { _ in false }
    }

    /// The folder as a person reads it: from their home folder on, and iCloud Drive by the name
    /// the Finder gives it rather than the folder it is kept in. Nil while none is chosen.
    public func folderShown(home: String) -> String? {
        guard let path = folder?.path else { return nil }
        for (prefix, shown) in [(home + "/Library/Mobile Documents/com~apple~CloudDocs", "iCloud Drive"), (home, "~")]
        where path == prefix || path.hasPrefix(prefix + "/") {
            return shown + path.dropFirst(prefix.count)
        }
        return path
    }
}
