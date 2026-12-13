// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - The note the app writes

/// What the app writes into a call's note: the front matter keys it owns and the sections it
/// writes now. A key left nil is left as the file has it; a section absent from `sections`
/// is left as the file has it too (docs/decisions.md › The note is a contract, and the app
/// owns only its parts of it).
public struct CallNote: Equatable, Sendable {
    /// The version of the note's contract — its keys, markers and line format — that other
    /// programs read. It changes only with a note on how to move.
    public static let schema = 1

    /// Written once, at the start, and never changed: a note is addressed by it, not by its
    /// path, which the user may change.
    public var id: UUID
    public var status: NoteStatus
    public var app: String?
    /// The meeting's title, from the calendar; nil without it.
    public var title: String?
    public var started: NoteDate?
    public var ended: NoteDate?
    /// The people who spoke, a name someone gave linked in the Obsidian style (`NoteName.participants`).
    public var participants: [String]?
    /// The calendar's list, whether or not they spoke.
    public var invited: [String]?
    /// What the call's lines are in, the most spoken first.
    public var languages: [String]?
    /// The language the translations under other people's lines are in.
    public var translation: String?
    /// The language the user's own lines were translated into for the other side.
    public var translationOfMine: String?
    public var engineLive: String?
    public var engineFinal: String?
    /// The audio's link (`NotePlaces.audioLink`).
    public var audio: String?
    /// What each section the app writes now holds under its marker.
    public var sections: [NoteSection: String]

    public init(id: UUID, status: NoteStatus, app: String? = nil, title: String? = nil, started: NoteDate? = nil,
                ended: NoteDate? = nil, participants: [String]? = nil, invited: [String]? = nil,
                languages: [String]? = nil, translation: String? = nil, translationOfMine: String? = nil,
                engineLive: String? = nil, engineFinal: String? = nil, audio: String? = nil,
                sections: [NoteSection: String] = [:]) {
        self.id = id
        self.status = status
        self.app = app
        self.title = title
        self.started = started
        self.ended = ended
        self.participants = participants
        self.invited = invited
        self.languages = languages
        self.translation = translation
        self.translationOfMine = translationOfMine
        self.engineLive = engineLive
        self.engineFinal = engineFinal
        self.audio = audio
        self.sections = sections
    }

    /// The front matter keys the app writes, in the order a new note has them.
    static let keys = ["schema", "id", "type", "app", "title", "started", "ended", "participants", "invited", "languages",
                       "translation", "translation_of_mine", "engine_live", "engine_final", "audio", "status", "tags"]

