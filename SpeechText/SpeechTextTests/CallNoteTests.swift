// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import SpeechTextCore

/// The spec's example call (docs/specs/2026-11-25-notetaker.md › The note), built directly.
enum NoteExample {
    static let id = UUID(uuidString: "6f1d2c4e-9a3b-4c57-8e21-0b5a7d3f9c10")!
    static let started = NoteDate(text: "2026-11-25T14:02:17+02:00")!
    static let ended = NoteDate(text: "2026-11-25T14:47:03+02:00")!
    static let english = NoteWords(language: "en")
    static let ukrainian = NoteWords(language: "uk", summary: "Підсумок", actionItems: "Завдання", questions: "Питання",
                                     transcript: "Стенограма", me: "Я", notTranscribed: "(не вдалося транскрибувати)", noTranscript: "(not transcribed)", speaker: { "Мовець \($0)" })
    static let spanish = NoteWords(language: "es", summary: "Resumen", actionItems: "Tareas", questions: "Preguntas",
                                   transcript: "Transcripción", me: "Yo", notTranscribed: "(no se pudo transcribir)", noTranscript: "(not transcribed)", speaker: { "Hablante \($0)" })

    static let lines = [
        CallLine(track: .microphone, speaker: CallLine.user, start: 4.2, end: 6, text: "Shall we start?", language: "en"),
        CallLine(track: .call, speaker: 1, start: 9.9, end: 12, text: "We ship on Friday.", language: "en",
                 translation: "Ми випускаємо в п'ятницю."),
        CallLine(track: .call, speaker: 2, start: 761, end: 765, text: "Agreed.", language: "en", translation: "Згода."),
    ]
    static let names = [1: "Oksana"]

    /// The audio's link in each style, as `NotePlaces` gives it for this call.
    static func audio(_ style: NoteStyle) -> (frontMatter: String, body: String?) {
        switch style {
        case .obsidian: ("[[2026-11-25 14.02 Zoom.m4a]]", "![[2026-11-25 14.02 Zoom.m4a]]")
        case .markdown: ("attachments/2026-11-25 14.02 Zoom.m4a",
                         "[2026-11-25 14.02 Zoom.m4a](attachments/2026-11-25%2014.02%20Zoom.m4a)")
        case .plain: ("attachments/2026-11-25 14.02 Zoom.m4a", nil)
        }
    }

    static func note(style: NoteStyle, status: NoteStatus = .live, words: NoteWords = english) -> CallNote {
        let choices = NoteChoices(style: style)
        let link = audio(style)
        return CallNote(
            id: id, status: status, app: "Zoom", title: "Weekly sync", started: started, ended: ended,
            participants: NoteName.participants(lines, names: names, choices: choices, words: words),
            invited: ["Oksana", "Taras"].map { NoteName.link($0, style: style) }, languages: ["uk", "en"],
            translation: "uk", engineLive: "groq/whisper-large-v3-turbo", engineFinal: "elevenlabs/scribe_v2",
            audio: link.frontMatter,
            sections: [
                .summary: "",
                .actionItems: "- [ ] …",
                .questions: "",
                .transcript: NoteLine.transcript(NoteLine.lines(lines, names: names, choices: choices, words: words),
                                                 audio: link.body),
            ])
    }

    static let obsidian = """
        ---
        schema: 1
        id: 6f1d2c4e-9a3b-4c57-8e21-0b5a7d3f9c10
        type: call
        app: Zoom
        title: Weekly sync
        started: 2026-11-25T14:02:17+02:00
        ended: 2026-11-25T14:47:03+02:00
        participants: ["Me", "[[Oksana]]", "Speaker 2"]
        invited: ["[[Oksana]]", "[[Taras]]"]
        languages: [uk, en]
        translation: uk
        engine_live: groq/whisper-large-v3-turbo
        engine_final: elevenlabs/scribe_v2
        audio: "[[2026-11-25 14.02 Zoom.m4a]]"
        status: live
        tags: [call]
        ---

        ## Summary
        <!-- speechtext:summary -->
        <!-- /speechtext:summary -->

        ## Action items
        <!-- speechtext:action-items -->

        - [ ] …

        <!-- /speechtext:action-items -->

        ## Questions
        <!-- speechtext:questions -->
        <!-- /speechtext:questions -->

        ## Transcript
        <!-- speechtext:transcript -->

        ![[2026-11-25 14.02 Zoom.m4a]]

        [00:00:04] **Me:** Shall we start?

        [00:00:09] **Oksana:** We ship on Friday.
        > Ми випускаємо в п'ятницю.

        [00:12:41] **Speaker 2:** Agreed.
        > Згода.

        <!-- /speechtext:transcript -->

        """
}

// MARK: - The words a note is written in (CallNote.swift)

final class NoteWordsTests: XCTestCase {

    /// The lookup a note's headings go through answers in the language asked of it, not the
    /// one the test run is in: a key the catalog has translated comes back in Ukrainian.
    func testATableAnswersInItsOwnLanguage() {
        let uk = NoteWords.bundle(for: "uk")
        XCTAssertEqual(String(localized: "Your server", bundle: uk), "Ваш сервер")
        XCTAssertEqual(String(localized: "Your server", bundle: NoteWords.bundle(for: "en")), "Your server")
    }

    func testTheEnglishWords() {
        let words = NoteWords(language: "en")
        XCTAssertEqual(NoteSection.allCases.map(words.heading), ["Summary", "Action items", "Questions", "Transcript"])
        XCTAssertEqual(words.me, "Me")
        XCTAssertEqual(words.speaker(2), "Speaker 2")
    }

    func testTheShippedLanguagesAreTheCatalogs() {
        XCTAssertEqual(Set(NoteWords.shippedLanguages), ["en", "es", "uk"])
    }

    /// Decision 23: the call's language when the app ships it, the app's otherwise.
    func testTheCallsLanguageWhenTheAppShipsIt() {
        let shipped = ["en", "es", "uk"]
        XCTAssertEqual(NoteWords.language(forCall: "uk", shipped: shipped, app: "en"), "uk")
        XCTAssertEqual(NoteWords.language(forCall: "uk-UA", shipped: shipped, app: "en"), "uk")
        XCTAssertEqual(NoteWords.language(forCall: "es-MX", shipped: shipped, app: "uk"), "es")
        XCTAssertEqual(NoteWords.language(forCall: "de", shipped: shipped, app: "es"), "es")
        XCTAssertEqual(NoteWords.language(forCall: nil, shipped: shipped, app: "uk"), "uk")
    }

    /// The one the user named; with several named or none, the one most lines are in, the
    /// first heard of a tie.
    func testTheCallsLanguageIsTheNamedOneOrTheMostSpoken() {
        func line(_ start: TimeInterval, _ language: String?) -> CallLine {
            CallLine(track: .call, speaker: 1, start: start, end: start + 1, text: "…", language: language)
        }
        let lines = [line(0, "es"), line(1, "uk"), line(2, "uk"), line(3, nil)]
        XCTAssertEqual(NoteWords.callLanguage(named: ["es"], lines: lines), "es")
        XCTAssertEqual(NoteWords.callLanguage(named: [], lines: lines), "uk")
        XCTAssertEqual(NoteWords.callLanguage(named: ["uk", "es"], lines: lines), "uk")
        XCTAssertEqual(NoteWords.callLanguage(named: [], lines: [line(5, "uk"), line(1, "es")]), "es")
        XCTAssertNil(NoteWords.callLanguage(named: ["uk", "es"], lines: [line(0, nil)]))
    }
}

/// SplitMix64: small, and the same numbers on every Mac.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func below(_ count: Int) -> Int { Int(next() % UInt64(max(count, 1))) }
}

// MARK: - The front matter (NoteFrontMatter.swift)

final class NoteFrontMatterTests: XCTestCase {

    private func matter(_ text: String) -> FrontMatter { FrontMatter(raw: Substring(text)) }

    func testTheSpecsExampleReadsBack() {
        let reading = NoteReading(NoteExample.obsidian)
        XCTAssertEqual(reading.id, NoteExample.id)
        XCTAssertEqual(reading.status, .live)
        XCTAssertEqual(reading.frontMatter.list("participants"), ["Me", "[[Oksana]]", "Speaker 2"])
        XCTAssertEqual(reading.frontMatter.list("languages"), ["uk", "en"])
        XCTAssertEqual(reading.frontMatter.text("audio"), "[[2026-11-25 14.02 Zoom.m4a]]")
        XCTAssertEqual(reading.frontMatter.text("schema"), "1")
        XCTAssertEqual(reading.note?.started, NoteExample.started)
    }

    /// What YAML would read as a number, a date, true or null, a list or a comment is quoted;
    /// ordinary words are not.
    func testQuotesWhatWouldReadAsSomethingElse() {
        for text in ["", " lead", "trail ", "true", "No", "null", "~", "1.5", "42", "2026-11-25", "14:02", "a: b", "#tag",
                     "x #y", "[x]", "{x}", "- x", "'q'", "\"q\"", "*ref", "&anchor", "!tag", "|", ">", "@at", "`tick`",
                     "line\nbreak", "end:", "1_000", "0b101", "0o17", "017", "+1", ".5", "1e3", "1:20", "=", "<<", "a\u{92}b",
                     "\u{FFFE}", "x\u{FFFF}"] {
            XCTAssertTrue(FrontMatter.needsQuotes(text, inList: false), text)
        }
        for text in ["Weekly sync", "Zoom", "groq/whisper-large-v3-turbo", "uk", "Оксана", "call", "Speaker 2", "it's",
                     "2026 planning", "a=b"] {
            XCTAssertFalse(FrontMatter.needsQuotes(text, inList: false), text)
        }
        XCTAssertTrue(FrontMatter.needsQuotes("a, b", inList: true))
        XCTAssertFalse(FrontMatter.needsQuotes("a, b", inList: false))
        for text in ["a?b", "a:b", ".?/>"] {
            XCTAssertTrue(FrontMatter.needsQuotes(text, inList: true), text)
            XCTAssertFalse(FrontMatter.needsQuotes(text, inList: false), text)
        }
    }

    func testAnyTextReadsBackAsItWasWritten() {
        let texts = ["plain", "with \"quotes\"", "back\\slash", "new\nline", "tab\there", "colon: here", "# hash",
                     "[[Oksana]]", "Ми випускаємо", "emoji 👩‍👩‍👧", "'single'", "", "trailing ", "\u{2028}", "nul\u{0}",
                     "true", "0x1F", "a, b]"]
        for text in texts {
            let written = matter(FrontMatter.line("k", .text(text), quoting: .whenNeeded, newline: "\n"))
            XCTAssertEqual(written.text("k"), text, text)
        }
        let list = matter(FrontMatter.line("k", .list(texts), quoting: .whenNeeded, newline: "\n"))
        XCTAssertEqual(list.list("k"), texts)
        XCTAssertEqual(matter(FrontMatter.line("k", .list(texts), quoting: .always, newline: "\n")).list("k"), texts)
    }

    /// A value that begins with what joins the character before it — a variation selector,
    /// a zero-width joiner or non-joiner, a combining or spacing mark, a skin tone — would
    /// merge with the space after the colon, so it is quoted, and reads back as written.
    func testAValueThatBeginsWithAJoinerReadsBack() throws {
        let titles = ["\u{FE0F} Standup", "\u{200C}جلسه هفتگی", "\u{200D}x", "\u{0301}Accent", "\u{1F3FB} tone", "\u{093F}x",
                      "\u{E0100}x", "\u{20DD}"]
        for title in titles {
            XCTAssertTrue(FrontMatter.needsQuotes(title, inList: false), title)
            XCTAssertEqual(matter(FrontMatter.line("title", .text(title), quoting: .whenNeeded, newline: "\n")).text("title"), title)
            let call = CallNote(id: NoteExample.id, status: .live, title: title, participants: [title], sections: [:])
            let first = try call.written(over: nil, words: NoteExample.english, choices: NoteChoices(style: .obsidian))
            XCTAssertEqual(NoteReading(first).frontMatter.text("title"), title)
            XCTAssertEqual(NoteReading(first).frontMatter.list("participants"), [title])
            XCTAssertEqual(try call.written(over: first, words: NoteExample.english, choices: NoteChoices(style: .obsidian)), first)
        }
    }

    /// A key is read scalar by scalar too, and a quoted key holds what it likes: two of the
    /// user's that differ after a colon are two keys.
    func testQuotedKeysAreTheirOwn() {
        let block = matter("\"Meeting: goal\": ship\n\"Meeting: owner\": Oksana\n'it''s': x\n\"\\u00e9\": y\n")
        XCTAssertEqual(block.keys, ["Meeting: goal", "Meeting: owner", "it's", "é"])
        XCTAssertEqual(block.text("Meeting: goal"), "ship")
        XCTAssertEqual(block.text("Meeting: owner"), "Oksana")
        XCTAssertTrue(block.isCertain(owning: CallNote.keys))
        XCTAssertFalse(matter("\"Meeting: goal\"x: ship\n").isCertain(owning: CallNote.keys))
    }

