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
    /// The tracks that held any sound (`CallTrack`), written only when one of them held none:
    /// `[microphone]` is a call whose other side was not recorded, because macOS gave no
    /// permission for it or took it away. A note without the key has both.
    public var tracks: [String]?
    /// What each section the app writes now holds between its markers.
    public var sections: [NoteSection: String]

    public init(id: UUID, status: NoteStatus, app: String? = nil, title: String? = nil, started: NoteDate? = nil,
                ended: NoteDate? = nil, participants: [String]? = nil, invited: [String]? = nil,
                languages: [String]? = nil, translation: String? = nil, translationOfMine: String? = nil,
                engineLive: String? = nil, engineFinal: String? = nil, audio: String? = nil, tracks: [String]? = nil,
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
        self.tracks = tracks
        self.sections = sections
    }

    /// The front matter keys the app writes, in the order a new note has them.
    static let keys = ["schema", "id", "type", "app", "title", "started", "ended", "participants", "invited", "languages",
                       "translation", "translation_of_mine", "engine_live", "engine_final", "audio", "tracks", "status", "tags"]

    /// The note's text once this write is made over `existing`, the file as it is now (nil
    /// for a note not written yet). The keys the app writes, and the sections in `sections`
    /// that `choices` switch on, are replaced; everything else is kept byte for byte. A
    /// section switched off is never written, whoever asks.
    ///
    /// While the note is `recording` or `live` this is the call session's write, and a
    /// heading is written in `words`' language whatever the file's says. Any other note is
    /// final to the session — one whose `status` says `final`, and one whose `status` is
    /// missing, empty, a list or a word it does not know, since a guess there could write over
    /// the user's corrections — and is written only when the user asks (`askedByUser`): the
    /// final pass run again, which keeps the headings the note has and leaves it `final`
    /// whatever `status` says, so that no write hands a final note back to the session.
    ///
    /// A file that is there is written over only when it is this call's note beyond doubt:
    /// its front matter found where a note has it and holding nothing else, carrying this
    /// call's id, in this version of the contract (`NoteWriteRefusal`).
    public func written(over existing: String?, words: NoteWords, choices: NoteChoices,
                        askedByUser: Bool = false) throws -> String {
        let isNew = existing?.isEmpty ?? true
        let text = NoteText(existing ?? "")
        let matter = isNew ? FrontMatter() : try text.callMatter(for: id)
        var written = matter
        let isFinal = !isNew && NoteReading.status(in: matter) == .final
        if isFinal, !askedByUser { throw NoteWriteRefusal.final }

        func set(_ key: String, _ value: FrontMatter.Value?, _ quoting: FrontMatter.Quoting = .whenNeeded) {
            guard let value else { return }
            written.set(key, value, quoting: quoting, order: Self.keys, newline: text.newline)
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
        set("tracks", tracks.map(FrontMatter.Value.list))
        set("status", .text((isFinal ? .final : status).rawValue))
        // The user's tags are theirs: the app adds `call` to a list of plain text items, gives
        // a note with none — no key, nothing, or an unquoted null — `[call]`, and leaves any
        // other value exactly as it is.
        if !matter.keys.contains("tags") || matter.holdsNothing("tags") {
            set("tags", .list(["call"]))
        } else if let tags = matter.textList("tags"), !tags.contains("call") {
            set("tags", .list(tags + ["call"]))
        }

        let body = NoteBody(text.body).written(sections.filter { choices.sections.contains($0.key) },
                                                headings: isFinal ? nil : words, words: words, newline: text.newline)
        // A new note has a blank line under its front matter, as the spec's example does.
        return text.joined(matter: written, body: isNew ? text.newline + body : body)
    }
}

