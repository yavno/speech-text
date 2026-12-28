// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - What is configured

/// How a note is written (docs/specs/2026-11-25-notetaker.md › The notes folder).
public enum NoteStyle: String, CaseIterable, Codable, Sendable {
    /// Properties, `[[wikilinks]]`, `- [ ]` tasks, and the audio embedded with `![[…]]`.
    case obsidian
    /// The same front matter and tasks, and `[text](path)` links.
    case markdown
    /// The same front matter and tasks; names written out, no links and no embeds.
    case plain
}

/// Where a note goes under the notes folder.
public enum NoteLayout: String, CaseIterable, Codable, Sendable {
    case oneFolder
    case byYear
    case byYearAndMonth
}

/// What becomes of a call's audio once it ends. A journal carries the choice its call began
/// with, so a recovery does what was chosen then (`CallJournalStart.audio`).
public enum NoteAudio: String, CaseIterable, Codable, Sendable {
    case besideNote
    case attachmentsFolder
    /// Kept until the note is final, then deleted; it never goes into the notes folder.
    case deleteWhenFinal
    /// Deleted when the call ends, so the live transcript is the final one.
    case doNotKeep
}

/// A section the app writes into a note. Each lies between a pair of markers that never
/// change language, the opening one on the line under its heading, so the heading is free to
/// be in the call's language (decision 23) and what the app owns ends where its own closing
/// marker says.
public enum NoteSection: String, CaseIterable, Sendable {
    case summary
    case actionItems = "action-items"
    case questions
    case transcript

    public var marker: String { "<!-- speechtext:\(rawValue) -->" }
    public var closingMarker: String { "<!-- /speechtext:\(rawValue) -->" }
}

/// Where a note is in its life (decision 22). While it is `recording` or `live` the call's
/// truth is in memory and in the journal, and the app writes the note from it; once it is
/// `final` the note is the truth, and the app writes to it only when the user asks.
public enum NoteStatus: String, CaseIterable, Sendable {
    /// The call is being recorded.
    case recording
    /// The call ended and the app still has work on it: a final pass or a summary running,
    /// waiting, or failed and offered again.
    case live
    case final
}

/// The notes folder's settings, as plain values. Where they are stored is the app's; the
/// defaults are the spec's table (*What is configured*).
public struct NoteChoices: Equatable, Sendable {
    public var style: NoteStyle
    public var layout: NoteLayout
    /// The file's name: `{date}`, `{time}`, `{app}` and `{title}` (`NotePlaces`).
    public var fileNamePattern: String
    /// `2026-11-25 14.02 Zoom`, and `2026-11-25 14.02 Weekly sync` when the calendar names
    /// the call: one pattern gives both, since `{title}` is the app's name when there is no
    /// title.
    public static let defaultFileNamePattern = "{date} {time} {title}"
    public var sections: Set<NoteSection>
    /// Whether a line's translation is quoted under it.
    public var writesTranslation: Bool
    public var audio: NoteAudio
    /// How the microphone track is named; empty is "Me", in the note's language, not linked.
    public var yourName: String

    public init(style: NoteStyle, layout: NoteLayout = .byYearAndMonth, fileNamePattern: String = NoteChoices.defaultFileNamePattern,
                sections: Set<NoteSection> = Set(NoteSection.allCases), writesTranslation: Bool = true,
                audio: NoteAudio = .attachmentsFolder, yourName: String = "") {
        self.style = style
        self.layout = layout
        self.fileNamePattern = fileNamePattern
        self.sections = sections
        self.writesTranslation = writesTranslation
        self.audio = audio
        self.yourName = yourName
    }
}

// MARK: - The words a note is written in

/// The words the app writes into a note — its headings, and the names of the people nobody
/// named — all in one language: the call's when the app ships it, the app's otherwise
/// (decision 23). They are looked up for a named language, not the one the app's windows
/// show, so a Spanish lesson gets Spanish headings in an app that runs in English.
public struct NoteWords: Sendable {
    public var language: String
    public var summary: String
    public var actionItems: String
    public var questions: String
    public var transcript: String
    /// The user, when they gave no name of their own.
    public var me: String
    /// What stands in a line that could not be transcribed.
    public var notTranscribed: String
    /// What stands in place of the lines of a call that had nothing to transcribe it with.
    public var noTranscript: String
    /// Someone the call track was told apart into, before anyone named them: "Speaker 2".
    public var speaker: @Sendable (Int) -> String