    /// A character a strict YAML reader refuses in a file — a C0 or C1 control, U+FFFE,
    /// U+FFFF — is written escaped, so the front matter holds only what YAML allows, and reads
    /// back as it was.
    func testWhatAStrictReaderRefusesIsWrittenEscaped() {
        var refused = (0x00...0x1F).map { $0 } + [0x7F] + (0x80...0x9F).map { $0 } + [0xFFFE, 0xFFFF]
        refused.removeAll { [0x09, 0x0A, 0x0D, 0x85].contains($0) }
        for value in refused {
            let text = "a" + String(Unicode.Scalar(UInt32(value))!) + "b"
            for line in [FrontMatter.line("title", .text(text), quoting: .whenNeeded, newline: "\n"),
                         FrontMatter.line("participants", .list([text, "c"]), quoting: .always, newline: "\n")] {
                XCTAssertTrue(line.unicodeScalars.allSatisfy(NoteFrontMatterRandomTests.allowedInYAML), String(value, radix: 16))
            }
            XCTAssertEqual(matter(FrontMatter.line("title", .text(text), quoting: .whenNeeded, newline: "\n")).text("title"), text)
        }
        XCTAssertEqual(FrontMatter.line("k", .text("a\u{92}b"), quoting: .whenNeeded, newline: "\n"), "k: \"a\\x92b\"\n")
        XCTAssertEqual(FrontMatter.line("k", .text("\u{FFFE}"), quoting: .whenNeeded, newline: "\n"), "k: \"\\uFFFE\"\n")
    }

    /// Obsidian's Properties write a list one item a line once the user edits it there. Its
    /// items share one indentation, or none: YAML takes one set deeper for more of the item
    /// above it and refuses one set shallower, so neither is read here.
    func testAListOneItemALineIsRead() {
        for indent in ["", "  ", "    "] {
            let block = matter("tags:\n\(indent)- call\n\n\(indent)- \"work: q4\"\n\(indent)- loose\nnext: 1\n")
            XCTAssertEqual(block.list("tags"), ["call", "work: q4", "loose"], indent.debugDescription)
            XCTAssertEqual(block.text("next"), "1")
        }
        for uneven in ["  - work\n- urgent\n", "- work\n  - urgent\n", "  - a\n    - b\n  - c\n"] {
            XCTAssertNil(matter("tags:\n" + uneven)["tags"], uneven)
            XCTAssertEqual(matter("tags:\n" + uneven).keys, ["tags"], uneven)
        }
        XCTAssertEqual(matter("empty:\n").text("empty"), "")
        XCTAssertEqual(matter("k: plain # a comment\n").text("k"), "plain")
        XCTAssertEqual(matter("k: 'it''s'\n").text("k"), "it's")
        XCTAssertEqual(matter("k: [a, 'b, c', \"d\"]\n").list("k"), ["a", "b, c", "d"])
        XCTAssertEqual(matter("k: []\n").list("k"), [])
        XCTAssertEqual(matter("url: http://x.y/z\n").text("url"), "http://x.y/z")
        XCTAssertEqual(matter("a:b: c\n").text("a:b"), "c")
    }

    /// The escapes YAML 1.2 defines inside double quotes are read as it reads them; any other
    /// makes the value one a YAML reader refuses, and it is no value here either — so a note
    /// whose `status` holds one is not open to the session.
    func testOnlyYAMLsEscapesAreRead() {
        for (written, read) in [("\\0", "\u{0}"), ("\\a", "\u{7}"), ("\\b", "\u{8}"), ("\\t", "\t"), ("\\\t", "\t"), ("\\n", "\n"),
                                ("\\v", "\u{B}"), ("\\f", "\u{C}"), ("\\r", "\r"), ("\\e", "\u{1B}"), ("\\ ", " "), ("\\\"", "\""),
                                ("\\/", "/"), ("\\\\", "\\"), ("\\N", "\u{85}"), ("\\_", "\u{A0}"), ("\\L", "\u{2028}"),
                                ("\\P", "\u{2029}"), ("\\x41", "A"), ("\\u042f", "Я"), ("\\U0001F469", "👩")] {
            XCTAssertEqual(matter("k: \"<\(written)>\"\n").text("k"), "<\(read)>", written)
            XCTAssertEqual(matter("k: [\"<\(written)>\"]\n").list("k"), ["<\(read)>"], written)
        }
        for unknown in ["\\l", "\\q", "\\1", "\\'", "\\é", "\\x4", "\\x+1", "\\u-001", "\\uD800", "\\U00110000"] {
            XCTAssertNil(matter("k: \"\(unknown)\"\n")["k"], unknown)
            XCTAssertNil(matter("k: [\"\(unknown)\"]\n")["k"], unknown)
            XCTAssertEqual(matter("\"k\(unknown)\": x\n").keys, [], unknown)
        }
        let odd = NoteExample.obsidian.replacingOccurrences(of: "status: live", with: "status: \"\\live\"")
        XCTAssertEqual(NoteReading(odd).status, .final)
        XCTAssertThrowsError(try NoteExample.note(style: .obsidian).written(over: odd, words: NoteExample.english,
                                                                            choices: NoteChoices(style: .obsidian))) {
            XCTAssertEqual($0 as? NoteWriteRefusal, .notACallNote)
        }
    }

    /// A form outside the subset is no value to read, and is kept as it was.
    func testWhatIsNotReadIsKeptAsItWas() {
        let raw = "nested:\n  a: 1\n  b: [x]\nblock: |\n  two\n  lines\n# a comment\n\nweird: [a, [b]]\n"
        var front = matter(raw)
        XCTAssertNil(front["nested"])
        XCTAssertNil(front["block"])
        XCTAssertNil(front["weird"])
        XCTAssertEqual(front.keys, ["nested", "block", "weird"])
        front.set("status", .text("live"), order: CallNote.keys, newline: "\n")
        XCTAssertEqual(front.raw, raw + "status: live\n")
    }

    /// A value that says the same is not rewritten, so a list the user reflowed keeps its form.
    func testAnUnchangedValueKeepsItsForm() {
        var front = matter("participants:\n  - Me\n  - \"[[Oksana]]\"\n")
        let before = front.raw
        front.set("participants", .list(["Me", "[[Oksana]]"]), quoting: .always, order: CallNote.keys, newline: "\n")
        XCTAssertEqual(front.raw, before)
        front.set("participants", .list(["Me"]), quoting: .always, order: CallNote.keys, newline: "\n")
        XCTAssertEqual(front.raw, "participants: [\"Me\"]\n")
    }

    func testADateKeepsItsOffset() {
        XCTAssertEqual(NoteExample.started.secondsFromGMT, 7200)
        XCTAssertEqual(NoteExample.started.date, Date(timeIntervalSince1970: 1_795_608_137))
        XCTAssertEqual(NoteExample.started.text, "2026-11-25T14:02:17+02:00")
        let india = NoteDate(date: NoteExample.started.date, secondsFromGMT: 19800)
        XCTAssertEqual(india.text, "2026-11-25T17:32:17+05:30")
        XCTAssertEqual(NoteDate(date: NoteExample.started.date, secondsFromGMT: -12600).text, "2026-11-25T08:32:17-03:30")
        XCTAssertEqual(NoteDate(text: india.text), india)
        XCTAssertEqual(NoteDate(text: "2026-11-25T12:02:17Z")?.date, NoteExample.started.date)
        XCTAssertEqual(NoteDate(text: "2026-11-25T12:02:17.250+0000")?.date, NoteExample.started.date)
        XCTAssertEqual(NoteDate(NoteExample.started.date, in: TimeZone(identifier: "Europe/Kyiv")!), NoteExample.started)
        for text in ["2026-11-25T14:02:17", "2026-13-01T00:00:00Z", "2026-02-30T00:00:00Z", "2026-11-25T24:00:00Z",
                     "2026-11-25", "26-11-25T14:02:17Z", "2026-11-25T14:02:17+02:00 x", "2026-11-25T14:02:17+19:00"] {
            XCTAssertNil(NoteDate(text: text), text)
        }
    }

    /// An offset no clock has — passed in, or read from a journal a disk spoiled — is brought to
    /// the furthest one a note can write: the date still names its instant, reads back, and
    /// nothing traps on it.
    func testAnOffsetNoClockHasIsBroughtToOneThatReadsBack() throws {
        let date = NoteExample.started.date
        for (offset, text) in [(Int.max, "2026-11-26T06:02:17+18:00"), (64_801, "2026-11-26T06:02:17+18:00"),
                               (64_800, "2026-11-26T06:02:17+18:00"), (-64_801, "2026-11-24T18:02:17-18:00"),
                               (Int.min, "2026-11-24T18:02:17-18:00")] {
            let passed = NoteDate(date: date, secondsFromGMT: offset)
            XCTAssertEqual(passed.text, text)
            XCTAssertEqual(NoteDate(text: passed.text), passed)
            let stored = "{\"date\":\(date.timeIntervalSinceReferenceDate),\"secondsFromGMT\":\(offset)}"
            XCTAssertEqual(try JSONDecoder().decode(NoteDate.self, from: Data(stored.utf8)), passed)
        }
        let india = NoteDate(date: date, secondsFromGMT: 19_800)
        XCTAssertEqual(try JSONDecoder().decode(NoteDate.self, from: JSONEncoder().encode(india)), india)
    }
}

/// Every value the app writes into the front matter, drawn at random from the characters
/// that trouble a reader most — YAML's indicators, quotes and escapes, line breaks, controls,
/// invisible format characters, joiners, combining and spacing marks, variation selectors,
/// skin tones, flags, other scripts — reads back exactly as written, and the app takes the
/// note it wrote: the next write, with the same values or new ones, is made, and a write with
/// nothing new changes nothing. Seeded, so a failure is the same on every run.
final class NoteFrontMatterRandomTests: XCTestCase {

    private static let scalars: [Unicode.Scalar] = {
        let text = "aZ09 \t\n\r-?:,[]{}#&*!|>'\"%@`\\/.~=+_;()<>^$"
            + "\u{0}\u{7}\u{1B}\u{7F}\u{85}\u{2028}\u{2029}"
            + "\u{200B}\u{200C}\u{200D}\u{2060}\u{FEFF}\u{202E}\u{00AD}\u{061C}\u{E0067}"
            + "\u{0301}\u{0327}\u{20DD}\u{093F}\u{0E31}"
            + "\u{FE0E}\u{FE0F}\u{E0100}"
            + "\u{1F3FB}\u{1F3FF}\u{1F469}\u{1F44D}\u{1F1FA}\u{1F1E6}\u{2764}"
            + "\u{A0}\u{2003}\u{3000}"
            + "яéهجلسه中𝒜\u{E000}\u{FFFD}\u{FFFE}\u{FFFF}"
            + "\u{80}\u{92}\u{9F}"
        return Array(text.unicodeScalars)
    }()

    private static let words = ["true", "No", "null", "~", "1.5", "42", "0x1F", "2026-11-25", "14:02", "- x", "a: b", "x #y",
                                "[[Oksana]]", "live", "call", "<!-- speechtext:summary -->", "---", "...", "=", "<<", "0b101",
                                "1_000", "1:20", "017", "y", "Off", ".NaN"]

    /// What YAML lets stand in a file (YAML 1.2, 5.1, `c-printable`), written out here rather
    /// than asked of the writer: a strict reader refuses the whole front matter over one
    /// character outside it.
    static func allowedInYAML(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return value == 0x09 || value == 0x0A || value == 0x0D || (0x20...0x7E).contains(value) || value == 0x85
            || (0xA0...0xD7FF).contains(value) || (0xE000...0xFFFD).contains(value) || (0x10000...0x10FFFF).contains(value)
    }

    private func text(_ random: inout Seeded) -> String {
        if random.below(8) == 0 { return Self.words[random.below(Self.words.count)] }
        var scalars = String.UnicodeScalarView()
        for _ in 0..<random.below(13) { scalars.append(Self.scalars[random.below(Self.scalars.count)]) }
        return String(scalars)
    }

    private func list(_ random: inout Seeded) -> [String] { (0..<random.below(4)).map { _ in text(&random) } }

    private func call(_ random: inout Seeded) -> CallNote {
        CallNote(id: NoteExample.id, status: .live, app: text(&random), title: text(&random), started: NoteExample.started,
                 participants: list(&random), invited: list(&random), languages: list(&random), translation: text(&random),
                 translationOfMine: text(&random), engineLive: text(&random), engineFinal: text(&random), audio: text(&random),
                 sections: [.transcript: "[00:00:01] **Me:** hi"])
    }

    private func assertReadsBack(_ note: CallNote, from file: String, _ context: String) {
        let matter = NoteReading(file).frontMatter
        XCTAssertEqual(NoteReading(file).id, note.id, context)
        XCTAssertEqual(NoteReading(file).status, .live, context)
        let texts: [(String, String?)] = [("app", note.app), ("title", note.title), ("translation", note.translation),
                                          ("translation_of_mine", note.translationOfMine), ("engine_live", note.engineLive),
                                          ("engine_final", note.engineFinal), ("audio", note.audio)]
        for (key, value) in texts { XCTAssertEqual(matter.text(key), value, "\(key), \(context)") }
        let lists: [(String, [String]?)] = [("participants", note.participants), ("invited", note.invited),
                                            ("languages", note.languages)]
        for (key, value) in lists { XCTAssertEqual(matter.list(key), value, "\(key), \(context)") }
    }