/// Why a write was not made. Each leaves the file as it was.
public enum NoteWriteRefusal: Error, Equatable {
    /// The file holds another call's note: a note is addressed by its id.
    case anotherCall(UUID)
    /// No front matter beyond doubt where a note has it — a line above it, its closing `---`
    /// gone, a line in it that no front matter holds, a key the app writes in a form it cannot
    /// read — or one with no id: nothing says the file is this call's note, or that it is not
    /// final.
    case notACallNote
    /// The note is final — or its `status` is not exactly `recording` or `live` — and the app
    /// writes to a final note only when the user asks.
    case final
    /// The note's `schema` is not this version's, read exactly, or is not there: another
    /// version wrote it, to a contract this one may not know.
    case otherSchema(String)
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
    /// What each section the note has holds between its markers, blank lines at its ends left out.
    public let sections: [NoteSection: String]
    /// Whether a write would take the file for a call's note (`NoteText.callMatter`).
    private let isCallNote: Bool

    public init(_ text: String) {
        let text = NoteText(text)
        frontMatter = text.frontMatter?.matter ?? FrontMatter()
        isCallNote = (try? text.callMatter()) != nil
        let body = NoteBody(text.body)
        sections = Dictionary(uniqueKeysWithValues: body.located.map { ($0.section, body.content(of: $0)) })
    }

    /// The name of the audio file the note names, however its style links it.
    var audioFile: String? {
        frontMatter.text("audio").map { (NoteName.name(of: $0) as NSString).lastPathComponent }
    }

    public var id: UUID? { frontMatter.text("id").flatMap(UUID.init(uuidString:)) }
    public var status: NoteStatus { Self.status(in: frontMatter) }

    /// The note is open to the call session only while its `status` reads exactly `recording`
    /// or `live`, as the app writes them. Anything else is final: `final`, "Final" typed by
    /// hand, a word it does not know, a list, an empty value or none — a guess there could
    /// write over the user's corrections.
    static func status(in matter: FrontMatter) -> NoteStatus {
        switch matter.text("status") {
        case NoteStatus.recording.rawValue: .recording
        case NoteStatus.live.rawValue: .live
        default: .final
        }
    }
    public var lines: [NoteLine] { sections[.transcript].map { NoteLine.lines(inTranscript: Substring($0)) } ?? [] }

    /// The note as the app would write it again; nil for a file that a write would refuse as no
    /// call's note, or as another version's. What such a file's front matter and sections hold
    /// can be read all the same.
    public var note: CallNote? {
        guard isCallNote, let id else { return nil }
        func text(_ key: String) -> String? { frontMatter.text(key) }
        return CallNote(id: id, status: status, app: text("app"), title: text("title"),
                        started: text("started").flatMap(NoteDate.init(text:)),
                        ended: text("ended").flatMap(NoteDate.init(text:)),
                        participants: frontMatter.list("participants"), invited: frontMatter.list("invited"),
                        languages: frontMatter.list("languages"), translation: text("translation"),
                        translationOfMine: text("translation_of_mine"), engineLive: text("engine_live"),
                        engineFinal: text("engine_final"), audio: text("audio"), tracks: frontMatter.list("tracks"),
                        sections: sections)
    }
}

// MARK: - What the user asks of a final note

/// The writes a `final` note takes, each only when the user asks for it. Each changes the
/// one thing it names and keeps the rest of the file as it is — the user's corrections in
/// the app's own sections included, since the note is now the truth. Each takes the call's
/// id and refuses a file that is not that call's note beyond doubt, as a session's write does,
/// and each changes the markers of the one section it writes and no others.
public enum NoteEdit {
    /// `block` added at the end of a section — a question and its answer, to Questions —
    /// with every line between its markers kept byte for byte: the block goes in above the
    /// closing one, with a blank line before it when there is none. A marker of that section
    /// that belongs to no pair, elsewhere in the note, has its line emptied as in any write of
    /// it. A section the note lacks is added in its place, under a heading in `words`' language;
    /// one switched off is refused.
    public static func appending(_ block: String, to section: NoteSection, in text: String, call: UUID,
                                 words: NoteWords, choices: NoteChoices) throws -> String {
        guard choices.sections.contains(section) else { throw NoteWriteRefusal.sectionOff(section) }
        let note = NoteText(text)
        let matter = try note.callMatter(for: call)
        let body = NoteBody(note.body)
        guard let found = body.located.first(where: { $0.section == section }) else {
            return note.joined(matter: matter,
                               body: body.written([section: block], headings: words, words: words, newline: note.newline))
        }
        let stray = body.strays(of: [section])
        let added = NoteBody.lines(of: NoteBody.escapingMarkers(block), newline: note.newline)
        var out = ""
        for index in body.lines.indices {
            if index == found.close, !added.isEmpty {
                if !isBlank(body.lines[index - 1]) { out += note.newline }
                out += added + note.newline
            }
            let line = body.lines[index]
            out += stray.contains(index) ? line[lineContent(line).endIndex...] : line
        }
        return note.joined(matter: matter, body: out)
    }