    public init(language: String, summary: String, actionItems: String, questions: String, transcript: String,
                me: String, notTranscribed: String, noTranscript: String, speaker: @escaping @Sendable (Int) -> String) {
        self.language = language
        self.summary = summary
        self.actionItems = actionItems
        self.questions = questions
        self.transcript = transcript
        self.me = me
        self.notTranscribed = notTranscribed
        self.noTranscript = noTranscript
        self.speaker = speaker
    }

    /// The words in `language` as the String Catalog has them, and in English for one it
    /// has not translated yet. `language` is one the app ships (`language(forCall:)`).
    public init(language: String) {
        let bundle = Self.bundle(for: language)
        let locale = Locale(identifier: language)
        self.init(
            language: language,
            summary: String(localized: "Summary", bundle: bundle, locale: locale,
                            comment: "A call's note: the heading of its summary. Written into the note file in the call's language, not shown in the app."),
            actionItems: String(localized: "Action items", bundle: bundle, locale: locale,
                                comment: "A call's note: the heading of the tasks agreed in the call. Written into the note file in the call's language."),
            questions: String(localized: "Questions", bundle: bundle, locale: locale,
                              comment: "A call's note: the heading of the questions the user asked about the call, with their answers. Written into the note file in the call's language."),
            transcript: String(localized: "Transcript", bundle: bundle, locale: locale,
                               comment: "A call's note: the heading of the call's transcript. Written into the note file in the call's language."),
            me: String(localized: "Me", bundle: bundle, locale: locale,
                       comment: "A call's note: how the user is named in the transcript when they gave no name of their own. One short word."),
            notTranscribed: String(localized: "(could not be transcribed)", bundle: bundle, locale: locale,
                                   comment: "A call's note: stands in place of the words of a transcript line that could not be turned into text, in brackets since nobody said it."),
            noTranscript: String(localized: "(not transcribed)", bundle: bundle, locale: locale,
                                 comment: "A call's note: stands under the Transcript heading in place of every line, when the call was recorded with no engine to turn it into text. In brackets since nobody said it."),
            speaker: { number in
                String(localized: "Speaker \(number)", bundle: bundle, locale: locale,
                       comment: "A call's note: someone else in the call before anyone named them. %lld is their number, counting from 1.")
            })
    }

    public func heading(_ section: NoteSection) -> String {
        switch section {
        case .summary: summary
        case .actionItems: actionItems
        case .questions: questions
        case .transcript: transcript
        }
    }

    /// The languages the app ships its words in.
    public static var shippedLanguages: [String] { Bundle.module.localizations.filter { $0 != "Base" } }

    /// The language the app's windows show.
    public static var appLanguage: String { Bundle.module.preferredLocalizations.first ?? "en" }

    /// The language a note's words are written in: the call's when the app ships it — "uk-UA"
    /// is the app's "uk" — and the app's own otherwise, or when the call's is not known.
    public static func language(forCall call: String?, shipped: [String] = shippedLanguages,
                                app: String = appLanguage) -> String {
        call.flatMap { AppLanguage.match($0, in: shipped) } ?? app
    }

    /// The call's language, for its note: the one the user named for it, or, where several
    /// are named or none, the one most of its lines are in — the first heard of those that
    /// tie. Nil while no line has a language.
    public static func callLanguage(named: [String], lines: [CallLine]) -> String? {
        if named.count == 1 { return named[0] }
        var counts: [String: Int] = [:]
        var first: [String: TimeInterval] = [:]
        for line in lines {
            guard let language = line.language else { continue }
            counts[language, default: 0] += 1
            first[language] = min(first[language] ?? line.start, line.start)
        }
        return counts.keys.max { a, b in
            counts[a]! != counts[b]! ? counts[a]! < counts[b]! : first[a]! > first[b]!
        }
    }