    func testEveryValueReadsBackAndTheNextWriteIsMade() throws {
        let words = NoteExample.english
        for (index, style) in NoteStyle.allCases.enumerated() {
            let choices = NoteChoices(style: style)
            for seed in 0..<700 {
                var random = Seeded(state: UInt64(seed * NoteStyle.allCases.count + index))
                let context = "\(style), seed \(seed)"
                let first = call(&random)
                let written = try first.written(over: nil, words: words, choices: choices)
                assertReadsBack(first, from: written, context)
                // A strict reader takes the front matter: nothing in it that YAML refuses.
                let frontMatter = written.components(separatedBy: "\n---\n").first ?? written
                XCTAssertTrue(frontMatter.unicodeScalars.allSatisfy(Self.allowedInYAML), context)
                XCTAssertEqual(try first.written(over: written, words: words, choices: choices), written, context)
                let second = call(&random)
                let again = try second.written(over: written, words: words, choices: choices)
                assertReadsBack(second, from: again, context)
                XCTAssertEqual(try second.written(over: again, words: words, choices: choices), again, context)
                XCTAssertEqual(NoteReading(again).sections[.transcript], "[00:00:01] **Me:** hi", context)
            }
        }
    }
}

// MARK: - The transcript's lines and the people in it (CallNote.swift)

final class NoteLineTests: XCTestCase {

    func testTheLineFormat() {
        let line = NoteLine(time: 9, speaker: "Oksana", text: "We ship on Friday.", translation: "Ми випускаємо в п'ятницю.")
        XCTAssertEqual(line.markdown, "[00:00:09] **Oksana:** We ship on Friday.\n> Ми випускаємо в п'ятницю.")
        XCTAssertEqual(NoteLine(time: -5, speaker: "Me", text: "x").markdown, "[00:00:00] **Me:** x")
        XCTAssertEqual(NoteLine(time: 3 * 3600 + 61, speaker: "Me", text: "").markdown, "[03:01:01] **Me:**")
        XCTAssertEqual(NoteLine(time: 100 * 3600, speaker: "Me", text: "x").markdown, "[100:00:00] **Me:** x")
    }

    /// A line is one paragraph: what came in on several lines is joined.
    func testALineIsOneParagraph() {
        let line = NoteLine(time: 0, speaker: "Me", text: "first\nsecond\r\n\nthird", translation: "один\nдва")
        XCTAssertEqual(line.markdown, "[00:00:00] **Me:** first second third\n> один два")
    }

    /// A name can neither end the bold early nor become markup, and reads back as it was.
    func testANameThatLooksLikeMarkupReadsBack() {
        for name in ["a*b", "x:**y", "[[open", "back\\slash", "<b>bold</b>", "_under_", "`tick`", "Dr.:", "**"] {
            let line = NoteLine(time: 1, speaker: name, text: "hi")
            let read = NoteLine.lines(inTranscript: Substring(line.markdown))
            XCTAssertEqual(read, [line], name)
        }
    }

    /// Lines are found whatever is around them; a quote right under a line is its translation.
    func testLinesAreFoundWhateverIsAroundThem() {
        let body = """
            ![[audio.m4a]]
            A sentence the user wrote.
            [00:00:04] **Me:** One.
            [00:00:05] **Speaker 1:** Two.
            > Два.
            > not a second translation

            [0:00:06] **Me:** not a line: the clock has one digit
            [00:61:00] **Me:** nor this
            [01:02:03] **Me:**text right after
            """
        XCTAssertEqual(NoteLine.lines(inTranscript: Substring(body)), [
            NoteLine(time: 4, speaker: "Me", text: "One."),
            NoteLine(time: 5, speaker: "Speaker 1", text: "Two.", translation: "Два."),
            NoteLine(time: 3723, speaker: "Me", text: "text right after"),
        ])
    }

    /// A clock no line can have is no line, and nothing traps on it.
    func testAClockPastAnyTimeIsNoLine() {
        XCTAssertEqual(NoteLine.lines(inTranscript: "[3000000000000000:00:00] **A:** b"), [])
        XCTAssertEqual(NoteLine.lines(inTranscript: "[99999999999999999999999:00:00] **A:** b"), [])
        XCTAssertEqual(NoteLine.lines(inTranscript: "[596523:14:08] **A:** b"), [])
        let latest = NoteLine(time: Int(Int32.max), speaker: "A", text: "b")
        XCTAssertEqual(latest.markdown, "[596523:14:07] **A:** b")
        XCTAssertEqual(NoteLine.lines(inTranscript: Substring(latest.markdown)), [latest])
        // A line given a later time is written with the latest, so that it reads back as a line.
        for time in [Int(Int32.max) + 1, Int.max] {
            XCTAssertEqual(NoteLine.transcript([NoteLine(time: time, speaker: "A", text: "b")]), latest.markdown)
        }
        XCTAssertEqual(NoteLine.transcript([NoteLine(time: .min, speaker: "A", text: "b")]), "[00:00:00] **A:** b")
    }

    /// The transcript names people plainly; only the front matter links them, and only in
    /// the Obsidian style.
    func testHowPeopleAreNamed() {
        let obsidian = NoteChoices(style: .obsidian)
        let words = NoteExample.english
        XCTAssertEqual(NoteName.name(speaker: 0, names: [:], choices: obsidian, words: words), "Me")
        let vlad = NoteChoices(style: .obsidian, yourName: " Vlad\n")
        XCTAssertEqual(NoteName.name(speaker: 0, names: [:], choices: vlad, words: words), "Vlad")
        XCTAssertEqual(NoteName.name(speaker: 2, names: [1: "Oksana"], choices: obsidian, words: words), "Speaker 2")
        XCTAssertEqual(NoteName.name(speaker: 1, names: [1: "Oksana"], choices: obsidian, words: words), "Oksana")
        XCTAssertEqual(NoteName.name(speaker: 1, names: [1: "  "], choices: obsidian, words: words), "Speaker 1")
        XCTAssertEqual(NoteName.name(speaker: 3, names: [:], choices: obsidian, words: NoteExample.ukrainian), "Мовець 3")
        let lines = [CallLine(track: .microphone, speaker: 0, start: 0, end: 1, text: "a"),
                     CallLine(track: .call, speaker: 1, start: 1, end: 2, text: "b")]
        XCTAssertEqual(NoteName.participants(lines, names: [1: "Oksana"], choices: vlad, words: words), ["[[Vlad]]", "[[Oksana]]"])
        XCTAssertEqual(NoteName.participants(lines, names: [1: "Oksana"], choices: NoteChoices(style: .markdown, yourName: "Vlad"),
                                             words: words), ["Vlad", "Oksana"])
        XCTAssertEqual(NoteLine.lines(lines, names: [1: "Oksana"], choices: vlad, words: words).map(\.speaker), ["Vlad", "Oksana"])
        XCTAssertEqual(NoteName.link("Oksana", style: .obsidian), "[[Oksana]]")
        XCTAssertEqual(NoteName.link("Oksana", style: .plain), "Oksana")
        // Obsidian would read these as a folder, a heading or an alias, not as a page.
        for name in ["A/B", "Sync #2", "Ann|Bob", "Q: who"] {
            XCTAssertEqual(NoteName.link(name, style: .obsidian), name)
        }
        XCTAssertEqual(NoteName.name(of: "[[Oksana]]"), "Oksana")
        XCTAssertEqual(NoteName.name(of: "Speaker 2"), "Speaker 2")
    }

    func testParticipantsAreTheUserFirstThenAsFirstHeard() {
        let lines = [
            CallLine(track: .call, speaker: 2, start: 1, end: 2, text: "a"),
            CallLine(track: .call, speaker: 1, start: 3, end: 4, text: "b"),
            CallLine(track: .microphone, speaker: 0, start: 5, end: 6, text: "c"),
            CallLine(track: .call, speaker: 2, start: 7, end: 8, text: "d"),
        ]
        XCTAssertEqual(NoteName.participants(lines, names: [1: "Oksana"], choices: NoteChoices(style: .obsidian),
                                             words: NoteExample.english), ["Me", "Speaker 2", "[[Oksana]]"])
        XCTAssertEqual(NoteName.participants(Array(lines.prefix(2)), names: [:], choices: NoteChoices(style: .plain),
                                             words: NoteExample.english), ["Speaker 2", "Speaker 1"])
    }

    /// A time that is no number, or past any clock, is no reason to stop writing the note.
    func testATimeOutOfRangeIsStillALine() {
        let odd = [TimeInterval.nan, -5, .infinity, 1e300].map {
            CallLine(track: .call, speaker: 1, start: $0, end: $0, text: "x")
        }
        let lines = NoteLine.lines(odd, names: [:], choices: NoteChoices(style: .plain), words: NoteExample.english)
        XCTAssertEqual(Set(lines.map(\.time)), [0, Int(Int32.max)])
    }

    /// A start that is no number counts as zero where lines are put in order too, so the same
    /// lines have one order whatever order they came in.
    func testLinesHaveOneOrderWhateverTheirStarts() {
        let plain = NoteChoices(style: .plain)
        for odd in [TimeInterval.nan, .infinity, -.infinity] {
            let lines = [2, odd, 1].enumerated().map { index, start in
                CallLine(track: .call, speaker: index + 1, start: start, end: start, text: "\(index)")
            }
            for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
                let shuffled = order.map { lines[$0] }
                XCTAssertEqual(NoteLine.lines(shuffled, names: [:], choices: plain, words: NoteExample.english).map(\.time), [0, 1, 2],
                               "\(odd) \(order)")
                XCTAssertEqual(NoteName.participants(shuffled, names: [:], choices: plain, words: NoteExample.english),
                               ["Speaker 2", "Speaker 3", "Speaker 1"], "\(odd) \(order)")
            }
        }
    }

    func testATranslationIsWrittenOnlyWhenChosen() {
        let off = NoteChoices(style: .obsidian, writesTranslation: false)
        let lines = NoteLine.lines(NoteExample.lines, names: NoteExample.names, choices: off, words: NoteExample.english)
        XCTAssertEqual(lines.compactMap(\.translation), [])
        XCTAssertEqual(lines.map(\.time), [4, 9, 761])
    }
}

// MARK: - Writing a note over what is there (NoteDocument.swift)

final class NoteWriteTests: XCTestCase {

    private func write(_ note: CallNote, over existing: String?, words: NoteWords = NoteExample.english,
                       choices: NoteChoices = NoteChoices(style: .obsidian), asked: Bool = false,
                       file: StaticString = #filePath, line: UInt = #line) -> String {
        do {
            return try note.written(over: existing, words: words, choices: choices, askedByUser: asked)
        } catch {
            XCTFail("\(error)", file: file, line: line)
            return ""
        }
    }

    func testANewNoteIsTheSpecsExample() {
        XCTAssertEqual(write(NoteExample.note(style: .obsidian), over: nil), NoteExample.obsidian)
    }

    func testTheOtherStylesWriteNamesOutAndLinkTheAudioByItsPath() {
        let markdown = write(NoteExample.note(style: .markdown), over: nil)
        XCTAssertTrue(markdown.contains("participants: [\"Me\", \"Oksana\", \"Speaker 2\"]\ninvited: [\"Oksana\", \"Taras\"]\n"))
        XCTAssertTrue(markdown.contains("audio: attachments/2026-11-25 14.02 Zoom.m4a\n"))
        XCTAssertTrue(markdown.contains("""
            <!-- speechtext:transcript -->

            [2026-11-25 14.02 Zoom.m4a](attachments/2026-11-25%2014.02%20Zoom.m4a)

            [00:00:04] **Me:** Shall we start?

            [00:00:09] **Oksana:** We ship on Friday.
            """))
        let plain = write(NoteExample.note(style: .plain), over: nil)
        XCTAssertTrue(plain.contains("audio: attachments/2026-11-25 14.02 Zoom.m4a\n"))
        XCTAssertTrue(plain.contains("<!-- speechtext:transcript -->\n\n[00:00:04] **Me:** Shall we start?\n"))
        XCTAssertFalse(plain.contains("[["))
    }

    /// Write, read, write: the same text, in every style and every state.
    func testWriteReadWriteIsStable() throws {
        for style in NoteStyle.allCases {
            for status in NoteStatus.allCases {
                let first = write(NoteExample.note(style: style, status: status), over: nil)
                let reading = NoteReading(first)
                let note = try XCTUnwrap(reading.note)
                XCTAssertEqual(note, NoteExample.note(style: style, status: status), "\(style) \(status)")
                XCTAssertEqual(write(note, over: first, asked: true), first, "\(style) \(status)")
                XCTAssertEqual(reading.lines.map(\.text), ["Shall we start?", "We ship on Friday.", "Agreed."])
                XCTAssertEqual(reading.lines.map(\.speaker), NoteLine.lines(NoteExample.lines, names: NoteExample.names,
                                                                             choices: NoteChoices(style: style),
                                                                             words: NoteExample.english).map(\.speaker))
            }
        }
    }