    /// The note's text once this write is made over `existing`, the file as it is now (nil
    /// for a note not written yet). The keys the app writes, and the sections in `sections`
    /// that `choices` switch on, are replaced; everything else is kept byte for byte. A
    /// section switched off is never written, whoever asks.
    ///
    /// While the note is `recording` or `live` this is the call session's write, and a
    /// heading is written in `words`' language whatever the file's says. A `final` note is
    /// written only when the user asks (`askedByUser`) — the final pass run again — and then
    /// keeps the headings it has.
    ///
    /// A file that is there is written over only when it is this call's note: its front
    /// matter found where a note has it, carrying this call's id, in a version of the contract
    /// this one knows (`NoteWriteRefusal`).
    public func written(over existing: String?, words: NoteWords, choices: NoteChoices,
                        askedByUser: Bool = false) throws -> String {
        let isNew = existing?.isEmpty ?? true
        let text = NoteText(existing ?? "")
        var matter = FrontMatter()
        if !isNew {
            matter = try text.callMatter()
            guard let id = matter.text("id").flatMap(UUID.init(uuidString:)) else { throw NoteWriteRefusal.notACallNote }
            guard id == self.id else { throw NoteWriteRefusal.anotherCall(id) }
        }
        let isFinal = NoteReading.status(in: matter) == .final
        if isFinal, !askedByUser { throw NoteWriteRefusal.final }

        func set(_ key: String, _ value: FrontMatter.Value?, _ quoting: FrontMatter.Quoting = .whenNeeded) {
            guard let value else { return }
            matter.set(key, value, quoting: quoting, order: Self.keys, newline: text.newline)
        }
        set("schema", .text(String(Self.schema)), .never)
        set("id", .text(id.uuidString.lowercased()), .never)
        set("type", .text("call"))
        set("app", app.map(FrontMatter.Value.text))
        set("title", title.map(FrontMatter.Value.text))
        set("started", started.map { .text($0.text) }, .never)
        set("ended", ended.map { .text($0.text) }, .never)
        set("participants", participants.map(FrontMatter.Value.list), .always)
        set("invited", invited.map(FrontMatter.Value.list), .always)
        set("languages", languages.map(FrontMatter.Value.list))
        set("translation", translation.map(FrontMatter.Value.text))
        set("translation_of_mine", translationOfMine.map(FrontMatter.Value.text))
        set("engine_live", engineLive.map(FrontMatter.Value.text))
        set("engine_final", engineFinal.map(FrontMatter.Value.text))
        set("audio", audio.map(FrontMatter.Value.text))
        set("status", .text(status.rawValue))
        // The user's tags are theirs: the app only sees that `call` is among them.
        switch matter["tags"] {
        case .list(let tags) where !tags.contains("call"): set("tags", .list(tags + ["call"]))
        case .text(let tag) where tag != "call": set("tags", .list((tag.isEmpty ? [] : [tag]) + ["call"]))
        case nil where !matter.keys.contains("tags"): set("tags", .list(["call"]))
        default: break
        }

        let body = NoteBody(text.body).written(sections.filter { choices.sections.contains($0.key) },
                                                headings: isFinal ? nil : words, words: words, newline: text.newline)
        // A new note has a blank line under its front matter, as the spec's example does.
        return text.joined(matter: matter, body: isNew ? text.newline + body : body)
    }
}

/// Why a write was not made. Each leaves the file as it was.
public enum NoteWriteRefusal: Error, Equatable {
    /// The file holds another call's note: a note is addressed by its id.
    case anotherCall(UUID)
    /// No front matter where a note has it — a line above it, or its closing `---` gone — or
    /// one with no id: nothing says the file is this call's note, or that it is not final.
    case notACallNote
    /// The note is final, and the app writes to a final note only when the user asks.
    case final
    /// A later version wrote the note, to a contract this one does not know.
    case laterSchema(Int)
    /// The section is switched off in the notes folder's choices.
    case sectionOff(NoteSection)
    /// A speaker's new name is empty or breaks a line, and their lines could not be read.
    case notAName
}

// MARK: - Reading a note back

/// A note read back: its front matter, what each of the app's sections holds, and the lines
/// of its transcript. A past call is read from its note once the note is final, and a
/// correction made in any editor is then the same as one made in the call window.
public struct NoteReading: Sendable {
    public let frontMatter: FrontMatter
    /// What each section the note has holds under its marker, blank lines at its ends left out.
    public let sections: [NoteSection: String]

    public init(_ text: String) {
        let text = NoteText(text)
        frontMatter = text.frontMatter?.matter ?? FrontMatter()
        let body = NoteBody(text.body)
        sections = Dictionary(uniqueKeysWithValues: body.located.map { ($0.section, body.content(of: $0)) })
    }

    public var id: UUID? { frontMatter.text("id").flatMap(UUID.init(uuidString:)) }
    public var status: NoteStatus? { Self.status(in: frontMatter) }

    /// A state as a person may type it too: "Final" is final.
    static func status(in matter: FrontMatter) -> NoteStatus? {
        matter.text("status").flatMap { NoteStatus(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) }
    }
    public var lines: [NoteLine] { sections[.transcript].map { NoteLine.lines(inTranscript: Substring($0)) } ?? [] }

