// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - Where a note and its audio go

/// Where a call's note and its audio go in the notes folder, as paths under it with "/"
/// between folders. The disk stays at the edge: whether a path is taken is asked of the
/// caller, which answers from the volume and so with its own rules on case and accents.
public struct NotePlaces: Equatable, Sendable {
    /// The longest name, in UTF-8 bytes of its decomposed form, that the note and its audio
    /// share. A name may be 255 bytes on APFS and HFS+, and HFS+ stores it decomposed, which
    /// can make it longer than it was typed; 240 leaves room for a collision's " 2" and the
    /// longer of the two extensions, ".m4a".
    static let maxNameBytes = 240

    /// The folder an attachment goes to, under the note's own folder. The name is Obsidian's
    /// own for a subfolder of attachments beside the notes, so a vault set up that way keeps
    /// one such folder.
    static let attachmentsFolder = "attachments"

    /// The note's folder in the notes folder: "", "2026" or "2026/11".
    public var folder: String
    /// What the note and its audio are called, without an extension: "2026-11-25 14.02 Zoom".
    public var name: String
    /// The audio, when it is kept in the notes folder; nil when it is deleted once the note is
    /// final, or not kept at all, since then it never goes there.
    public var audio: String?
    /// The audio's path from the note's own folder — what a Markdown link to it says — made
    /// from the same name as the file.
    public var audioFromNote: String?

    public var note: String { Self.join(folder, name + ".md") }

    /// The places for a call that began at `started` in `app`. A name already taken — by a
    /// note, or by the audio where this one's would go — gets " 2", " 3" and so on, so two
    /// calls in the same minute keep two notes.
    public init(started: NoteDate, app: String, title: String?, choices: NoteChoices, isTaken: (String) -> Bool) {
        let local = started.local
        switch choices.layout {
        case .oneFolder: folder = ""
        case .byYear: folder = String(format: "%04d", local.year ?? 0)
        case .byYearAndMonth: folder = String(format: "%04d/%02d", local.year ?? 0, local.month ?? 0)
        }
        let base = Self.name(pattern: choices.fileNamePattern, started: started, app: app, title: title)
        var candidate = base
        var count = 1
        repeat {
            name = candidate
            audioFromNote = Self.audio(choices.audio, name: candidate)
            audio = audioFromNote.map { Self.join(folder, $0) }
            count += 1
            candidate = "\(base) \(count)"
        } while isTaken(note) || audio.map(isTaken) == true
    }

    /// The places of a note that has its path already, as a call's journal names it, with no
    /// search for a free name.
    init(note: String, audio choice: NoteAudio) {
        folder = (note as NSString).deletingLastPathComponent
        name = ((note as NSString).lastPathComponent as NSString).deletingPathExtension
        audioFromNote = Self.audio(choice, name: name)
        audio = audioFromNote.map { [folder] in Self.join(folder, $0) }
    }

    /// The same places with the audio under another name in its folder, for a call whose own
    /// name was taken there after it began. The note names the file it has.
    func withAudio(named file: String) -> NotePlaces {
        var places = self
        func renamed(_ path: String) -> String { Self.join((path as NSString).deletingLastPathComponent, file) }
        places.audio = audio.map(renamed)
        places.audioFromNote = audioFromNote.map(renamed)
        return places
    }

    private static func audio(_ choice: NoteAudio, name: String) -> String? {
        switch choice {
        case .besideNote: name + ".m4a"
        case .attachmentsFolder: join(attachmentsFolder, name + ".m4a")
        case .deleteWhenFinal, .doNotKeep: nil
        }
    }