    /// Text the user put above the sections, between them and below them stays byte for byte
    /// through writes that change everything the app owns.
    func testTheUsersTextAroundTheSectionsIsKept() {
        let above = "Agenda, typed before the call.\n\n"
        let between = "## My notes\nNot the app's.\n  - [x] mine\n\n\n"
        let below = "\n## Afterwards\nFollow up with Taras."
        var edited = NoteExample.obsidian
        edited = edited.replacingOccurrences(of: "---\n\n## Summary", with: "---\n\n" + above + "## Summary")
        edited = edited.replacingOccurrences(of: "## Action items\n", with: between + "## Action items\n")
        edited += below
        var note = NoteExample.note(style: .obsidian)
        note.sections[.summary] = "They agreed to ship."
        note.sections[.transcript] = "[00:00:01] **Me:** Changed."
        note.participants = ["Me"]
        let written = write(note, over: edited)
        XCTAssertEqual(written, """
            ---
            schema: 1
            id: 6f1d2c4e-9a3b-4c57-8e21-0b5a7d3f9c10
            type: call
            app: Zoom
            title: Weekly sync
            started: 2026-11-25T14:02:17+02:00
            ended: 2026-11-25T14:47:03+02:00
            participants: ["Me"]
            invited: ["[[Oksana]]", "[[Taras]]"]
            languages: [uk, en]
            translation: uk
            engine_live: groq/whisper-large-v3-turbo
            engine_final: elevenlabs/scribe_v2
            audio: "[[2026-11-25 14.02 Zoom.m4a]]"
            status: live
            tags: [call]
            ---

            Agenda, typed before the call.

            ## Summary
            <!-- speechtext:summary -->

            They agreed to ship.

            <!-- /speechtext:summary -->

            ## My notes
            Not the app's.
              - [x] mine


            ## Action items
            <!-- speechtext:action-items -->

            - [ ] …

            <!-- /speechtext:action-items -->

            ## Questions
            <!-- speechtext:questions -->
            <!-- /speechtext:questions -->

            ## Transcript
            <!-- speechtext:transcript -->

            [00:00:01] **Me:** Changed.

            <!-- /speechtext:transcript -->

            ## Afterwards
            Follow up with Taras.
            """)
        XCTAssertEqual(write(note, over: written), written)
    }

    /// Until the note is final, an edit inside one of the app's sections — its heading
    /// included — is the app's to replace; once it is final, the note is the truth.
    func testAnEditInsideASectionIsReplacedUntilTheNoteIsFinal() {
        let edited = NoteExample.obsidian.replacingOccurrences(of: "## Action items", with: "## To do")
            .replacingOccurrences(of: "- [ ] …", with: "- [x] … done by hand")
        XCTAssertEqual(write(NoteExample.note(style: .obsidian), over: edited), NoteExample.obsidian)

        let final = edited.replacingOccurrences(of: "status: live", with: "status: final")
        XCTAssertEqual(refusal(NoteExample.note(style: .obsidian), over: final), .final)
        var again = NoteExample.note(style: .obsidian, status: .final)
        again.sections = [.transcript: NoteExample.note(style: .obsidian).sections[.transcript]!]
        let rerun = write(again, over: final, asked: true)
        XCTAssertTrue(rerun.contains("## To do\n<!-- speechtext:action-items -->\n\n- [x] … done by hand\n"))
        XCTAssertEqual(write(again, over: rerun, asked: true), rerun)
    }

    /// Text typed between a section's markers is the app's to replace while the note is not
    /// final, and kept once it is; text typed after the closing marker is the user's, with
    /// or without a heading of its own.
    func testTextInsideAPairIsTheAppsAndOutsideItTheUsers() {
        let inside = NoteExample.obsidian.replacingOccurrences(of: "- [ ] …\n", with: "- [ ] …\n\nMy own line.\n")
        XCTAssertEqual(write(NoteExample.note(style: .obsidian), over: inside), NoteExample.obsidian)
        let final = inside.replacingOccurrences(of: "status: live", with: "status: final")
        var again = NoteExample.note(style: .obsidian, status: .final)
        again.sections = [.transcript: "[00:00:01] **Me:** Again."]
        XCTAssertTrue(write(again, over: final, asked: true)
            .contains("- [ ] …\n\nMy own line.\n\n<!-- /speechtext:action-items -->\n"))
        for outside in ["<!-- /speechtext:action-items -->\nMy own line, no heading.\n",
                        "<!-- /speechtext:action-items -->\n\n### Mine\nunder a subheading\n",
                        "<!-- /speechtext:action-items -->\n\nMy notes\n---\nunder an underline\n"] {
            let edited = NoteExample.obsidian.replacingOccurrences(of: "<!-- /speechtext:action-items -->\n", with: outside)
            XCTAssertEqual(write(NoteExample.note(style: .obsidian), over: edited), edited, outside)
        }
        let atTheEnd = NoteExample.obsidian + "Typed at the end, while the call runs.\n"
        XCTAssertEqual(write(NoteExample.note(style: .obsidian, status: .recording), over: atTheEnd),
                       atTheEnd.replacingOccurrences(of: "status: live", with: "status: recording"))
    }

    /// The write over a damaged note: once more gives the same file, and every section has
    /// one pair and no marker left over.
    private func repaired(_ edited: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        let written = write(NoteExample.note(style: .obsidian), over: edited, file: file, line: line)
        XCTAssertEqual(write(NoteExample.note(style: .obsidian), over: written, file: file, line: line), written,
                       file: file, line: line)
        for section in NoteSection.allCases {
            for marker in [section.marker, section.closingMarker] {
                XCTAssertEqual(written.components(separatedBy: marker).count - 1, 1, marker, file: file, line: line)
            }
        }
        return written
    }

    /// A closing marker deleted: the opening one's line is left empty, the text after it stays
    /// the user's, and the section is written again in its place.
    func testAPairWithoutItsClosingMarker() {
        let edited = NoteExample.obsidian.replacingOccurrences(
            of: "<!-- speechtext:questions -->\n<!-- /speechtext:questions -->\n", with: "<!-- speechtext:questions -->\nAsked by hand.\n")
        XCTAssertTrue(repaired(edited).contains("""
            <!-- /speechtext:action-items -->

            ## Questions
            <!-- speechtext:questions -->
            <!-- /speechtext:questions -->

            ## Questions

            Asked by hand.

            ## Transcript
            """))
        let lastOpen = NoteExample.obsidian.replacingOccurrences(of: "<!-- /speechtext:transcript -->\n", with: "")
        XCTAssertTrue(repaired(lastOpen).contains("<!-- /speechtext:transcript -->\n\n## Transcript\n\n\n![[2026-11-25 14.02 Zoom.m4a]]\n"))
    }

    /// An opening marker deleted: the closing one's line is left empty, and with no section
    /// before it in the note's order the summary is written before the pair after it.
    func testAPairWithoutItsOpeningMarker() {
        let edited = NoteExample.obsidian.replacingOccurrences(of: "<!-- speechtext:summary -->\n", with: "")
        XCTAssertTrue(repaired(edited).contains("""
            ---

            ## Summary


            ## Summary
            <!-- speechtext:summary -->
            <!-- /speechtext:summary -->

            ## Action items
            """))
    }

    /// Two openings: the first one's line is left empty, the second and the closing one are the
    /// pair, and the text between the two stays the user's.
    func testTwoOpeningMarkers() {
        let edited = NoteExample.obsidian.replacingOccurrences(
            of: "<!-- speechtext:summary -->\n", with: "<!-- speechtext:summary -->\nmine\n<!-- speechtext:summary -->\n")
        XCTAssertTrue(repaired(edited).contains("""
            ## Summary

            mine
            ## Summary
            <!-- speechtext:summary -->
            <!-- /speechtext:summary -->
            """))
    }

    /// A second pair of a section — a copy pasted below — has its markers' lines left empty,
    /// and its text stays the user's.
    func testASecondPairOfASection() {
        let copy = "\n## Summary\n<!-- speechtext:summary -->\nAn old copy.\n<!-- /speechtext:summary -->\n"
        XCTAssertEqual(repaired(NoteExample.obsidian + copy), NoteExample.obsidian + "\n## Summary\n\nAn old copy.\n\n")
    }

    /// Markers in the wrong order, and a marker of another section caught between a pair's
    /// two: every marker that is no pair has its line left empty, the text stays, and the
    /// sections are written again.
    func testMarkersOutOfOrder() {
        let swapped = NoteExample.obsidian.replacingOccurrences(
            of: "<!-- speechtext:questions -->\n<!-- /speechtext:questions -->\n",
            with: "<!-- /speechtext:questions -->\n<!-- speechtext:questions -->\n")
        XCTAssertTrue(repaired(swapped).contains("""
            <!-- /speechtext:questions -->

            ## Questions



            ## Transcript
            """))
        let caught = NoteExample.obsidian.replacingOccurrences(of: "- [ ] …\n", with: "- [ ] …\n<!-- /speechtext:questions -->\n")
        let written = repaired(caught)
        XCTAssertTrue(written.contains("<!-- /speechtext:summary -->\n\n## Action items\n<!-- speechtext:action-items -->\n"))
        XCTAssertTrue(written.contains("<!-- /speechtext:action-items -->\n\n## Action items\n\n\n- [ ] …\n\n\n\n\n## Questions\n"))
    }

    /// A marker in the user's code block is a marker all the same: a stray one's line is left
    /// empty, once, and the block's other lines stay. A marker spaced another way is a marker
    /// too.
    func testAMarkerIsAMarkerWhereverItIs() {
        let fenced = NoteExample.obsidian.replacingOccurrences(
            of: "---\n\n## Summary", with: "---\n\n~~~\n<!-- speechtext:summary -->\n~~~\n\n## Summary")
        XCTAssertEqual(repaired(fenced), NoteExample.obsidian.replacingOccurrences(
            of: "---\n\n## Summary", with: "---\n\n~~~\n\n~~~\n\n## Summary"))
        let spaced = NoteExample.obsidian.replacingOccurrences(
            of: "<!-- speechtext:summary -->\n", with: "  <!--speechtext:summary-->\t\n")
        XCTAssertEqual(repaired(spaced), NoteExample.obsidian)
    }

    /// A known limit: a pair pasted above the section's own is the first, and becomes the
    /// section; the one below it has its markers' lines left empty, and its text stays the
    /// user's.
    func testAPairPastedAboveTheSectionsOwn() {
        let pasted = NoteExample.obsidian.replacingOccurrences(
            of: "---\n\n## Summary\n<!-- speechtext:summary -->\n<!-- /speechtext:summary -->\n",
            with: "---\n\n## Summary\n<!-- speechtext:summary -->\nPasted.\n<!-- /speechtext:summary -->\n\n"
                + "## Summary\n<!-- speechtext:summary -->\nThe app's.\n<!-- /speechtext:summary -->\n")
        XCTAssertTrue(repaired(pasted).contains("""
            ---

            ## Summary
            <!-- speechtext:summary -->
            <!-- /speechtext:summary -->

            ## Summary

            The app's.


            ## Action items
            """))
    }

    /// A note with opening markers only — made by hand, not by the app — has no section to read.
    func testOpeningMarkersAloneAreNoSection() {
        var opened = NoteExample.obsidian
        for section in NoteSection.allCases { opened = opened.replacingOccurrences(of: section.closingMarker + "\n", with: "") }
        XCTAssertEqual(NoteReading(opened).sections, [:])
        XCTAssertEqual(NoteReading(opened).lines, [])
    }

    /// A section the user switched off is not written, and a damage in it is left as it is.
    func testADamagedSectionSwitchedOffIsLeftAsItIs() {
        let close = "<!-- /speechtext:transcript -->\n"
        let damaged = NoteExample.obsidian.replacingOccurrences(of: close, with: "")
        let off = NoteChoices(style: .obsidian, sections: [.summary, .actionItems, .questions])
        var changed = NoteExample.note(style: .obsidian)
        changed.sections[.summary] = "Changed."
        let written = write(changed, over: damaged, choices: off)
        XCTAssertEqual(written + close, write(changed, over: NoteExample.obsidian, choices: off))
        XCTAssertEqual(NoteReading(written + close).lines.count, 3)
    }

    /// The two ways a write could make a pair around text that was the user's. A stray of a
    /// section written, between the user's heading and an opening marker with none: its line
    /// is emptied, not taken away, so the heading stays the user's. A stray of a section
    /// written, between two strays of one that is not: it stays, so those two do not close
    /// around the user's text.
    func testAWriteNeverMakesAPairAroundTheUsersText() throws {
        let final = NoteExample.obsidian.replacingOccurrences(of: "status: live", with: "status: final")
            .replacingOccurrences(of: "## Summary\n<!-- speechtext:summary -->",
                                  with: "## My heading\n<!-- /speechtext:questions -->\n<!-- speechtext:summary -->")
        var again = NoteExample.note(style: .obsidian, status: .final)
        again.sections = [.questions: "Asked."]
        let written = write(again, over: final, asked: true)
        XCTAssertTrue(written.contains("---\n\n## My heading\n\n<!-- speechtext:summary -->\n"))
        XCTAssertEqual(write(again, over: written, asked: true), written)

        let caught = "<!-- speechtext:transcript -->\nThe user's own words.\n<!-- speechtext:questions -->\n<!-- /speechtext:transcript -->\n"
        let live = NoteExample.obsidian.replacingOccurrences(of: "---\n\n## Summary", with: "---\n\n" + caught + "\n## Summary")
        let noTranscript = NoteChoices(style: .obsidian, sections: [.summary, .actionItems, .questions])
        let kept = write(NoteExample.note(style: .obsidian), over: live, choices: noTranscript)
        XCTAssertEqual(kept, live)
        XCTAssertEqual(NoteReading(kept).lines.count, 3)
    }