    /// The catalog's table for one language. `String(localized:)` alone answers in the
    /// language the app runs in, whatever language is asked of it; a table of its own answers
    /// in its own, and in English for a key it lacks.
    static func bundle(for language: String) -> Bundle {
        Bundle.module.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .module
    }
}

// MARK: - People

/// How a person is written into a note. The transcript names a person plainly on every
/// line; only the front matter links them — `participants` and `invited` — and only in the
/// Obsidian style, so a call gives a person's page one backlink, not one for every line they
/// said.
public enum NoteName {
    /// A person as the front matter lists them: linked in the Obsidian style, `[[Oksana]]`,
    /// and written out in the others, where a link needs a path and the app makes no page for
    /// anyone. A name Obsidian would read as something other than a page is written out too.
    public static func link(_ name: String, style: NoteStyle) -> String {
        let name = oneLine(name)
        guard style == .obsidian, !name.contains(where: { "[]|#^\\/:*\"<>?".contains($0) }) else { return name }
        return "[[\(name)]]"
    }

    /// The name a front matter entry stands for: "Oksana" for "[[Oksana]]".
    public static func name(of label: String) -> String {
        guard label.hasPrefix("[["), label.hasSuffix("]]"), label.count >= 4 else { return label }
        return String(label.dropFirst(2).dropLast(2))
    }

    /// A speaker as the transcript names them: the name the user gave them, or the note's word
    /// for one nobody named. The user is "Me" until they give the name the note uses for them.
    public static func name(speaker: Int, names: [Int: String], choices: NoteChoices, words: NoteWords) -> String {
        given(speaker, names: names, choices: choices) ?? (speaker == CallLine.user ? words.me : words.speaker(speaker))
    }

    /// The people who spoke, as `participants` lists them: the user first, then the others in
    /// the order they were first heard; a name someone gave linked, the note's own words not.
    public static func participants(_ lines: [CallLine], names: [Int: String], choices: NoteChoices,
                                    words: NoteWords) -> [String] {
        var speakers: [Int] = []
        for line in lines.sorted(by: { $0.place < $1.place }) where !speakers.contains(line.speaker) {
            speakers.append(line.speaker)
        }
        if let user = speakers.firstIndex(of: CallLine.user) { speakers.insert(speakers.remove(at: user), at: 0) }
        return speakers.map { speaker in
            given(speaker, names: names, choices: choices).map { link($0, style: choices.style) }
                ?? name(speaker: speaker, names: names, choices: choices, words: words)
        }
    }

    private static func given(_ speaker: Int, names: [Int: String], choices: NoteChoices) -> String? {
        let given = oneLine(speaker == CallLine.user ? choices.yourName : names[speaker] ?? "")
        return given.isEmpty ? nil : given
    }
}

/// A line of a note holds one paragraph: what came in on several lines is joined by spaces.
func oneLine(_ text: String) -> String {
    text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }.joined(separator: " ").trimmingCharacters(in: .whitespaces)
}

extension CallLine {
    /// Where the line stands among the others: its start, and zero for one that is no number or
    /// infinite, as its time is written, since a comparison with no number puts no order on any.
    fileprivate var place: TimeInterval { start.isFinite ? start : 0 }
}

// MARK: - The transcript's lines

/// One line of a note's transcript as the note holds it — `[00:12:41] **Oksana:** text`, one
/// paragraph, and its translation as a quote on the line under it. Part of the note's
/// contract: other programs read it. A note keeps less than `CallLine`: no track, no end, no
/// language, no mark of a person's change. What is read back is what the note says.
public struct NoteLine: Equatable, Sendable {
    /// Seconds into the recording, where to listen in the audio.
    public var time: Int
    /// The speaker's name as the line writes it: "Me", "Oksana", "Speaker 2".
    public var speaker: String
    public var text: String
    public var translation: String?

    public init(time: Int, speaker: String, text: String, translation: String? = nil) {
        self.time = time
        self.speaker = speaker
        self.text = text
        self.translation = translation
    }

    /// A call's lines as its note shows them, in the order they were said. One that could not be
    /// transcribed says so in the note's language.
    public static func lines(_ lines: [CallLine], names: [Int: String], choices: NoteChoices,
                             words: NoteWords) -> [NoteLine] {
        lines.sorted { $0.place < $1.place }.map { line in
            NoteLine(time: Int(min(max(line.place, 0), Double(latest))),
                     speaker: NoteName.name(speaker: line.speaker, names: names, choices: choices, words: words),
                     text: line.missing == nil ? line.text : words.notTranscribed, translation: choices.writesTranslation ? line.translation : nil)
        }
    }