    /// The note as the app would write it again; nil for a file that is no call's note.
    public var note: CallNote? {
        guard let id else { return nil }
        func text(_ key: String) -> String? { frontMatter.text(key) }
        return CallNote(id: id, status: status ?? .live, app: text("app"), title: text("title"),
                        started: text("started").flatMap(NoteDate.init(text:)),
                        ended: text("ended").flatMap(NoteDate.init(text:)),
                        participants: frontMatter.list("participants"), invited: frontMatter.list("invited"),
                        languages: frontMatter.list("languages"), translation: text("translation"),
                        translationOfMine: text("translation_of_mine"), engineLive: text("engine_live"),
                        engineFinal: text("engine_final"), audio: text("audio"), sections: sections)
    }
}

// MARK: - What the user asks of a final note

/// The writes a `final` note takes, each only when the user asks for it. Each changes the
/// one thing it names and keeps the rest of the file as it is — the user's corrections in
/// the app's own sections included, since the note is now the truth. A file whose front
/// matter cannot be found, or that a later version wrote, is refused as a session's write is.
public enum NoteEdit {
    /// `block` added at the end of a section — a question and its answer, to Questions —
    /// with nothing already there rewritten. A section the note lacks is added in its place,
    /// under a heading in `words`' language; one switched off is refused.
    public static func appending(_ block: String, to section: NoteSection, in text: String, words: NoteWords,
                                 choices: NoteChoices) throws -> String {
        guard choices.sections.contains(section) else { throw NoteWriteRefusal.sectionOff(section) }
        let note = NoteText(text)
        let matter = try note.callMatter()
        let body = NoteBody(note.body)
        guard let found = body.located.first(where: { $0.section == section }) else {
            return note.joined(matter: matter,
                               body: body.written([section: block], headings: words, words: words, newline: note.newline))
        }
        let last = (found.marker + 1..<found.end).last { !isBlank(body.lines[$0]) } ?? found.marker
        var out = body.lines[...last].joined()
        if !out.hasLineEnd { out += note.newline }
        out += note.newline + NoteBody.lines(of: NoteBody.safe(block), newline: note.newline)
        if last + 1 < body.lines.count, !isBlank(body.lines[last + 1]) { out += note.newline }
        return note.joined(matter: matter, body: out + body.lines[(last + 1)...].joined())
    }

    /// A section made again: what is under its marker replaced — ticked boxes and hand
    /// corrections included, which the app says first — and its heading kept as it is. One
    /// switched off is refused.
    public static func replacing(_ section: NoteSection, with content: String, in text: String, words: NoteWords,
                                 choices: NoteChoices) throws -> String {
        guard choices.sections.contains(section) else { throw NoteWriteRefusal.sectionOff(section) }
        let note = NoteText(text)
        return note.joined(matter: try note.callMatter(),
                           body: NoteBody(note.body).written([section: content], headings: nil, words: words,
                                                             newline: note.newline))
    }

    /// A speaker renamed — "Speaker 2" to "Taras": every transcript line that names them,
    /// and their entry in the participants, linked in the Obsidian style. Nothing else on
    /// those lines changes. A name that is empty or breaks a line is refused.
    public static func renamingSpeaker(_ old: String, to new: String, in text: String, style: NoteStyle) throws -> String {
        let new = new.trimmingCharacters(in: .whitespaces)
        guard !new.isEmpty, !new.contains(where: \.isNewline) else { throw NoteWriteRefusal.notAName }
        let old = NoteName.name(of: old)
        let note = NoteText(text)
        var matter = try note.callMatter()
        if let participants = matter.list("participants"), participants.contains(where: { NoteName.name(of: $0) == old }) {
            var renamed: [String] = []
            for entry in participants.map({ NoteName.name(of: $0) == old ? NoteName.link(new, style: style) : $0 })
            where !renamed.contains(entry) {
                renamed.append(entry)
            }
            matter.set("participants", .list(renamed), quoting: .always, order: CallNote.keys, newline: note.newline)
        }
        let body = NoteBody(note.body)
        guard let transcript = body.located.first(where: { $0.section == .transcript }) else {
            return note.joined(matter: matter, body: String(note.body))
        }
        var lines = body.lines.map(String.init)
        for index in transcript.marker + 1..<transcript.end {
            let line = body.lines[index]
            guard let label = NoteLine.labelRange(in: lineContent(line)),
                  NoteLine(lineContent(line)).map({ NoteName.name(of: $0.speaker) }) == old else { continue }
            lines[index] = String(line[..<label.lowerBound]) + NoteLine.escaped(new) + String(line[label.upperBound...])
        }
        return note.joined(matter: matter, body: lines.joined())
    }
}