    /// A heading deleted above its opening marker comes back while the note is not final.
    func testADeletedHeadingComesBack() {
        let edited = NoteExample.obsidian.replacingOccurrences(of: "## Summary\n", with: "")
        XCTAssertEqual(write(NoteExample.note(style: .obsidian), over: edited), NoteExample.obsidian)
    }

    func testWindowsLineEndingsAreKept() {
        let windows = NoteExample.obsidian.replacingOccurrences(of: "\n", with: "\r\n")
            + "\r\n## Mine\r\nkept\r\n"
        var note = NoteExample.note(style: .obsidian)
        note.sections[.summary] = "One.\nTwo."
        note.title = "Renamed"
        let written = write(note, over: windows)
        XCTAssertFalse(written.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        XCTAssertTrue(written.contains("title: Renamed\r\n"))
        XCTAssertTrue(written.contains(
            "<!-- speechtext:summary -->\r\n\r\nOne.\r\nTwo.\r\n\r\n<!-- /speechtext:summary -->\r\n\r\n## Action items\r\n"))
        XCTAssertTrue(written.hasSuffix("> Згода.\r\n\r\n<!-- /speechtext:transcript -->\r\n\r\n## Mine\r\nkept\r\n"))
        XCTAssertEqual(write(note, over: written), written)
        XCTAssertEqual(NoteReading(written).sections[.summary], "One.\nTwo.")
    }

    func testNoNewlineAtTheEnd() {
        let trimmed = String(NoteExample.obsidian.dropLast())
        XCTAssertEqual(write(NoteExample.note(style: .obsidian), over: trimmed), NoteExample.obsidian)
        let users = NoteExample.obsidian + "\n## Mine\nno newline"
        XCTAssertEqual(write(NoteExample.note(style: .obsidian), over: users), users)
    }

    /// A key the user moved stays where they put it, one they added is theirs, and one
    /// they removed comes back in its place in the order.
    func testFrontMatterKeysReorderedAddedAndRemoved() {
        let edited = NoteExample.obsidian
            .replacingOccurrences(of: "status: live\n", with: "")
            .replacingOccurrences(of: "schema: 1\n", with: "status: recording\nschema: 1\n")
            .replacingOccurrences(of: "engine_live: groq/whisper-large-v3-turbo\n", with: "")
            .replacingOccurrences(of: "tags: [call]\n", with: "tags: [call]\nproject: \"Q4\" # mine\n")
        let written = write(NoteExample.note(style: .obsidian), over: edited)
        XCTAssertTrue(written.hasPrefix("---\nstatus: live\nschema: 1\n"))
        XCTAssertTrue(written.contains("translation: uk\nengine_live: groq/whisper-large-v3-turbo\nengine_final:"))
        XCTAssertTrue(written.contains("tags: [call]\nproject: \"Q4\" # mine\n---\n"))
        XCTAssertEqual(write(NoteExample.note(style: .obsidian), over: written), written)
    }

    /// A key the app has no value for is left as the user wrote it, and the user's tags are
    /// theirs: the app only sees that `call` is among them.
    func testAKeyWithNoValueAndTheUsersTagsAreLeftAlone() {
        var note = NoteExample.note(style: .obsidian)
        note.title = nil
        note.ended = nil
        let edited = NoteExample.obsidian.replacingOccurrences(of: "title: Weekly sync", with: "title: My own title")
            .replacingOccurrences(of: "tags: [call]", with: "tags:\n  - work")
        let written = write(note, over: edited)
        XCTAssertTrue(written.contains("title: My own title\n"))
        XCTAssertTrue(written.contains("ended: 2026-11-25T14:47:03+02:00\n"))
        XCTAssertTrue(written.contains("tags: [work, call]\n"))
        let kept = edited.replacingOccurrences(of: "  - work", with: "  - work\n  - call")
        XCTAssertTrue(write(note, over: kept).contains("tags:\n  - work\n  - call\n---"))
    }

    /// What a write that is refused was refused for; nil for one that was made.
    private func refusal(_ note: CallNote, over existing: String, asked: Bool = false,
                         choices: NoteChoices = NoteChoices(style: .obsidian)) -> NoteWriteRefusal? {
        do {
            _ = try note.written(over: existing, words: NoteExample.english, choices: choices, askedByUser: asked)
            return nil
        } catch {
            return error as? NoteWriteRefusal
        }
    }

    func testAnotherCallsNoteIsNeverWrittenOver() {
        let other = NoteExample.obsidian.replacingOccurrences(of: "6f1d2c4e", with: "00000000")
        XCTAssertEqual(refusal(NoteExample.note(style: .obsidian), over: other),
                       .anotherCall(UUID(uuidString: "00000000-9a3b-4c57-8e21-0b5a7d3f9c10")!))
    }

    /// A file that is there is written over only when its front matter says it is this
    /// call's note beyond doubt. One whose front matter cannot be found — a line above it,
    /// its closing `---` gone — could be a final note, and is refused, as is one with no id.
    func testAFileNotKnownToBeThisCallsNoteIsRefused() {
        let final = NoteExample.obsidian.replacingOccurrences(of: "status: live", with: "status: final")
        let call = NoteExample.note(style: .obsidian)
        for file in ["Just text.\n", "\n" + final, " " + final,
                     final.replacingOccurrences(of: "tags: [call]\n---\n", with: "tags: [call]\n"),
                     NoteExample.obsidian.replacingOccurrences(of: "id: 6f1d2c4e-9a3b-4c57-8e21-0b5a7d3f9c10\n", with: "")] {
            XCTAssertEqual(refusal(call, over: file), .notACallNote, file)
            XCTAssertEqual(refusal(call, over: file, asked: true), .notACallNote, file)
        }
        XCTAssertThrowsError(try NoteEdit.appending("**Q:** ?", to: .questions, in: "\n" + final, call: NoteExample.id,
                                                    words: NoteExample.english, choices: NoteChoices(style: .obsidian))) {
            XCTAssertEqual($0 as? NoteWriteRefusal, .notACallNote)
        }
        XCTAssertEqual(write(call, over: ""), NoteExample.obsidian)
    }

    /// A closing `---` deleted while a later rule stands in the body — one in a summary is
    /// enough — would make that rule the front matter's end and the body front matter; front
    /// matter that holds what no front matter can, or a key the app writes in a form it cannot
    /// read, is not front matter beyond doubt, and nothing is written over it.
    func testFrontMatterThatCouldBeTheBodyIsRefused() throws {
        let call = CallNote(id: NoteExample.id, status: .live,
                            sections: [.summary: "A\n\n---\n\nB", .transcript: "[00:00:01] **Me:** hello"])
        let written = try call.written(over: nil, words: NoteExample.english, choices: NoteChoices(style: .obsidian))
        let closingGone = written.replacingOccurrences(of: "tags: [call]\n---\n", with: "tags: [call]\n")
        XCTAssertEqual(refusal(call, over: closingGone), .notACallNote)
        XCTAssertEqual(refusal(call, over: closingGone.replacingOccurrences(of: "A\n\n---", with: "A\n\n...")), .notACallNote)
        let edits = [
            "status: live\n- a bullet\n",
            "status: live\n# a comment, or a heading\n",
            "status: live\nA sentence.\n",
            "status: live\n<!-- speechtext:summary -->\n",
            "status: live\nstatus: live\n",
            "status: live\nparticipants:\n  a: 1\n",
        ]
        for edit in edits {
            let file = NoteExample.obsidian.replacingOccurrences(of: "status: live\n", with: edit)
                .replacingOccurrences(of: "participants: [\"Me\", \"[[Oksana]]\", \"Speaker 2\"]\n",
                                      with: edit.contains("participants") ? "" : "participants: [\"Me\", \"[[Oksana]]\", \"Speaker 2\"]\n")
            XCTAssertEqual(refusal(NoteExample.note(style: .obsidian), over: file), .notACallNote, edit)
        }
        // A key of the user's may hold what the subset does not read; it is kept, and the note written.
        let theirs = NoteExample.obsidian.replacingOccurrences(of: "tags: [call]\n", with: "tags: [call]\nmine:\n  a: 1\n")
        XCTAssertEqual(write(NoteExample.note(style: .obsidian), over: theirs), theirs)
    }

    /// Known limit: a closing `---` deleted where every line down to a later rule reads as a
    /// key or is blank leaves front matter that no reader could tell from the real thing, so
    /// the note is written — those lines kept as the user's keys, and one that looks like a key
    /// the app writes but had not written yet replaced by the app's value.
    func testADeletedClosingRuleAboveOnlyKeysIsTakenForFrontMatter() {
        let notEnded = NoteExample.obsidian.replacingOccurrences(of: "ended: 2026-11-25T14:47:03+02:00\n", with: "")
        let file = notEnded.replacingOccurrences(of: "tags: [call]\n---\n\n## Summary",
                                                 with: "tags: [call]\n\nAgenda: ship\nended: later\n\n---\n\n## Summary")
        let written = write(NoteExample.note(style: .obsidian), over: file)
        XCTAssertTrue(written.contains("\nAgenda: ship\nended: 2026-11-25T14:47:03+02:00\n\n---\n\n## Summary"), written)
        XCTAssertFalse(written.contains("ended: later"))
    }

    /// The user's edits are made only to this call's note, as a session's write is.
    func testAnEditIsMadeOnlyToThisCallsNote() {
        let notOurs = "---\nfoo: 1\n---\ntext\n"
        let choices = NoteChoices(style: .obsidian)
        XCTAssertThrowsError(try NoteEdit.replacing(.summary, with: "x", in: notOurs, call: NoteExample.id,
                                                    words: NoteExample.english, choices: choices)) {
            XCTAssertEqual($0 as? NoteWriteRefusal, .notACallNote)
        }
        let other = UUID()
        XCTAssertThrowsError(try NoteEdit.appending("**Q:** ?", to: .questions, in: NoteExample.obsidian, call: other,
                                                    words: NoteExample.english, choices: choices)) {
            XCTAssertEqual($0 as? NoteWriteRefusal, .anotherCall(NoteExample.id))
        }
        XCTAssertThrowsError(try NoteEdit.renamingSpeaker("Me", to: "Vlad", in: notOurs, call: NoteExample.id, choices: choices))
    }

    /// A note of any `schema` but this version's, read exactly, is left alone.
    func testAnotherSchemaIsLeftAlone() {
        for schema in ["2", "2.0", "1.0", "01", "99999999999999999999999", "one", "[1]"] {
            let other = NoteExample.obsidian.replacingOccurrences(of: "schema: 1", with: "schema: \(schema)")
            guard case .otherSchema? = refusal(NoteExample.note(style: .obsidian), over: other, asked: true) else {
                XCTFail("schema: \(schema) was written over")
                continue
            }
        }
        let later = NoteExample.obsidian.replacingOccurrences(of: "schema: 1", with: "schema: 2")
        XCTAssertThrowsError(try NoteEdit.renamingSpeaker("Me", to: "Vlad", in: later, call: NoteExample.id,
                                                          choices: NoteChoices(style: .obsidian))) {
            XCTAssertEqual($0 as? NoteWriteRefusal, .otherSchema("2"))
        }
        let quoted = NoteExample.obsidian.replacingOccurrences(of: "schema: 1", with: "schema: \"1\"")
        XCTAssertEqual(write(NoteExample.note(style: .obsidian), over: quoted), quoted)
    }

    /// A session writes only over a note whose `status` reads exactly `recording` or `live`,
    /// quoted or not. Anything else is final to it — a word typed by hand, a list, nothing —
    /// and is written only when the user asks.
    func testOnlyRecordingOrLiveIsOpenToTheSession() {
        let call = NoteExample.note(style: .obsidian)
        for typed in ["final", "Final", " FINAL", "LIVE", "Live", "done", "final.", "\"\"", "", "[live]", "\n  - live", "~", "null",
                      "'live '", "live."] {
            let file = NoteExample.obsidian.replacingOccurrences(of: "status: live", with: "status: \(typed)")
            XCTAssertEqual(refusal(call, over: file), .final, typed)
            XCTAssertNil(refusal(call, over: file, asked: true), typed)
            XCTAssertEqual(NoteReading(file).status, .final, typed)
        }
        let missing = NoteExample.obsidian.replacingOccurrences(of: "status: live\n", with: "")
        XCTAssertEqual(refusal(call, over: missing), .final)
        XCTAssertEqual(NoteReading(missing).status, .final)
        for open in ["live", "\"live\"", "'recording'", "recording", "live # a comment"] {
            let file = NoteExample.obsidian.replacingOccurrences(of: "status: live", with: "status: \(open)")
            XCTAssertNil(refusal(call, over: file), open)
        }
    }

    /// A final note stays final whatever is written over it: the write the user asks for is
    /// that one write, and the session does not get the note back.
    func testAWriteTheUserAsksForLeavesAFinalNoteFinal() {
        for existing in ["status: final", "status: Final", "status: done"] {
            let file = NoteExample.obsidian.replacingOccurrences(of: "status: live", with: existing)
            for status in NoteStatus.allCases {
                var call = NoteExample.note(style: .obsidian, status: status)
                call.sections = [.summary: "Again."]
                let again = write(call, over: file, asked: true)
                XCTAssertTrue(again.contains("\nstatus: final\n"), "\(existing), \(status)")
                XCTAssertTrue(again.contains("\n\nAgain.\n\n"))
                XCTAssertEqual(refusal(call, over: again), .final)
            }
        }
        let live = write(NoteExample.note(style: .obsidian, status: .final), over: NoteExample.obsidian)
        XCTAssertEqual(NoteReading(live).status, .final)
    }

    /// The reader takes for a call's note exactly the file a write would: one that is refused
    /// is no note, and what its front matter and sections hold can still be read.
    func testTheReaderTakesOnlyWhatAWriteWould() {
        let call = NoteExample.note(style: .obsidian)
        XCTAssertEqual(NoteReading(NoteExample.obsidian).note, call)
        for (was, now) in [("schema: 1\n", ""), ("schema: 1", "schema: 2"), ("status: live\n", "status: live\nstatus: live\n"),
                           ("tags: [call]\n", "tags: [call]\n# a heading, or a comment\n"),
                           ("languages: [uk, en]", "languages: [[uk], en]")] {
            let file = NoteExample.obsidian.replacingOccurrences(of: was, with: now)
            XCTAssertNotNil(refusal(call, over: file, asked: true), now)
            let reading = NoteReading(file)
            XCTAssertNil(reading.note, now)
            XCTAssertEqual(reading.id, NoteExample.id, now)
            XCTAssertEqual(reading.frontMatter.text("app"), "Zoom", now)
            XCTAssertEqual(reading.lines.count, 3, now)
        }
        XCTAssertNil(NoteReading("---\nid: \(NoteExample.id.uuidString)\n---\n").note)
        XCTAssertNil(NoteReading("Just text.\n").note)
    }

    /// A note with no `schema` is not known to be this version's, and is refused; front
    /// matter with neither a schema nor an id is no call's note.
    func testANoteWithNoSchemaIsRefused() {
        let call = NoteExample.note(style: .obsidian)
        let missing = NoteExample.obsidian.replacingOccurrences(of: "schema: 1\n", with: "")
        XCTAssertEqual(refusal(call, over: missing), .otherSchema(""))
        XCTAssertEqual(refusal(call, over: missing, asked: true), .otherSchema(""))
        XCTAssertEqual(refusal(call, over: missing.replacingOccurrences(of: "status: live", with: "status: final")), .otherSchema(""))
        XCTAssertEqual(refusal(call, over: "---\ntitle: x\n---\n"), .notACallNote)
    }

    /// Only a key the app writes, there twice, is a reason to refuse: which of the two would
    /// it write? The user's own keys may repeat, and are kept as they are.
    func testOnlyTheAppsOwnKeyTwiceIsRefused() {
        let call = NoteExample.note(style: .obsidian)
        for key in ["title: Other", "id: 6f1d2c4e-9a3b-4c57-8e21-0b5a7d3f9c10", "tags: [x]", "\"status\": live"] {
            let file = NoteExample.obsidian.replacingOccurrences(of: "tags: [call]\n", with: "tags: [call]\n\(key)\n")
            XCTAssertEqual(refusal(call, over: file), .notACallNote, key)
        }
        let theirs = NoteExample.obsidian.replacingOccurrences(
            of: "tags: [call]\n", with: "tags: [call]\nmine: 1\nmine: 2\n\"Meeting: goal\": ship\n\"Meeting: owner\": Oksana\n")
        XCTAssertEqual(write(call, over: theirs), theirs)
    }

    /// What a section is given costs time in proportion to its length: blank lines by the
    /// hundred thousand around it are cut in one pass.
    func testBlankLinesAroundASectionAreCutInOnePass() throws {
        let blank = String(repeating: "\n", count: 160_000), spaced = String(repeating: " \n", count: 80_000)
        let call = CallNote(id: NoteExample.id, status: .live, sections: [.summary: blank + spaced + "Text\n" + spaced + blank])
        let written = try call.written(over: nil, words: NoteExample.english, choices: NoteChoices(style: .obsidian))
        XCTAssertEqual(NoteReading(written).sections[.summary], "Text")
        XCTAssertLessThan(written.utf8.count, 1_000)
    }

    /// The user's tags: `call` is added to a list of plain text items; a note with no tags, or
    /// with nothing or an unquoted null there, gets `[call]`; any other value is left exactly as
    /// it is, `call` not forced into it — a quoted "null" is a tag, a comment is what a person
    /// means as one, a list holding a map or a null is not plain text, and a form the app
    /// cannot read does not stop the note being written.
    func testTheUsersTagsWhenTheyAreNoList() {
        let call = NoteExample.note(style: .obsidian)
        for nothing in ["tags:", "tags: null", "tags: ~", "tags: NULL", "tags: \"\"", "tags: ''"] {
            let file = NoteExample.obsidian.replacingOccurrences(of: "tags: [call]", with: nothing)
            XCTAssertEqual(write(call, over: file), NoteExample.obsidian, nothing)
        }
        for other in ["tags: work, urgent", "tags: work", "tags: call", "tags: \"null\"", "tags: {a: 1}", "tags: |\n  work\n  urgent",
                      "tags: [work, [nested]]", "tags: #work", "tags: # mine", "tags:\n  - a: 1", "tags: [null]", "tags: [work, ~]",
                      "tags:\n  - work\n  -", "tags: [2026-11-25]", "tags:\n  - work\n- urgent", "tags: [\"\\work\"]"] {
            let file = NoteExample.obsidian.replacingOccurrences(of: "tags: [call]", with: other)
            XCTAssertEqual(write(call, over: file), file, other)
        }
        for (plain, written) in [("tags: [work, \"a: 1\", 'null']", "tags: [work, \"a: 1\", \"null\", call]"),
                                 ("tags:\n  - work # mine\n  - \"x\"", "tags: [work, x, call]")] {
            let file = NoteExample.obsidian.replacingOccurrences(of: "tags: [call]", with: plain)
            XCTAssertEqual(write(call, over: file), NoteExample.obsidian.replacingOccurrences(of: "tags: [call]", with: written), plain)
        }
        let twice = NoteExample.obsidian.replacingOccurrences(of: "tags: [call]", with: "tags: work\ntags: [x]")
        XCTAssertEqual(refusal(call, over: twice), .notACallNote)
    }

    /// A list one item a line with a blank line inside it is replaced whole, and comes out
    /// valid.
    func testAListWithABlankLineInsideComesOutWhole() {
        let edited = NoteExample.obsidian.replacingOccurrences(of: "tags: [call]\n", with: "tags:\n  - a\n\n  - b\n\n")
        let written = write(NoteExample.note(style: .obsidian), over: edited)
        XCTAssertTrue(written.contains("status: live\ntags: [a, b, call]\n\n---\n"), written)
        XCTAssertEqual(NoteReading(written).frontMatter.list("tags"), ["a", "b", "call"])
    }

    /// The writer is the one place that keeps a switched-off section out of the note.
    func testASectionSwitchedOffIsNeverWritten() {
        let transcriptOnly = NoteChoices(style: .obsidian, sections: [.transcript])
        let fresh = write(NoteExample.note(style: .obsidian), over: nil, choices: transcriptOnly)
        XCTAssertEqual(NoteReading(fresh).sections.keys.sorted { $0.rawValue < $1.rawValue }, [.transcript])
        var changed = NoteExample.note(style: .obsidian)
        changed.sections[.summary] = "Not to be written."
        let over = write(changed, over: NoteExample.obsidian, choices: NoteChoices(style: .obsidian, sections: [.transcript]))
        XCTAssertEqual(over, NoteExample.obsidian)
        let final = NoteExample.obsidian.replacingOccurrences(of: "status: live", with: "status: final")
        XCTAssertThrowsError(try NoteEdit.appending("**Q:** ?", to: .questions, in: final, call: NoteExample.id, words: NoteExample.english,
                                                    choices: transcriptOnly)) {
            XCTAssertEqual($0 as? NoteWriteRefusal, .sectionOff(.questions))
        }
        XCTAssertThrowsError(try NoteEdit.replacing(.summary, with: "x", in: final, call: NoteExample.id, words: NoteExample.english,
                                                    choices: transcriptOnly)) {
            XCTAssertEqual($0 as? NoteWriteRefusal, .sectionOff(.summary))
        }
    }

    func testAByteOrderMarkIsKept() {
        let marked = "\u{FEFF}" + NoteExample.obsidian
        XCTAssertEqual(write(NoteExample.note(style: .obsidian), over: marked), marked)
    }

    /// Nothing the app writes into a section — a model's summary can hold anything — opens or
    /// closes one: a line with a marker's shape is escaped, whatever section it names. A
    /// heading, an underline or a fence left open is text like any other.
    func testWhatTheAppWritesCannotOpenOrCloseASection() {
        var note = NoteExample.note(style: .obsidian)
        note.sections[.summary] = """
            # Big
            ## Topic
            Underlined
            ---
            <!-- speechtext:transcript -->
            <!-- /speechtext:summary -->
              <!-- speechtext:questions -->
            <!-- /speechtext:notes -->
            ```swift
            let x = 1
            """
        let written = write(note, over: nil)
        XCTAssertEqual(NoteReading(written).sections[.summary], """
            # Big
            ## Topic
            Underlined
            ---
            \\<!-- speechtext:transcript -->
            \\<!-- /speechtext:summary -->
            \\  <!-- speechtext:questions -->
            \\<!-- /speechtext:notes -->
            ```swift
            let x = 1
            """)
        XCTAssertEqual(NoteReading(written).sections.count, 4)
        XCTAssertEqual(NoteReading(written).lines.count, 3)
        XCTAssertEqual(write(note, over: written), written)
    }

    /// The verifier's cases, each of which lost or multiplied text while a section ended at
    /// the next heading: a fence typed in a section, a fence left open above the sections, an
    /// indented heading in a summary, an underlined heading between sections.
    func testMarkdownAroundTheSectionsDecidesNothing() throws {
        let words = NoteExample.english
        let choices = NoteChoices(style: .obsidian)
        let all: [NoteSection: String] = [.summary: "s", .actionItems: "- [ ] a", .questions: "q",
                                          .transcript: "[00:00:01] **Me:** hi"]
        func note(_ status: NoteStatus, _ sections: [NoteSection: String]) -> CallNote {
            CallNote(id: NoteExample.id, status: status, sections: sections)
        }
        let final = try note(.final, all).written(over: nil, words: words, choices: choices)
        for typed in ["```ls``` is the command", "```", "~~~ open and never closed"] {
            let edited = final.replacingOccurrences(of: "\ns\n", with: "\n\(typed)\n")
            let remade = try NoteEdit.replacing(.summary, with: "new", in: edited, call: NoteExample.id, words: words, choices: choices)
            XCTAssertTrue(remade.contains("**Me:** hi"), typed)
            XCTAssertEqual(NoteReading(remade).sections[.summary], "new", typed)
        }
        let fenced = try note(.recording, all).written(over: nil, words: words, choices: choices)
            .replacingOccurrences(of: "---\n\n## Summary", with: "---\n\n```\nmine\n\n## Summary")
        let once = try note(.recording, all).written(over: fenced, words: words, choices: choices)
        XCTAssertEqual(once, fenced)
        XCTAssertEqual(try note(.recording, all).written(over: once, words: words, choices: choices), once)
        let indented = note(.recording, [.summary: "Intro\n ## Detail\nMore"])
        let first = try indented.written(over: nil, words: words, choices: choices)
        XCTAssertEqual(try indented.written(over: first, words: words, choices: choices), first)
        let setext = try note(.recording, all).written(over: nil, words: words, choices: choices)
            .replacingOccurrences(of: "## Questions", with: "My notes\n---\nmine\n\n## Questions")
        XCTAssertEqual(try note(.recording, all).written(over: setext, words: words, choices: choices), setext)
    }

    /// Decision 23: headings in the call's language, a section found by its markers whatever
    /// its heading says, and a note that reads the same in any language.
    func testHeadingsFollowTheCallsLanguageAndSectionsAreFoundInAny() {
        let ukrainian = write(NoteExample.note(style: .obsidian, words: NoteExample.ukrainian), over: nil, words: NoteExample.ukrainian)
        XCTAssertTrue(ukrainian.contains("## Підсумок\n<!-- speechtext:summary -->\n"))
        XCTAssertTrue(ukrainian.contains("[00:00:04] **Я:** Shall we start?"))
        XCTAssertTrue(ukrainian.contains("[00:12:41] **Мовець 2:** Agreed."))
        let spanish = write(NoteExample.note(style: .obsidian, words: NoteExample.ukrainian), over: ukrainian, words: NoteExample.spanish)
        XCTAssertTrue(spanish.contains("## Resumen\n<!-- speechtext:summary -->\n"))
        XCTAssertTrue(spanish.contains("## Transcripción\n<!-- speechtext:transcript -->\n"))
        XCTAssertEqual(NoteReading(ukrainian).sections, NoteReading(spanish).sections)
        XCTAssertEqual(NoteReading(spanish).sections, NoteReading(NoteExample.obsidian).sections
            .mapValues { $0.replacingOccurrences(of: "**Me:**", with: "**Я:**")
                .replacingOccurrences(of: "**Speaker 2:**", with: "**Мовець 2:**") })
    }

    /// A section the user turned off is not written; one already in the note is left alone.
    func testOnlyTheSectionsWrittenAreReplaced() {
        var note = NoteExample.note(style: .obsidian)
        note.sections = [.transcript: "[00:00:01] **Me:** Only this."]
        let written = write(note, over: NoteExample.obsidian)
        XCTAssertTrue(written.contains("## Action items\n<!-- speechtext:action-items -->\n\n- [ ] …\n\n<!-- /speechtext:action-items -->\n"))
        XCTAssertTrue(written.hasSuffix(
            "<!-- speechtext:transcript -->\n\n[00:00:01] **Me:** Only this.\n\n<!-- /speechtext:transcript -->\n"))
        let fresh = write(note, over: nil)
        XCTAssertFalse(fresh.contains("speechtext:summary"))
        XCTAssertTrue(fresh.hasSuffix("tags: [call]\n---\n\n## Transcript\n<!-- speechtext:transcript -->\n\n"
                                      + "[00:00:01] **Me:** Only this.\n\n<!-- /speechtext:transcript -->\n"))
    }
}

// MARK: - What the user asks of a final note (NoteDocument.swift)

final class NoteEditTests: XCTestCase {