    /// A section made again: what is between its markers replaced — ticked boxes and hand
    /// corrections included, which the app says first — and its heading kept as it is. One
    /// switched off is refused.
    public static func replacing(_ section: NoteSection, with content: String, in text: String, call: UUID,
                                 words: NoteWords, choices: NoteChoices) throws -> String {
        guard choices.sections.contains(section) else { throw NoteWriteRefusal.sectionOff(section) }
        let note = NoteText(text)
        return note.joined(matter: try note.callMatter(for: call),
                           body: NoteBody(note.body).written([section: content], headings: nil, words: words,
                                                             newline: note.newline))
    }

    /// The two sections a summary is written into, made again in one write, and the note `final` with
    /// it where `isFinal` says so. One that is switched off is left out.
    static func summarizing(with summary: CallSummary, in text: String, call: UUID, isFinal: Bool, words: NoteWords, choices: NoteChoices) throws -> String {
        let note = NoteText(text)
        var matter = try note.callMatter(for: call)
        if isFinal { matter.set("status", .text(NoteStatus.final.rawValue), quoting: .whenNeeded, order: CallNote.keys, newline: note.newline) }
        let sections = [NoteSection.summary: summary.summary, .actionItems: summary.actionItems].filter { choices.sections.contains($0.key) }
        return note.joined(matter: matter, body: NoteBody(note.body).written(sections, headings: nil, words: words, newline: note.newline))
    }