// MARK: - The text of a note

/// A note's text cut into its parts: a byte-order mark if an editor left one, the front
/// matter between its two `---` lines, and the body.
struct NoteText {
    let bom: Substring
    let frontMatter: (open: Substring, matter: FrontMatter, close: Substring)?
    let body: Substring
    /// The line ending the file uses, which the app's own lines take as well.
    let newline: String

    init(_ text: String) {
        let whole = Substring(text)
        bom = whole.hasPrefix("\u{FEFF}") ? whole.prefix(1) : whole.prefix(0)
        let rest = whole[bom.endIndex...]
        newline = newlineOf(rest)
        let lines = physicalLines(rest)
        if let first = lines.first, Self.isDelimiter(first, closing: false),
           let close = lines.dropFirst().firstIndex(where: { Self.isDelimiter($0, closing: true) }) {
            let matter = rest[lines[1].startIndex..<lines[close].startIndex]
            frontMatter = (first, FrontMatter(raw: matter), lines[close])
            body = rest[lines[close].endIndex...]
        } else {
            frontMatter = nil
            body = rest
        }
    }

    /// `---` at the start of its line, as Obsidian reads it; spaces after it are allowed.
    private static func isDelimiter(_ line: Substring, closing: Bool) -> Bool {
        let content = lineContent(line)
        let mark = content.prefix(3)
        return (mark == "---" || (closing && mark == "...")) && content.dropFirst(3).allSatisfy { $0 == " " || $0 == "\t" }
    }

    /// The front matter of a note the app may write to: found where a note has it, and of a
    /// contract this version knows.
    func callMatter() throws -> FrontMatter {
        guard let matter = frontMatter?.matter else { throw NoteWriteRefusal.notACallNote }
        if let schema = matter.text("schema").flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), schema > CallNote.schema {
            throw NoteWriteRefusal.laterSchema(schema)
        }
        return matter
    }

    /// The file again, with `matter` for its front matter (none when nil and it had none)
    /// and `body` for its body.
    func joined(matter: FrontMatter?, body: String) -> String {
        guard let matter else { return String(bom) + body }
        var close = frontMatter.map { String($0.close) } ?? "---" + newline
        if !close.hasLineEnd, !body.isEmpty { close += newline }
        var raw = matter.raw
        if !raw.isEmpty, !raw.hasLineEnd { raw += newline }
        return String(bom) + (frontMatter.map { String($0.open) } ?? "---" + newline) + raw + close + body
    }
}

/// A note's body, with the app's sections found in it. A section begins at its heading — the
/// line above its marker, blank lines between allowed — and runs to the next heading of its
/// level or above, or the next marker. Text the user wants kept between two sections goes
/// under a heading of its own; text without one, inside a section, is the app's while the
/// note is not final.
struct NoteBody {
    struct Located {
        let section: NoteSection
        let heading: Int?
        let marker: Int
        /// The line after the section: a heading, a marker, or the body's end.
        let end: Int
        var start: Int { heading ?? marker }
    }

    let lines: [Substring]
    /// The sections, in the order they stand. A marker repeated further down, or one this
    /// version does not know, is left as it is and only ends the section above it.
    let located: [Located]