    private let final = NoteExample.obsidian.replacingOccurrences(of: "status: live", with: "status: final")
        .replacingOccurrences(of: "## Questions\n<!-- speechtext:questions -->\n",
                              with: "## Questions\n<!-- speechtext:questions -->\n\n**Q:** When?\n\nFriday.\n\n")
        .replacingOccurrences(of: "We ship on Friday.", with: "We ship on Friday, corrected by hand.")
    private let choices = NoteChoices(style: .obsidian)

    func testAQuestionIsAddedAtTheEndOfQuestions() throws {
        let asked = try NoteEdit.appending("**Q:** Who?\n\nOksana.", to: .questions, in: final, call: NoteExample.id, words: NoteExample.english,
                                           choices: choices)
        XCTAssertEqual(asked, final.replacingOccurrences(of: "Friday.\n\n<!-- /speechtext:questions -->",
                                                         with: "Friday.\n\n**Q:** Who?\n\nOksana.\n\n<!-- /speechtext:questions -->"))
    }

    func testAQuestionAddsTheSectionInItsPlace() throws {
        let without = final.replacingOccurrences(
            of: "## Questions\n<!-- speechtext:questions -->\n\n**Q:** When?\n\nFriday.\n\n<!-- /speechtext:questions -->\n\n", with: "")
        let asked = try NoteEdit.appending("**Q:** Who?", to: .questions, in: without, call: NoteExample.id, words: NoteExample.spanish,
                                           choices: choices)
        XCTAssertEqual(asked, final.replacingOccurrences(of: "## Questions\n<!-- speechtext:questions -->\n\n**Q:** When?\n\nFriday.",
                                                         with: "## Preguntas\n<!-- speechtext:questions -->\n\n**Q:** Who?"))
        let stray = without.replacingOccurrences(of: "## Transcript", with: "<!-- /speechtext:questions -->\n## Transcript")
        XCTAssertEqual(try NoteEdit.appending("**Q:** Who?", to: .questions, in: stray, call: NoteExample.id, words: NoteExample.spanish,
                                              choices: choices),
                       asked.replacingOccurrences(of: "<!-- /speechtext:questions -->\n\n## Transcript",
                                                  with: "<!-- /speechtext:questions -->\n\n\n## Transcript"))
    }