    /// The transcript section's text: the audio's link or embed when there is one, then the
    /// lines, a blank line between each.
    public static func transcript(_ lines: [NoteLine], audio: String? = nil) -> String {
        var paragraphs = lines.map(\.markdown)
        if let audio, !audio.isEmpty { paragraphs.insert(audio, at: 0) }
        return paragraphs.joined(separator: "\n\n")
    }

    /// The lines a transcript's text holds. A line is found wherever it is, whatever is
    /// around it; a quote right under a line is its translation; text that is no line — the
    /// audio's embed, a sentence the user wrote between two lines — is no line of the call.
    public static func lines(inTranscript text: Substring) -> [NoteLine] {
        var lines: [NoteLine] = []
        var previousWasLine = false
        for physical in physicalLines(text) {
            let content = lineContent(physical)
            if let line = NoteLine(content) {
                lines.append(line)
                previousWasLine = true
            } else if previousWasLine, content.hasPrefix(">"), lines[lines.count - 1].translation == nil {
                lines[lines.count - 1].translation = content.dropFirst().trimmingCharacters(in: .whitespaces)
                previousWasLine = false
            } else {
                previousWasLine = false
            }
        }
        return lines
    }

    var markdown: String {
        let time = min(max(0, self.time), Self.latest)
        let hours = time / 3600, minutes = time / 60 % 60, seconds = time % 60
        var text = String(format: "[%02d:%02d:%02d]", hours, minutes, seconds) + " **" + Self.escaped(speaker) + ":**"
        let said = oneLine(self.text)
        if !said.isEmpty { text += " " + said }
        if let translation = translation.map(oneLine), !translation.isEmpty { text += "\n> " + translation }
        return text
    }

    /// The latest time a line can have: 68 years. Any later one is written as it, since a line
    /// with a clock past it would not read back.
    static let latest = Int(Int32.max)

    /// Reads `[hh:mm:ss] **speaker:** text`. A clock past `latest` is no time, and the line no
    /// line.
    init?(_ content: Substring) {
        let scalars = Array(content.unicodeScalars)
        guard scalars.first == "[", let close = scalars.firstIndex(of: "]") else { return nil }
        let clock = String(String.UnicodeScalarView(scalars[1..<close])).split(separator: ":", omittingEmptySubsequences: false)
        guard clock.count == 3, clock.allSatisfy({ $0.count >= 2 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let hours = Int(clock[0]), let minutes = Int(clock[1]), let seconds = Int(clock[2]),
              minutes < 60, seconds < 60, clock[1].count == 2, clock[2].count == 2, hours <= Self.latest / 3600,
              hours * 3600 + minutes * 60 + seconds <= Self.latest else { return nil }
        var index = close + 1
        guard scalars[index...].starts(with: " **".unicodeScalars) else { return nil }
        index += 3
        var label = String.UnicodeScalarView()
        while index < scalars.count, !scalars[index...].starts(with: ":**".unicodeScalars) {
            if scalars[index] == "\\", index + 1 < scalars.count, Self.asciiPunctuation.contains(scalars[index + 1]) {
                index += 1
            }
            label.append(scalars[index])
            index += 1
        }
        guard index < scalars.count, !label.isEmpty else { return nil }
        index += 3
        self.init(time: hours * 3600 + minutes * 60 + seconds, speaker: String(label),
                  text: String(String.UnicodeScalarView(scalars[index...])).trimmingCharacters(in: .whitespaces))
    }

    /// What a backslash escapes in Markdown.
    static let asciiPunctuation = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~".unicodeScalars)

    /// A name written into `**…:**`, Markdown's own characters escaped, so that it can
    /// neither end the bold early nor become markup — a link included.
    static func escaped(_ label: String) -> String {
        var out = ""
        for character in label {
            if "\\*_`[]<>".contains(character) { out.append("\\") }
            out.append(character)
        }
        return out
    }
}