    init(_ body: Substring) {
        lines = physicalLines(body)
        var headingLevel: [Int: Int] = [:]
        var markers: [Int: String] = [:]
        var fence: (character: Character, count: Int)?
        for (index, line) in lines.enumerated() {
            let content = lineContent(line)
            let indent = content.prefix { $0 == " " }.count
            let stripped = indent <= 3 ? content.dropFirst(indent) : ""
            let run = stripped.prefix { $0 == "`" || $0 == "~" }
            if let open = fence {
                if run.count >= open.count, run.allSatisfy({ $0 == open.character }),
                   stripped.dropFirst(run.count).allSatisfy(\.isWhitespace) {
                    fence = nil
                }
                continue
            }
            if run.count >= 3, let character = run.first, run.allSatisfy({ $0 == character }) {
                fence = (character, run.count)
                continue
            }
            let hashes = stripped.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), stripped.dropFirst(hashes).first.map({ $0 == " " || $0 == "\t" }) ?? true {
                headingLevel[index] = hashes
            }
            if let marker = Self.marker(content) { markers[index] = marker }
        }
        var located: [Located] = []
        var previousEnd = 0
        for marker in markers.keys.sorted() {
            guard let section = NoteSection(rawValue: markers[marker]!),
                  !located.contains(where: { $0.section == section }), marker >= previousEnd else { continue }
            var above = marker - 1
            while above >= previousEnd, isBlank(lines[above]) { above -= 1 }
            let heading = above >= previousEnd && headingLevel[above] != nil ? above : nil
            let level = heading.flatMap { headingLevel[$0] } ?? 2
            var end = marker + 1
            while end < lines.count, markers[end] == nil, (headingLevel[end] ?? 7) > level { end += 1 }
            located.append(Located(section: section, heading: heading, marker: marker, end: end))
            previousEnd = end
        }
        self.located = located
    }

    /// The id in a marker line, `<!-- speechtext:summary -->`.
    static func marker(_ content: Substring) -> String? {
        let trimmed = content.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("<!--"), trimmed.hasSuffix("-->") else { return nil }
        let inner = trimmed.dropFirst(4).dropLast(3).trimmingCharacters(in: .whitespaces)
        guard inner.hasPrefix("speechtext:") else { return nil }
        let id = inner.dropFirst("speechtext:".count)
        return id.isEmpty || id.contains(where: \.isWhitespace) ? nil : String(id)
    }

    /// What a section holds under its marker, blank lines at its ends left out, with "\n" for
    /// every line ending.
    func content(of section: Located) -> String {
        let inside = lines[(section.marker + 1)..<section.end].map(lineContent)
        guard let first = inside.firstIndex(where: { !$0.allSatisfy(\.isWhitespace) }),
              let last = inside.lastIndex(where: { !$0.allSatisfy(\.isWhitespace) }) else { return "" }
        return inside[first...last].joined(separator: "\n")
    }

    /// The body with each section in `contents` written anew and the rest as it stands. A
    /// section the body lacks goes after the nearest one before it in the note's order, or
    /// before the nearest one after it, or at the end. With `headings`, every section written
    /// gets its heading in their language; without, one keeps the heading it has.
    func written(_ contents: [NoteSection: String], headings: NoteWords?, words: NoteWords, newline: String) -> String {
        let order = NoteSection.allCases
        var before: [Int: [NoteSection]] = [:], after: [Int: [NoteSection]] = [:], atEnd: [NoteSection] = []
        for section in order where contents[section] != nil && !located.contains(where: { $0.section == section }) {
            let rank = order.firstIndex(of: section)!
            if let anchor = located.last(where: { order.firstIndex(of: $0.section)! < rank }) {
                after[anchor.marker, default: []].append(section)
            } else if let anchor = located.first(where: { order.firstIndex(of: $0.section)! > rank }) {
                before[anchor.marker, default: []].append(section)
            } else {
                atEnd.append(section)
            }
        }

        enum Block {
            case kept(String)
            case written(String, inserted: Bool)
        }
        var blocks: [Block] = []
        func write(_ section: NoteSection, over found: Located?) {
            let heading: String
            if headings == nil, let line = found?.heading {
                heading = String(lines[line]) + (lines[line].hasLineEnd ? "" : newline)
            } else {
                heading = "## " + oneLine((headings ?? words).heading(section)) + newline
            }
            var text = heading + section.marker + newline
            let content = Self.safe(contents[section] ?? "")
            if !content.isEmpty { text += newline + Self.lines(of: content, newline: newline) }
            blocks.append(.written(text, inserted: found == nil))
        }
        var next = 0
        for found in located {
            blocks.append(.kept(lines[next..<found.start].joined()))
            for section in before[found.marker] ?? [] { write(section, over: nil) }
            if contents[found.section] != nil {
                write(found.section, over: found)
            } else {
                blocks.append(.kept(lines[found.start..<found.end].joined()))
            }
            for section in after[found.marker] ?? [] { write(section, over: nil) }
            next = found.end
        }
        blocks.append(.kept(lines[next...].joined()))
        for section in atEnd { write(section, over: nil) }

        var out = ""
        var previousWritten = false
        for block in blocks {
            switch block {
            case .kept(let text):
                guard !text.isEmpty else { continue }
                if previousWritten { out += newline }
                out += text
                previousWritten = false
            case .written(let text, let inserted):
                if !out.isEmpty {
                    if !out.hasLineEnd { out += newline }
                    if previousWritten || (inserted && !(physicalLines(Substring(out)).last.map(isBlank) ?? true)) {
                        out += newline
                    }
                }
                out += text
                previousWritten = true
            }
        }
        return out
    }

    /// `text` with `newline` ending every line, the last included.
    static func lines(of text: String, newline: String) -> String {
        physicalLines(Substring(text)).map { lineContent($0) + newline }.joined()
    }

    /// A section's content made safer to find again: a heading of the section's level or
    /// above that starts its line is moved one below it, a line that would read as a marker
    /// is escaped, and a code fence left open is closed.
    static func safe(_ content: String) -> String {
        var out: [String] = []
        var fence: (character: Character, count: Int)?
        for line in physicalLines(Substring(content.trimmingCharacters(in: .newlines))).map(lineContent) {
            let run = line.prefix { $0 == "`" || $0 == "~" }
            if let open = fence {
                if run.count >= open.count, run.allSatisfy({ $0 == open.character }) { fence = nil }
                out.append(String(line))
                continue
            }
            if run.count >= 3, let character = run.first, run.allSatisfy({ $0 == character }) {
                fence = (character, run.count)
                out.append(String(line))
                continue
            }
            let hashes = line.prefix { $0 == "#" }.count
            if (1...2).contains(hashes), line.dropFirst(hashes).first.map({ $0 == " " || $0 == "\t" }) ?? true {
                out.append("###" + line.dropFirst(hashes))
            } else if marker(line) != nil {
                out.append("\\" + line)
            } else {
                out.append(String(line))
            }
        }
        if let open = fence { out.append(String(repeating: open.character, count: open.count)) }
        return out.joined(separator: "\n")
    }
}

extension NoteLine {
    /// Where the speaker's label sits in a transcript line, between `**` and `:**`.
    static func labelRange(in content: Substring) -> Range<Substring.Index>? {
        guard NoteLine(content) != nil, let open = content.range(of: "] **") else { return nil }
        var index = open.upperBound
        while index < content.endIndex {
            if content[index...].hasPrefix(":**") { return open.upperBound..<index }
            if content[index] == "\\" { index = content.index(after: index) }
            if index < content.endIndex { index = content.index(after: index) }
        }
        return nil
    }
}