    func testAQuestionToAnEmptySectionOrTheLastOne() throws {
        let asked = try NoteEdit.appending("**Q:** Why?", to: .questions, in: NoteExample.obsidian, call: NoteExample.id, words: NoteExample.english,
                                           choices: choices)
        XCTAssertTrue(asked.contains("<!-- speechtext:questions -->\n\n**Q:** Why?\n\n<!-- /speechtext:questions -->\n\n## Transcript"))
        let last = try NoteEdit.appending("[00:20:00] **Me:** Bye.", to: .transcript, in: String(final.dropLast()),
                                          call: NoteExample.id, words: NoteExample.english, choices: choices)
        XCTAssertEqual(last, String(final.dropLast()).replacingOccurrences(
            of: "> Згода.\n\n<!--", with: "> Згода.\n\n[00:20:00] **Me:** Bye.\n\n<!--"))
    }

    /// Nothing that is in the section is rewritten or taken away: not a blank line of spaces, not
    /// a line with Windows' ending in a file that has none elsewhere. Only the blank line
    /// missing before the block, or after it, is added.
    func testAQuestionLeavesEveryLineOfTheSectionAsItIs() throws {
        for end in ["Friday.\n", "Friday.\r\n  \r\n", "Friday.\n\n\t\n\r\n", "Friday.\r\n\n"] {
            let file = final.replacingOccurrences(of: "Friday.\n\n<!-- /speechtext:questions -->",
                                                  with: end + "<!-- /speechtext:questions -->")
            let asked = try NoteEdit.appending("**Q:** Who?", to: .questions, in: file, call: NoteExample.id, words: NoteExample.english,
                                               choices: choices)
            let separator = end == "Friday.\n" ? "\n" : ""
            XCTAssertEqual(asked, file.replacingOccurrences(
                of: end + "<!-- /speechtext:questions -->",
                with: end + separator + "**Q:** Who?\n\n<!-- /speechtext:questions -->"), end.debugDescription)
            XCTAssertEqual(try NoteEdit.appending(" \n", to: .questions, in: file, call: NoteExample.id, words: NoteExample.english,
                                                  choices: choices), file, end.debugDescription)
        }
    }

    /// A section made again replaces what is between its markers and keeps its heading.
    func testASectionMadeAgainKeepsItsHeading() throws {
        let renamed = final.replacingOccurrences(of: "## Summary", with: "## TL;DR")
        let remade = try NoteEdit.replacing(.summary, with: "Shipping Friday.", in: renamed, call: NoteExample.id, words: NoteExample.spanish,
                                            choices: choices)
        XCTAssertEqual(remade, renamed.replacingOccurrences(
            of: "<!-- speechtext:summary -->\n<!-- /speechtext:summary -->\n",
            with: "<!-- speechtext:summary -->\n\nShipping Friday.\n\n<!-- /speechtext:summary -->\n"))
    }

    /// The heading a final note has is its own to the last byte, its line ending included.
    func testAHeadingKeptKeepsItsLineEnding() throws {
        let windows = final.replacingOccurrences(of: "## Summary\n", with: "## TL;DR \r\n")
        let remade = try NoteEdit.replacing(.summary, with: "Again.", in: windows, call: NoteExample.id, words: NoteExample.english,
                                            choices: choices)
        XCTAssertTrue(remade.contains("\n\n## TL;DR \r\n<!-- speechtext:summary -->\n\nAgain.\n"), remade)
        let call = CallNote(id: NoteExample.id, status: .final, sections: [.summary: "Again."])
        XCTAssertEqual(try call.written(over: windows, words: NoteExample.english, choices: choices, askedByUser: true), remade)
    }

    /// A rename changes the speaker's name on their lines and their entry in the participants,
    /// and nothing else: the hand corrections on their lines stay.
    func testASpeakerRenamedTouchesOnlyTheirNames() throws {
        let renamed = try NoteEdit.renamingSpeaker("Oksana", to: "Oksana P.", in: final, call: NoteExample.id, choices: choices)
        XCTAssertEqual(renamed, final
            .replacingOccurrences(of: "\"[[Oksana]]\", \"Speaker 2\"]", with: "\"[[Oksana P.]]\", \"Speaker 2\"]")
            .replacingOccurrences(of: "**Oksana:** We ship", with: "**Oksana P.:** We ship"))
        XCTAssertEqual(try NoteEdit.renamingSpeaker("[[Oksana]]", to: "Oksana P.", in: final, call: NoteExample.id, choices: choices), renamed)
        let merged = try NoteEdit.renamingSpeaker("Speaker 2", to: "Oksana", in: final, call: NoteExample.id, choices: choices)
        XCTAssertTrue(merged.contains("participants: [\"Me\", \"[[Oksana]]\"]\n"))
        XCTAssertTrue(merged.contains("[00:12:41] **Oksana:** Agreed."))
        XCTAssertTrue(merged.contains("invited: [\"[[Oksana]]\", \"[[Taras]]\"]\n"))
        let marked = try NoteEdit.renamingSpeaker("Me", to: "a*b", in: final, call: NoteExample.id, choices: choices)
        XCTAssertTrue(marked.contains("participants: [\"a*b\", \"[[Oksana]]\", \"Speaker 2\"]\n"))
        XCTAssertTrue(marked.contains("[00:00:04] **a\\*b:** Shall we start?"))
        XCTAssertEqual(NoteReading(marked).lines.first?.speaker, "a*b")
        let plain = try NoteEdit.renamingSpeaker("Speaker 2", to: "Taras", in: final, call: NoteExample.id,
                                                 choices: NoteChoices(style: .plain))
        XCTAssertTrue(plain.contains("participants: [\"Me\", \"[[Oksana]]\", \"Taras\"]\n"))
    }

    /// A write changes the markers of the sections it writes and no others: a damaged section
    /// it does not write is left exactly as it is, so that putting its marker back mends it.
    func testADamagedSectionAWriteDoesNotWriteIsLeftAsItIs() throws {
        let close = "<!-- /speechtext:transcript -->\n"
        let damaged = final.replacingOccurrences(of: close, with: "")
        let english = NoteExample.english
        let asked = try NoteEdit.appending("**Q:** x", to: .questions, in: damaged, call: NoteExample.id, words: english,
                                           choices: choices)
        let whole = try NoteEdit.appending("**Q:** x", to: .questions, in: final, call: NoteExample.id, words: english,
                                           choices: choices)
        XCTAssertEqual(asked, whole.replacingOccurrences(of: close, with: ""))
        XCTAssertEqual(asked + close, whole)
        XCTAssertEqual(NoteReading(asked + close).lines.count, 3)
        let remade = try NoteEdit.replacing(.summary, with: "Again.", in: damaged, call: NoteExample.id, words: english,
                                            choices: choices)
        XCTAssertEqual(remade + close, try NoteEdit.replacing(.summary, with: "Again.", in: final, call: NoteExample.id,
                                                             words: english, choices: choices))
    }

    /// A name typed as a link is the name inside it: plain on the lines, linked in the
    /// participants.
    func testANameTypedAsALinkIsTheNameInside() throws {
        let renamed = try NoteEdit.renamingSpeaker("Speaker 2", to: " [[Taras]] ", in: final, call: NoteExample.id, choices: choices)
        XCTAssertTrue(renamed.contains("[00:12:41] **Taras:** Agreed."))
        XCTAssertTrue(renamed.contains("participants: [\"Me\", \"[[Oksana]]\", \"[[Taras]]\"]\n"))
        XCTAssertThrowsError(try NoteEdit.renamingSpeaker("Speaker 2", to: "[[ ]]", in: final, call: NoteExample.id, choices: choices))
    }

    /// A rename writes the transcript's lines, and deals with the transcript's own strays as
    /// any write of it does; another section's stray it leaves alone.
    func testARenameDealsWithTheTranscriptsStraysOnly() throws {
        let strays = final + "<!-- /speechtext:transcript -->\n<!-- speechtext:summary -->\n"
        let renamed = try NoteEdit.renamingSpeaker("Me", to: "Vlad", in: strays, call: NoteExample.id, choices: choices)
        XCTAssertTrue(renamed.hasSuffix("> Згода.\n\n<!-- /speechtext:transcript -->\n\n<!-- speechtext:summary -->\n"))
        XCTAssertTrue(renamed.contains("[00:00:04] **Vlad:** Shall we start?"))
        XCTAssertEqual(try NoteEdit.renamingSpeaker("Me", to: "Vlad", in: renamed, call: NoteExample.id, choices: choices), renamed)
    }

    /// A rename writes the transcript, so it is refused where the note has one and the section is
    /// switched off, the participants left as they are too. A note with no transcript has none to
    /// write, and the name in its participants can still be changed.
    func testARenameDoesNotWriteATranscriptSwitchedOff() throws {
        let off = NoteChoices(style: .obsidian, sections: [.summary])
        XCTAssertThrowsError(try NoteEdit.renamingSpeaker("Speaker 2", to: "Taras", in: final, call: NoteExample.id, choices: off)) {
            XCTAssertEqual($0 as? NoteWriteRefusal, .sectionOff(.transcript))
        }
        var call = NoteExample.note(style: .obsidian, status: .final)
        call.sections = [.summary: "Short."]
        let none = try call.written(over: nil, words: NoteExample.english, choices: off)
        XCTAssertEqual(try NoteEdit.renamingSpeaker("Speaker 2", to: "Taras", in: none, call: NoteExample.id, choices: off),
                       none.replacingOccurrences(of: "\"Speaker 2\"", with: "\"[[Taras]]\""))
    }