    private static func join(_ parts: String...) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: "/")
    }

    // MARK: Names

    /// The name a pattern gives: `{date}` as 2026-11-25 and `{time}` as 14.02, both on the
    /// clock the call was held by; `{app}`; and `{title}`, the calendar's. Characters a disk,
    /// Windows or Obsidian refuses become spaces. A title with nothing left — once cleaned, or
    /// once cut to the length a disk takes — gives way to the app's name, and a name with
    /// nothing left is the date and the time. One that comes out as a name Windows keeps for a
    /// device, the cut included, gets the date and the time in front.
    static func name(pattern: String, started: NoteDate, app: String, title: String?) -> String {
        let local = started.local
        let date = String(format: "%04d-%02d-%02d", local.year ?? 0, local.month ?? 0, local.day ?? 0)
        let time = String(format: "%02d.%02d", local.hour ?? 0, local.minute ?? 0)
        func named(_ title: String) -> String {
            let name = trimmed(cut(cleaned(pattern.replacingOccurrences(of: "{date}", with: date)
                .replacingOccurrences(of: "{time}", with: time).replacingOccurrences(of: "{app}", with: cleaned(app))
                .replacingOccurrences(of: "{title}", with: title))))
            guard reserved.contains(name.uppercased().split(separator: ".").first.map(String.init) ?? "") else { return name }
            return trimmed(cut("\(date) \(time) \(name)"))
        }
        let title = title.map(cleaned) ?? ""
        var name = named(title)
        if title.isEmpty || name == named("") { name = named(cleaned(app)) }
        return name.isEmpty ? "\(date) \(time)" : name
    }

    /// What a disk refuses (`/`, and `:` in the Finder), what Windows refuses on a synced
    /// copy (`\ * ? " < > |`), and what breaks an Obsidian link (`# ^ [ ]`).
    private static let refused = Set("/\\:*?\"<>|#^[]".unicodeScalars)

    /// Names Windows keeps for devices, whatever the extension.
    private static let reserved = Set(["CON", "PRN", "AUX", "NUL"] + (1...9).flatMap { ["COM\($0)", "LPT\($0)"] })

    /// A character that holds a refused one — compared scalar by scalar, so that `/` joined
    /// to a zero-width joiner or `#` in a keycap emoji is still a `/` or a `#` — a space of
    /// any kind, and an invisible one standing alone — a control, a zero-width space, a
    /// direction override that would make a name read backwards — become one space. A joiner
    /// inside an emoji is part of the emoji.
    private static func cleaned(_ text: String) -> String {
        let spaced = String(text.map { character in
            let first = character.unicodeScalars.first!.properties.generalCategory
            let refuses = character.unicodeScalars.contains { refused.contains($0) }
            return refuses || character.isWhitespace || first == .control || first == .format ? " " : character
        })
        return trimmed(spaced.split(separator: " ").joined(separator: " "))
    }

    /// A leading dot hides a file, and Windows refuses a trailing dot or space. A combining
    /// mark at the start would cling to whatever stands before the name — the `/` of its
    /// folder, the `[[` of a link — so it goes too.
    private static func trimmed(_ name: String) -> String {
        let scalars = Array(name.unicodeScalars)
        var start = scalars.startIndex
        while start < scalars.endIndex, scalars[start] == " " || scalars[start] == "." || joinsSlash(scalars[start]) { start += 1 }
        var end = scalars.endIndex
        while end > start, scalars[end - 1] == " " || scalars[end - 1] == "." { end -= 1 }
        return String(String.UnicodeScalarView(scalars[start..<end]))
    }

    /// Whether a scalar would make one character with a `/` before it — a combining mark, an
    /// emoji modifier, a joiner — as Swift's own grapheme rules say.
    private static func joinsSlash(_ scalar: Unicode.Scalar) -> Bool {
        var pair = String.UnicodeScalarView()
        pair.append("/")
        pair.append(scalar)
        return String(pair).count == 1
    }

    /// The longest start of a name whose decomposed form fits `maxNameBytes`, cut at a whole
    /// character, each character's size counted once.
    private static func cut(_ name: String) -> String {
        var bytes = 0
        var kept = ""
        for character in name {
            bytes += String(character).decomposedStringWithCanonicalMapping.utf8.count
            guard bytes <= maxNameBytes else { break }
            kept.append(character)
        }
        return kept
    }

    // MARK: The audio's link

    /// The audio as the note names it: its front matter key, and the line at the top of the
    /// transcript that embeds or links it — none in the plain style, which has no links.
    public struct AudioLink: Equatable, Sendable {
        public var frontMatter: String
        public var body: String?
    }

    /// Nil when the audio is not kept in the notes folder.
    public func audioLink(style: NoteStyle) -> AudioLink? {
        guard let audio else { return nil }
        let file = (audio as NSString).lastPathComponent
        let relative = audioFromNote ?? audio
        switch style {
        case .obsidian:
            // Obsidian finds a file by its name wherever it is in the vault.
            return AudioLink(frontMatter: "[[\(file)]]", body: "![[\(file)]]")
        case .markdown:
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "()")
            let path = relative.addingPercentEncoding(withAllowedCharacters: allowed) ?? relative
            return AudioLink(frontMatter: relative, body: "[\(file)](\(path))")
        case .plain:
            return AudioLink(frontMatter: relative, body: nil)
        }
    }
}

extension NoteStyle {
    /// Obsidian when the notes folder, or a folder above it, is a vault — it holds
    /// `.obsidian/` — and Markdown otherwise. Whether a folder exists is asked of the caller.
    public static func defaultStyle(for folder: URL, isDirectory: (URL) -> Bool) -> NoteStyle {
        vault(of: folder, isDirectory: isDirectory) == nil ? .markdown : .obsidian
    }

    /// The vault `folder` is or is in: the nearest folder that holds `.obsidian/`, itself included.
    static func vault(of folder: URL, isDirectory: (URL) -> Bool) -> URL? {
        var components = folder.standardizedFileURL.pathComponents
        while !components.isEmpty {
            let directory = URL(fileURLWithPath: NSString.path(withComponents: components), isDirectory: true)
            if isDirectory(directory.appendingPathComponent(".obsidian", isDirectory: true)) { return directory }
            components.removeLast()
        }
        return nil
    }
}