    /// A speaker renamed — "Speaker 2" to "Taras": every transcript line that names them,
    /// and their entry in the participants, linked in the Obsidian style. Nothing else on
    /// those lines changes. A name typed as a link, `[[Taras]]`, is the name inside it; one
    /// that is empty or breaks a line is refused. The transcript's own orphan markers are
    /// dealt with as any write of it deals with them, and only when it has its pair.
    ///
    /// Refused where the note has a transcript and the section is switched off: its lines are
    /// not written then, and a rename of the participants alone would give one person two names.
    public static func renamingSpeaker(_ old: String, to new: String, in text: String, call: UUID,
                                       choices: NoteChoices) throws -> String {
        let new = NoteName.name(of: new.trimmingCharacters(in: .whitespaces)).trimmingCharacters(in: .whitespaces)
        guard !new.isEmpty, !new.contains(where: \.isNewline) else { throw NoteWriteRefusal.notAName }
        let old = NoteName.name(of: old)
        let note = NoteText(text)
        var matter = try note.callMatter(for: call)
        if let participants = matter.list("participants"), participants.contains(where: { NoteName.name(of: $0) == old }) {
            var renamed: [String] = []
            for entry in participants.map({ NoteName.name(of: $0) == old ? NoteName.link(new, style: choices.style) : $0 })
            where !renamed.contains(entry) {
                renamed.append(entry)
            }
            matter.set("participants", .list(renamed), quoting: .always, order: CallNote.keys, newline: note.newline)
        }
        let body = NoteBody(note.body)
        guard let transcript = body.located.first(where: { $0.section == .transcript }) else {
            return note.joined(matter: matter, body: String(note.body))
        }
        guard choices.sections.contains(.transcript) else { throw NoteWriteRefusal.sectionOff(.transcript) }
        var lines = body.lines.map(String.init)
        for index in body.strays(of: [.transcript]) { lines[index] = String(body.lines[index][lineContent(body.lines[index]).endIndex...]) }
        for index in transcript.open + 1..<transcript.close {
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

    /// The front matter of call `id`'s note, when the file is that beyond doubt.
    func callMatter(for id: UUID) throws -> FrontMatter {
        let (matter, found) = try callMatter()
        guard found == id else { throw NoteWriteRefusal.anotherCall(found) }
        return matter
    }

    /// The front matter and the id of a call's note, when the file is one beyond doubt: found
    /// where a note has it, holding nothing a note's front matter cannot hold, its `schema`
    /// there and exactly this version's, an id in it. The one rule for a reader and a write.
    func callMatter() throws -> (matter: FrontMatter, id: UUID) {
        guard let matter = frontMatter?.matter, matter.isCertain(owning: CallNote.keys, leaving: ["tags"]) else {
            throw NoteWriteRefusal.notACallNote
        }
        let schema = matter.text("schema"), found = matter.text("id").flatMap(UUID.init(uuidString:))
        // Front matter with neither is some other file's, not a note of another version.
        guard schema != nil || found != nil else { throw NoteWriteRefusal.notACallNote }
        guard schema == String(CallNote.schema) else { throw NoteWriteRefusal.otherSchema(schema ?? "") }
        guard let found else { throw NoteWriteRefusal.notACallNote }
        return (matter, found)
    }

    /// What in the note is not the app's: the lines of keys it does not write, tags other than
    /// the one it adds, and every line outside its sections that holds something.
    var usersText: [String] {
        let matter = (frontMatter?.matter.items ?? []).filter { item in
            guard let key = item.key else { return !item.raw.allSatisfy(\.isWhitespace) }
            return key == "tags" ? self.frontMatter?.matter.list(key) != ["call"] : !CallNote.keys.contains(key)
        }.map(\.raw)
        let body = NoteBody(body)
        let outside = body.lines.indices.filter { line in
            !isBlank(body.lines[line]) && !body.located.contains { ($0.start...$0.close).contains(line) }
        }
        return matter + outside.map { String(lineContent(body.lines[$0])) }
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

/// A note's body, with the app's sections found in it by their markers. A section is what
/// lies between `<!-- speechtext:summary -->` and `<!-- /speechtext:summary -->`, with the
/// heading line directly above the opening marker; everything else in the body is the user's.
/// No Markdown is read to find them — no heading, fence or underline decides anything — and a
/// marker counts when it is alone on its line, wherever that is.
///
/// A pair is an opening marker whose very next marker, among those of the sections this
/// version knows, is its own closing one; the first such pair of a section is the section.
/// Every other marker of a section — an opening with no closing, a closing with no opening,
/// one of two openings, the markers of a second pair, a marker caught between another
/// section's two — is an orphan. The text around an orphan is the user's. A write changes the
/// markers of the sections it writes and no others: it leaves the lines of their orphans empty
/// (`strays(of:)`), so the lines around keep their neighbours and no line of the user's ends up
/// as the heading above an opening marker, and leaves a damaged section it does not write
/// exactly as it is, so putting its missing marker back repairs it.
struct NoteBody {
    struct Marker: Equatable {
        let section: NoteSection
        let closes: Bool
    }

    struct Located {
        let section: NoteSection
        /// The heading line directly above the opening marker, when there is one.
        let heading: Int?
        let open: Int
        let close: Int
        var start: Int { heading ?? open }
    }

    let lines: [Substring]
    /// The sections, in the order they stand.
    let located: [Located]
    /// The lines of every marker that belongs to no pair, by section.
    let orphans: [NoteSection: [Int]]
    /// Every marker line, in order.
    private let markers: [(line: Int, marker: Marker)]

    init(_ body: Substring) {
        let lines = physicalLines(body)
        self.lines = lines
        markers = lines.indices.compactMap { index in Self.marker(lineContent(lines[index])).map { (index, $0) } }
        let pairs = Self.firstPairs(markers)
        located = pairs.values.sorted { $0.open < $1.open }.map { pair in
            let heading = pair.open > 0 && Self.isHeading(lineContent(lines[pair.open - 1])) ? pair.open - 1 : nil
            return Located(section: pair.section, heading: heading, open: pair.open, close: pair.close)
        }
        let paired = Set(pairs.values.flatMap { [$0.open, $0.close] })
        orphans = Dictionary(grouping: markers.filter { !paired.contains($0.line) }, by: \.marker.section)
            .mapValues { $0.map(\.line) }
    }

    struct Pair: Equatable {
        let section: NoteSection
        let open: Int
        let close: Int
    }

    /// Each section's first pair among `markers`: an opening marker whose next marker is its
    /// own closing one.
    private static func firstPairs(_ markers: [(line: Int, marker: Marker)]) -> [NoteSection: Pair] {
        var pairs: [NoteSection: Pair] = [:]
        var next = 0
        while next < markers.count {
            let (line, marker) = markers[next]
            if !marker.closes, next + 1 < markers.count, markers[next + 1].marker == Marker(section: marker.section, closes: true),
               pairs[marker.section] == nil {
                pairs[marker.section] = Pair(section: marker.section, open: line, close: markers[next + 1].line)
                next += 2
            } else {
                next += 1
            }
        }
        return pairs
    }

    /// The orphan lines of `sections` a write of them leaves empty: all of them, but one whose
    /// going would let markers of any section make a pair they do not make now — two orphans
    /// of a section not written closing around text that is the user's. That one stays, and
    /// the section it sits in keeps its damage until the user mends it.
    func strays(of sections: Set<NoteSection>) -> Set<Int> {
        let now = Self.firstPairs(markers)
        var empty = Set(sections.flatMap { orphans[$0] ?? [] })
        while !empty.isEmpty {
            let then = Self.firstPairs(markers.filter { !empty.contains($0.line) })
            let spans = Set(now.keys).union(then.keys).filter { now[$0] != then[$0] }.flatMap { [now[$0], then[$0]] }.compactMap { $0 }
            let held = empty.filter { line in spans.contains { $0.open < line && line < $0.close } }
            guard !held.isEmpty else { break }
            empty.subtract(held)
        }
        return empty
    }

    /// The marker a line is, alone on it but for spaces: `<!-- speechtext:summary -->` opens,
    /// `<!-- /speechtext:summary -->` closes. A section this version does not know is no
    /// section, and its markers are text.
    static func marker(_ content: Substring) -> Marker? {
        markerShape(content).flatMap { id, closes in NoteSection(rawValue: id).map { Marker(section: $0, closes: closes) } }
    }

    /// The id and the side of a marker-shaped line, whatever the id.
    private static func markerShape(_ content: Substring) -> (id: String, closes: Bool)? {
        let trimmed = content.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard trimmed.hasPrefix("<!--"), trimmed.hasSuffix("-->"), trimmed.count >= 7 else { return nil }
        var inner = Substring(trimmed.dropFirst(4).dropLast(3).trimmingCharacters(in: CharacterSet(charactersIn: " \t")))
        let closes = inner.hasPrefix("/")
        if closes { inner = inner.dropFirst() }
        guard inner.hasPrefix("speechtext:") else { return nil }
        let id = inner.dropFirst("speechtext:".count)
        return id.isEmpty || id.contains(where: \.isWhitespace) ? nil : (String(id), closes)
    }

    /// A heading line as the app writes one, `## Summary`: one to six `#` at the start, then a
    /// space or nothing.
    private static func isHeading(_ content: Substring) -> Bool {
        let hashes = content.prefix { $0 == "#" }.count
        return (1...6).contains(hashes) && (content.dropFirst(hashes).first.map { $0 == " " || $0 == "\t" } ?? true)
    }

    /// What a section holds between its markers, blank lines at its ends left out, with "\n"
    /// for every line ending.
    func content(of section: Located) -> String {
        let inside = lines[(section.open + 1)..<section.close].map(lineContent)
        guard let first = inside.firstIndex(where: { !$0.allSatisfy(\.isWhitespace) }),
              let last = inside.lastIndex(where: { !$0.allSatisfy(\.isWhitespace) }) else { return "" }
        return inside[first...last].joined(separator: "\n")
    }

    /// The body with each section in `contents` written anew, the orphan lines of those
    /// sections left empty (`strays(of:)`), and every other line as it stands. A section the body has no pair for goes after the pair
    /// of the nearest section before it in the note's order, or else before the pair of the
    /// nearest one after it, or else at the end. With `headings`, every section written gets
    /// its heading in their language; without, one keeps the heading line it has, byte for byte,
    /// or has none.
    func written(_ contents: [NoteSection: String], headings: NoteWords?, words: NoteWords, newline: String) -> String {
        let order = NoteSection.allCases
        var before: [Int: [NoteSection]] = [:], after: [Int: [NoteSection]] = [:], atEnd: [NoteSection] = []
        for section in order where contents[section] != nil && !located.contains(where: { $0.section == section }) {
            let rank = order.firstIndex(of: section)!
            if let anchor = located.filter({ order.firstIndex(of: $0.section)! < rank })
                .max(by: { order.firstIndex(of: $0.section)! < order.firstIndex(of: $1.section)! }) {
                after[anchor.close, default: []].append(section)
            } else if let anchor = located.filter({ order.firstIndex(of: $0.section)! > rank })
                .min(by: { order.firstIndex(of: $0.section)! < order.firstIndex(of: $1.section)! }) {
                before[anchor.start, default: []].append(section)
            } else {
                atEnd.append(section)
            }
        }
        let stray = strays(of: Set(contents.keys))

        enum Piece {
            case user(Substring)
            case section(String, new: Bool)
        }
        var pieces: [Piece] = []
        func write(_ section: NoteSection, over found: Located?) {
            var text = ""
            if let headings {
                text = "## " + oneLine(headings.heading(section)) + newline
            } else if let line = found?.heading {
                text = String(lines[line])
            } else if found == nil {
                text = "## " + oneLine(words.heading(section)) + newline
            }
            text += section.marker + newline
            let content = Self.escapingMarkers(contents[section] ?? "")
            if !content.isEmpty { text += newline + Self.lines(of: content, newline: newline) + newline }
            pieces.append(.section(text + section.closingMarker + newline, new: found == nil))
        }
        var index = 0
        while index < lines.count {
            if let found = located.first(where: { $0.start == index }) {
                for section in before[found.start] ?? [] { write(section, over: nil) }
                if contents[found.section] != nil {
                    write(found.section, over: found)
                } else {
                    pieces.append(.section(lines[found.start...found.close].joined(), new: false))
                }
                for section in after[found.close] ?? [] { write(section, over: nil) }
                index = found.close + 1
            } else {
                pieces.append(.user(stray.contains(index) ? lines[index][lineContent(lines[index]).endIndex...] : lines[index]))
                index += 1
            }
        }
        for section in atEnd { write(section, over: nil) }

        // The user's lines go out as they came. A section that follows them starts on a line
        // of its own; two sections side by side, one of them new, get a blank line between.
        var out = ""
        var last: (isSection: Bool, new: Bool)?
        for piece in pieces {
            switch piece {
            case .user(let line):
                out += line
                last = (false, false)
            case .section(let text, let new):
                if !out.isEmpty, !out.hasLineEnd { out += newline }
                if let last, last.isSection, last.new || new { out += newline }
                out += text
                last = (true, new)
            }
        }
        return out
    }

    /// `text` with `newline` ending every line, the last included.
    static func lines(of text: String, newline: String) -> String {
        physicalLines(Substring(text)).map { lineContent($0) + newline }.joined()
    }

    /// What the app writes into a section, as `content(of:)` will read it back, so that a
    /// write settles at once: its lines without what ended them, blank ones at the ends left
    /// out; and every line that has a marker's shape — whatever section it names — escaped with
    /// a backslash, so that nothing in a summary a model wrote can open or close a section.
    static func escapingMarkers(_ content: String) -> String {
        let lines = physicalLines(Substring(content)).map { line in
            var content = lineContent(line)
            while content.utf8.last == 0x0D || content.utf8.last == 0x0A { content = content.dropLast() }
            return content
        }
        guard let first = lines.firstIndex(where: { !$0.allSatisfy(\.isWhitespace) }),
              let last = lines.lastIndex(where: { !$0.allSatisfy(\.isWhitespace) }) else { return "" }
        return lines[first...last].map { markerShape($0) == nil ? String($0) : "\\" + $0 }.joined(separator: "\n")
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