    /// A name that is empty or breaks a line would leave the speaker's lines unreadable.
    func testANameThatIsNoNameIsRefused() {
        for name in ["", "   ", "Ok\nsana", "Ok\r\nsana", "Ok\u{2028}sana"] {
            XCTAssertThrowsError(try NoteEdit.renamingSpeaker("Oksana", to: name, in: final, call: NoteExample.id, choices: choices), name) {
                XCTAssertEqual($0 as? NoteWriteRefusal, .notAName)
            }
        }
    }
}

// MARK: - Any note, edited at random (NoteDocument.swift)

/// Notes a person could leave, then written over by every write the app makes: a session's,
/// a final note's made again at the user's request, a question added, a section made again, a
/// speaker renamed. Outside the pairs the user's bytes come through — a stray marker of a
/// section written may have its line emptied — a damaged section a write does not write is
/// left exactly as it was, no pair is made around the user's text, and writing again changes
/// nothing. The notes come from a seeded generator, so a failure is the same on every run.
final class NoteRandomEditTests: XCTestCase {

    /// Lines a person might type, paste or leave behind: Markdown of every kind, and markers
    /// whole, spaced, escaped, or of a section this version does not know.
    private static let typed: [String] = {
        var lines = ["", "Plain words.", "## Summary", "# Title", "### Sub", " ## indented", "```", "~~~", "```ls``` is it",
                     "Underlined", "---", "===", "> a quote", "- [ ] a task", "[00:00:01] **Me:** typed", "<!-- a comment -->",
                     "\\<!-- speechtext:summary -->", "<!-- speechtext:notes -->", "<!-- /speechtext:notes -->"]
        for section in NoteSection.allCases {
            lines += [section.marker, section.closingMarker, "  " + section.marker + "\t", "\t" + section.closingMarker]
        }
        return lines
    }()

    /// What a section might be given to hold: anything, markers of every section included.
    private static let contents = ["", "Short.", "One\nTwo\n\nThree", "# Big\n```\nleft open", "Underlined\n---\nbelow",
                                   "<!-- /speechtext:summary -->\n<!-- speechtext:transcript -->", "  <!-- speechtext:questions -->",
                                   "- [ ] a\n- [x] b", "[00:00:01] **Me:** hi\n\n[00:00:02] **Speaker 1:** yes", "A\n  \n", "\r\nB\r"]

    func testRandomEditsKeepTheUsersTextAndSettle() throws {
        var random = Seeded(state: 0x5EED_2026_1213)
        var cases = 0, anew = 0, held = 0, damagedNotWritten = 0
        var writes: [String: Int] = [:]
        for style in NoteStyle.allCases {
            for status in NoteStatus.allCases {
                for _ in 0..<500 {
                    cases += 1
                    let choices = NoteChoices(style: style, sections: Set(NoteSection.allCases.filter { _ in random.below(4) != 0 }))
                    let base = try note(status, &random).written(over: nil, words: words(&random), choices: choices)
                    let edited = edit(base, &random)
                    let words = words(&random)
                    let before = Pairs(edited)
                    let enabled = NoteSection.allCases.filter(choices.sections.contains)
                    var kind = status != .final ? "session" : ["again", "append", "replace", "rename"][random.below(4)]
                    if enabled.isEmpty, kind == "append" || kind == "replace" { kind = "again" }
                    var written: Set<NoteSection>
                    var once: String
                    var twice: String?
                    switch kind {
                    case "append", "replace":
                        let section = enabled[random.below(enabled.count)]
                        let content = Self.contents[random.below(Self.contents.count)]
                        written = [section]
                        if kind == "append" {
                            once = try NoteEdit.appending(content, to: section, in: edited, call: NoteExample.id, words: words,
                                                          choices: choices)
                        } else {
                            once = try NoteEdit.replacing(section, with: content, in: edited, call: NoteExample.id,
                                                          words: words, choices: choices)
                            twice = try NoteEdit.replacing(section, with: content, in: once, call: NoteExample.id,
                                                           words: words, choices: choices)
                        }
                    case "rename":
                        written = before.pairs[.transcript] == nil ? [] : [.transcript]
                        var on = choices, off = choices
                        on.sections.insert(.transcript)
                        off.sections.remove(.transcript)
                        once = try NoteEdit.renamingSpeaker("Me", to: "Vlad", in: edited, call: NoteExample.id, choices: on)
                        twice = try NoteEdit.renamingSpeaker("Me", to: "Vlad", in: once, call: NoteExample.id, choices: on)
                        if !written.isEmpty {
                            XCTAssertThrowsError(try NoteEdit.renamingSpeaker("Me", to: "Vlad", in: edited, call: NoteExample.id,
                                                                              choices: off), "case \(cases)") {
                                XCTAssertEqual($0 as? NoteWriteRefusal, .sectionOff(.transcript), "case \(cases)")
                            }
                        }
                    default:
                        let next = note(status == .final ? .final : [.recording, .live][random.below(2)], &random)
                        written = Set(next.sections.keys).intersection(choices.sections)
                        once = try next.written(over: edited, words: words, choices: choices, askedByUser: status == .final)
                        twice = try next.written(over: once, words: words, choices: choices, askedByUser: status == .final)
                    }
                    writes[kind, default: 0] += 1
                    if let twice { XCTAssertEqual(twice, once, "case \(cases), \(kind): a second write changed the note") }
                    let after = Pairs(once)
                    if check(before: before, after: after, written: written, case: cases, kind: kind) { anew += 1 }
                    if written.contains(where: { !after.orphans[$0, default: []].isEmpty }) { held += 1 }
                    if NoteSection.allCases.contains(where: { !written.contains($0) && !before.orphans[$0, default: []].isEmpty }) {
                        damagedNotWritten += 1
                    }
                }
            }
        }
        XCTAssertEqual(cases, 4_500)
        XCTAssertGreaterThan(anew, 200, "the edits should damage pairs often enough to make the app write sections anew")
        XCTAssertGreaterThan(damagedNotWritten, 200, "the edits should damage sections a write does not write")
        print("NoteRandomEditTests: \(cases) cases \(writes.sorted { $0.key < $1.key }), \(anew) with a section written anew, "
              + "\(damagedNotWritten) with a damaged section not written, \(held) with a stray held")
    }

    /// What is written into a section settles at once: written, read back and written again,
    /// it is the same, whatever it held.
    func testWhatTheAppWritesSettlesAtOnce() throws {
        var random = Seeded(state: 0x5E77_1E00)
        let pieces = ["A", "  ", "\t", "\n", "\r\n", "\r", " \n", "<!-- speechtext:summary -->", "\\", "—", "## h", "```", "\n\n"]
        let choices = NoteChoices(style: .obsidian)
        for number in 0..<1_000 {
            let content = (0..<random.below(9)).map { _ in pieces[random.below(pieces.count)] }.joined()
            let first = try CallNote(id: NoteExample.id, status: .live, sections: [.summary: content])
                .written(over: nil, words: NoteExample.english, choices: choices)
            let read = try XCTUnwrap(NoteReading(first).sections[.summary], "case \(number)")
            let again = try CallNote(id: NoteExample.id, status: .live, sections: [.summary: read])
                .written(over: first, words: NoteExample.english, choices: choices)
            XCTAssertEqual(again, first, "case \(number): \(content.debugDescription)")
        }
    }

    private func note(_ status: NoteStatus, _ random: inout Seeded) -> CallNote {
        var sections: [NoteSection: String] = [:]
        for section in NoteSection.allCases { sections[section] = Self.contents[random.below(Self.contents.count)] }
        return CallNote(id: NoteExample.id, status: status, app: "Zoom", started: NoteExample.started, sections: sections)
    }

    private func words(_ random: inout Seeded) -> NoteWords {
        random.below(2) == 0 ? NoteExample.english : NoteExample.ukrainian
    }

    /// The note's body, edited a few times over: lines typed, deleted, copied, swapped, given
    /// Windows' line ending, and the last newline taken away.
    private func edit(_ note: String, _ random: inout Seeded) -> String {
        let split = note.range(of: "\n---\n")!.upperBound
        var lines = physicalLines(note[split...]).map(String.init)
        for _ in 0..<(1 + random.below(5)) {
            switch random.below(5) {
            case 0, 1: lines.insert(Self.typed[random.below(Self.typed.count)] + "\n", at: random.below(lines.count + 1))
            case 2: if !lines.isEmpty { lines.remove(at: random.below(lines.count)) }
            case 3:
                guard !lines.isEmpty else { continue }
                let from = random.below(lines.count), count = min(1 + random.below(4), lines.count - from)
                lines.insert(contentsOf: lines[from..<from + count], at: random.below(lines.count + 1))
            default:
                guard lines.count > 1 else { continue }
                lines.swapAt(random.below(lines.count), random.below(lines.count))
            }
        }
        if !lines.isEmpty, random.below(4) == 0 {
            let index = random.below(lines.count)
            lines[index] = String(lines[index].dropLast()) + "\r\n"
        }
        if !lines.isEmpty, random.below(6) == 0 { lines[lines.count - 1] = String(lines[lines.count - 1].dropLast()) }
        return String(note[..<split]) + lines.joined()
    }

    /// Checks one case, and says whether a section was written anew in it.
    private func check(before: Pairs, after: Pairs, written: Set<NoteSection>, case number: Int, kind: String) -> Bool {
        let anew = written.contains { before.pairs[$0] == nil }
        // The same text, but that a section written anew after a last line with no newline
        // gives that line the one it needs.
        func same(_ was: String?, _ now: String?) -> Bool {
            guard let was, let now else { return was == now }
            return now == was || (anew && !was.hasLineEnd && now.hasPrefix(was) && isBreak(now.dropFirst(was.count)))
        }
        for section in NoteSection.allCases {
            if written.contains(section) {
                XCTAssertEqual(after.pairs[section], 1, "case \(number), \(kind): \(section) has no single pair")
            } else {
                XCTAssertTrue(same(before.pairText[section], after.pairText[section]),
                              "case \(number), \(kind): \(section), not written, changed or gained a pair")
                let was = before.orphanText[section, default: []], now = after.orphanText[section, default: []]
                XCTAssertTrue(was.count == now.count && zip(was, now).allSatisfy(same),
                              "case \(number), \(kind): \(section), not written, had its markers changed")
            }
        }
        var actual = after.outside.map(\.line)[...]
        for (line, orphanOf) in before.outside {
            let ending = line[lineContent(line).endIndex...]
            let emptiable = orphanOf.map(written.contains) ?? false
            while true {
                if let next = actual.first, next == line || (emptiable && next == ending) {
                    actual = actual.dropFirst()
                } else if emptiable, ending.isEmpty, actual.first.map({ $0 != line }) ?? true {
                    // An emptied last line with no newline leaves no line at all.
                } else if anew, let next = actual.first, isBreak(next) {
                    actual = actual.dropFirst()
                    continue
                } else if anew, ending.isEmpty, let next = actual.first, next.hasPrefix(line), isBreak(next.dropFirst(line.count)) {
                    actual = actual.dropFirst()
                } else {
                    XCTFail("case \(number), \(kind): the user's line \(line.debugDescription) did not come through")
                    return anew
                }
                break
            }
        }
        XCTAssertTrue(actual.allSatisfy { anew && isBreak($0) }, "case \(number), \(kind): text was added outside the pairs")
        return anew
    }

    private func isBreak(_ line: Substring) -> Bool { line == "\n" || line == "\r\n" }

    /// The pair rule once more, apart from the code under test: a body's pairs, each with its
    /// heading line, and the markers that belong to none.
    private struct Pairs {
        var pairs: [NoteSection: Int] = [:]
        var pairText: [NoteSection: String] = [:]
        var orphans: [NoteSection: [Int]] = [:]
        var orphanText: [NoteSection: [String]] = [:]
        /// The lines outside every pair, each with the section it is an orphan marker of.
        var outside: [(line: Substring, orphanOf: NoteSection?)] = []

        init(_ note: String) {
            let lines = physicalLines(note[note.range(of: "\n---\n")!.upperBound...])
            let markers: [(Int, NoteSection, Bool)] = lines.indices.compactMap { index in
                let content = lineContent(lines[index]).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
                for section in NoteSection.allCases {
                    if content == section.marker { return (index, section, false) }
                    if content == section.closingMarker { return (index, section, true) }
                }
                return nil
            }
            var inPair: Set<Int> = []
            var next = 0
            while next < markers.count {
                let (index, section, closes) = markers[next]
                if !closes, next + 1 < markers.count, markers[next + 1].1 == section, markers[next + 1].2, pairs[section] == nil {
                    pairs[section] = 1
                    let above = index > 0 ? lineContent(lines[index - 1]) : ""
                    let hashes = above.prefix { $0 == "#" }.count
                    let heading = (1...6).contains(hashes) && (above.dropFirst(hashes).first.map { $0 == " " || $0 == "\t" } ?? true)
                    let range = (heading ? index - 1 : index)...markers[next + 1].0
                    inPair.formUnion(range)
                    pairText[section] = lines[range].joined()
                    next += 2
                } else {
                    orphans[section, default: []].append(index)
                    orphanText[section, default: []].append(String(lines[index]))
                    next += 1
                }
            }
            let orphanOf = Dictionary(uniqueKeysWithValues: orphans.flatMap { section, lines in lines.map { ($0, section) } })
            outside = lines.indices.filter { !inPair.contains($0) }.map { (lines[$0], orphanOf[$0]) }
        }
    }
}
