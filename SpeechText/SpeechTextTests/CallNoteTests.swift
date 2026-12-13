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
                                     transcript: "Стенограма", me: "Я", speaker: { "Мовець \($0)" })
    static let spanish = NoteWords(language: "es", summary: "Resumen", actionItems: "Tareas", questions: "Preguntas",
                                   transcript: "Transcripción", me: "Yo", speaker: { "Hablante \($0)" })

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
                     "line\nbreak", "end:"] {
            XCTAssertTrue(FrontMatter.needsQuotes(text, inList: false), text)
        }
        for text in ["Weekly sync", "Zoom", "groq/whisper-large-v3-turbo", "uk", "Оксана", "call", "Speaker 2", "it's"] {
            XCTAssertFalse(FrontMatter.needsQuotes(text, inList: false), text)
        }
        XCTAssertTrue(FrontMatter.needsQuotes("a, b", inList: true))
        XCTAssertFalse(FrontMatter.needsQuotes("a, b", inList: false))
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

    /// Obsidian's Properties write a list one item a line once the user edits it there.
    func testAListOneItemALineIsRead() {
        let block = matter("tags:\n  - call\n  - \"work: q4\"\n- loose\nnext: 1\n")
        XCTAssertEqual(block.list("tags"), ["call", "work: q4", "loose"])
        XCTAssertEqual(block.text("next"), "1")
        XCTAssertEqual(matter("empty:\n").text("empty"), "")
        XCTAssertEqual(matter("k: plain # a comment\n").text("k"), "plain")
        XCTAssertEqual(matter("k: 'it''s'\n").text("k"), "it's")
        XCTAssertEqual(matter("k: [a, 'b, c', \"d\"]\n").list("k"), ["a", "b, c", "d"])
        XCTAssertEqual(matter("k: []\n").list("k"), [])
        XCTAssertEqual(matter("url: http://x.y/z\n").text("url"), "http://x.y/z")
        XCTAssertEqual(matter("a:b: c\n").text("a:b"), "c")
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
    /// call's note. One whose front matter cannot be found — a line above it, its closing
    /// `---` gone — could be a final note, and is refused, as is one with no id.
    func testAFileNotKnownToBeThisCallsNoteIsRefused() {
        let final = NoteExample.obsidian.replacingOccurrences(of: "status: live", with: "status: final")
        let call = NoteExample.note(style: .obsidian)
        for file in ["Just text.\n", "\n" + final, " " + final,
                     final.replacingOccurrences(of: "tags: [call]\n---\n", with: "tags: [call]\n"),
                     NoteExample.obsidian.replacingOccurrences(of: "id: 6f1d2c4e-9a3b-4c57-8e21-0b5a7d3f9c10\n", with: "")] {
            XCTAssertEqual(refusal(call, over: file), .notACallNote, file)
            XCTAssertEqual(refusal(call, over: file, asked: true), .notACallNote, file)
        }
        XCTAssertThrowsError(try NoteEdit.appending("**Q:** ?", to: .questions, in: "\n" + final, words: NoteExample.english,
                                                    choices: NoteChoices(style: .obsidian))) {
            XCTAssertEqual($0 as? NoteWriteRefusal, .notACallNote)
        }
        XCTAssertEqual(write(call, over: ""), NoteExample.obsidian)
    }

    /// A note a later version of the contract wrote is left alone; a state typed by hand is
    /// read as a person means it.
    func testALaterSchemaIsLeftAloneAndAFinalTypedByHandIsFinal() {
        let later = NoteExample.obsidian.replacingOccurrences(of: "schema: 1", with: "schema: 2")
        XCTAssertEqual(refusal(NoteExample.note(style: .obsidian), over: later, asked: true), .laterSchema(2))
        XCTAssertThrowsError(try NoteEdit.renamingSpeaker("Me", to: "Vlad", in: later, style: .obsidian)) {
            XCTAssertEqual($0 as? NoteWriteRefusal, .laterSchema(2))
        }
        for typed in ["Final", " FINAL"] {
            let final = NoteExample.obsidian.replacingOccurrences(of: "status: live", with: "status: \(typed)")
            XCTAssertEqual(refusal(NoteExample.note(style: .obsidian), over: final), .final, typed)
            XCTAssertEqual(NoteReading(final).status, .final, typed)
        }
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
        XCTAssertThrowsError(try NoteEdit.appending("**Q:** ?", to: .questions, in: final, words: NoteExample.english,
                                                    choices: transcriptOnly)) {
            XCTAssertEqual($0 as? NoteWriteRefusal, .sectionOff(.questions))
        }
        XCTAssertThrowsError(try NoteEdit.replacing(.summary, with: "x", in: final, words: NoteExample.english,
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
            let remade = try NoteEdit.replacing(.summary, with: "new", in: edited, words: words, choices: choices)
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
        let asked = try NoteEdit.appending("**Q:** Who?\n\nOksana.", to: .questions, in: final, words: NoteExample.english,
                                           choices: choices)
        XCTAssertEqual(asked, final.replacingOccurrences(of: "Friday.\n\n<!-- /speechtext:questions -->",
                                                         with: "Friday.\n\n**Q:** Who?\n\nOksana.\n\n<!-- /speechtext:questions -->"))
    }

    func testAQuestionAddsTheSectionInItsPlace() throws {
        let without = final.replacingOccurrences(
            of: "## Questions\n<!-- speechtext:questions -->\n\n**Q:** When?\n\nFriday.\n\n<!-- /speechtext:questions -->\n\n", with: "")
        let asked = try NoteEdit.appending("**Q:** Who?", to: .questions, in: without, words: NoteExample.spanish,
                                           choices: choices)
        XCTAssertEqual(asked, final.replacingOccurrences(of: "## Questions\n<!-- speechtext:questions -->\n\n**Q:** When?\n\nFriday.",
                                                         with: "## Preguntas\n<!-- speechtext:questions -->\n\n**Q:** Who?"))
        let stray = without.replacingOccurrences(of: "## Transcript", with: "<!-- /speechtext:questions -->\n## Transcript")
        XCTAssertEqual(try NoteEdit.appending("**Q:** Who?", to: .questions, in: stray, words: NoteExample.spanish,
                                              choices: choices),
                       asked.replacingOccurrences(of: "<!-- /speechtext:questions -->\n\n## Transcript",
                                                  with: "<!-- /speechtext:questions -->\n\n\n## Transcript"))
    }

    func testAQuestionToAnEmptySectionOrTheLastOne() throws {
        let asked = try NoteEdit.appending("**Q:** Why?", to: .questions, in: NoteExample.obsidian, words: NoteExample.english,
                                           choices: choices)
        XCTAssertTrue(asked.contains("<!-- speechtext:questions -->\n\n**Q:** Why?\n\n<!-- /speechtext:questions -->\n\n## Transcript"))
        let last = try NoteEdit.appending("[00:20:00] **Me:** Bye.", to: .transcript, in: String(final.dropLast()),
                                          words: NoteExample.english, choices: choices)
        XCTAssertEqual(last, String(final.dropLast()).replacingOccurrences(
            of: "> Згода.\n\n<!--", with: "> Згода.\n\n[00:20:00] **Me:** Bye.\n\n<!--"))
    }

    /// A section made again replaces what is between its markers and keeps its heading.
    func testASectionMadeAgainKeepsItsHeading() throws {
        let renamed = final.replacingOccurrences(of: "## Summary", with: "## TL;DR")
        let remade = try NoteEdit.replacing(.summary, with: "Shipping Friday.", in: renamed, words: NoteExample.spanish,
                                            choices: choices)
        XCTAssertEqual(remade, renamed.replacingOccurrences(
            of: "<!-- speechtext:summary -->\n<!-- /speechtext:summary -->\n",
            with: "<!-- speechtext:summary -->\n\nShipping Friday.\n\n<!-- /speechtext:summary -->\n"))
    }

    /// A rename changes the speaker's name on their lines and their entry in the participants,
    /// and nothing else: the hand corrections on their lines stay.
    func testASpeakerRenamedTouchesOnlyTheirNames() throws {
        let renamed = try NoteEdit.renamingSpeaker("Oksana", to: "Oksana P.", in: final, style: .obsidian)
        XCTAssertEqual(renamed, final
            .replacingOccurrences(of: "\"[[Oksana]]\", \"Speaker 2\"]", with: "\"[[Oksana P.]]\", \"Speaker 2\"]")
            .replacingOccurrences(of: "**Oksana:** We ship", with: "**Oksana P.:** We ship"))
        XCTAssertEqual(try NoteEdit.renamingSpeaker("[[Oksana]]", to: "Oksana P.", in: final, style: .obsidian), renamed)
        let merged = try NoteEdit.renamingSpeaker("Speaker 2", to: "Oksana", in: final, style: .obsidian)
        XCTAssertTrue(merged.contains("participants: [\"Me\", \"[[Oksana]]\"]\n"))
        XCTAssertTrue(merged.contains("[00:12:41] **Oksana:** Agreed."))
        XCTAssertTrue(merged.contains("invited: [\"[[Oksana]]\", \"[[Taras]]\"]\n"))
        let marked = try NoteEdit.renamingSpeaker("Me", to: "a*b", in: final, style: .obsidian)
        XCTAssertTrue(marked.contains("participants: [\"a*b\", \"[[Oksana]]\", \"Speaker 2\"]\n"))
        XCTAssertTrue(marked.contains("[00:00:04] **a\\*b:** Shall we start?"))
        XCTAssertEqual(NoteReading(marked).lines.first?.speaker, "a*b")
        let plain = try NoteEdit.renamingSpeaker("Speaker 2", to: "Taras", in: final, style: .plain)
        XCTAssertTrue(plain.contains("participants: [\"Me\", \"[[Oksana]]\", \"Taras\"]\n"))
    }

    /// A name that is empty or breaks a line would leave the speaker's lines unreadable.
    func testANameThatIsNoNameIsRefused() {
        for name in ["", "   ", "Ok\nsana", "Ok\r\nsana", "Ok\u{2028}sana"] {
            XCTAssertThrowsError(try NoteEdit.renamingSpeaker("Oksana", to: name, in: final, style: .obsidian), name) {
                XCTAssertEqual($0 as? NoteWriteRefusal, .notAName)
            }
        }
    }
}

// MARK: - Any note, edited at random (NoteDocument.swift)

/// Notes a person could leave, written over: outside the app's pairs every byte comes through
/// but an orphan marker's, whose line is left empty, and a second write changes nothing. The edits come from a seeded generator, so a failure
/// is the same failure on every run, and its case number finds it.
final class NoteRandomEditTests: XCTestCase {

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
    }

    /// Lines a person might type, paste or leave behind: Markdown of every kind that decided
    /// where a section ended before the pairs, and markers whole, spaced, escaped, or of a
    /// section this version does not know.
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
                                   "- [ ] a\n- [x] b", "[00:00:01] **Me:** hi\n\n[00:00:02] **Speaker 1:** yes"]

    func testRandomEditsKeepTheUsersTextAndSettle() throws {
        var random = Seeded(state: 0x5EED_2026_1213)
        var cases = 0, inserted = 0
        for style in NoteStyle.allCases {
            for status in NoteStatus.allCases {
                for _ in 0..<300 {
                    cases += 1
                    let choices = NoteChoices(style: style, sections: Set(NoteSection.allCases.filter { _ in random.next() % 4 != 0 }))
                    let base = try note(status, &random).written(over: nil, words: words(&random), choices: choices)
                    let edited = edit(base, &random)
                    let asked = status == .final
                    let next = note(asked ? .final : [.recording, .live][Int(random.next() % 2)], &random)
                    let words = words(&random)
                    let once = try next.written(over: edited, words: words, choices: choices, askedByUser: asked)
                    let twice = try next.written(over: once, words: words, choices: choices, askedByUser: asked)
                    XCTAssertEqual(twice, once, "case \(cases): a second write changed the note")
                    let written = Set(next.sections.keys).intersection(choices.sections)
                    if check(edited: edited, written: once, sections: written, case: cases) { inserted += 1 }
                }
            }
        }
        XCTAssertEqual(cases, 2_700)
        XCTAssertGreaterThan(inserted, 100, "the edits should damage pairs often enough to make the app write sections anew")
    }

    private func note(_ status: NoteStatus, _ random: inout Seeded) -> CallNote {
        var sections: [NoteSection: String] = [:]
        for section in NoteSection.allCases {
            sections[section] = Self.contents[Int(random.next() % UInt64(Self.contents.count))]
        }
        return CallNote(id: NoteExample.id, status: status, app: "Zoom", started: NoteExample.started, sections: sections)
    }

    private func words(_ random: inout Seeded) -> NoteWords {
        random.next() % 2 == 0 ? NoteExample.english : NoteExample.ukrainian
    }

    /// The note's body, edited a few times over: lines typed, deleted, copied, swapped, given
    /// Windows' line ending, and the last newline taken away.
    private func edit(_ note: String, _ random: inout Seeded) -> String {
        let split = note.range(of: "\n---\n")!.upperBound
        var lines = physicalLines(note[split...]).map(String.init)
        func at(_ count: Int) -> Int { Int(random.next() % UInt64(max(count, 1))) }
        for _ in 0..<(1 + at(5)) {
            switch at(5) {
            case 0, 1: lines.insert(Self.typed[at(Self.typed.count)] + "\n", at: at(lines.count + 1))
            case 2: if !lines.isEmpty { lines.remove(at: at(lines.count)) }
            case 3:
                guard !lines.isEmpty else { continue }
                let from = at(lines.count), count = min(1 + at(4), lines.count - from)
                lines.insert(contentsOf: lines[from..<from + count], at: at(lines.count + 1))
            default:
                guard lines.count > 1 else { continue }
                lines.swapAt(at(lines.count), at(lines.count))
            }
        }
        if !lines.isEmpty, at(4) == 0 {
            let index = at(lines.count)
            lines[index] = String(lines[index].dropLast()) + "\r\n"
        }
        if !lines.isEmpty, at(6) == 0 { lines[lines.count - 1] = String(lines[lines.count - 1].dropLast()) }
        return String(note[..<split]) + lines.joined()
    }

    /// Checks one case, and says whether a section was written anew in it.
    private func check(edited: String, written: String, sections: Set<NoteSection>, case number: Int) -> Bool {
        let before = Pairs(edited), after = Pairs(written)
        for section in sections { XCTAssertEqual(after.pairs[section], 1, "case \(number): \(section) has no single pair") }
        XCTAssertEqual(after.orphans.values.joined().count, 0, "case \(number): a marker of no pair is left")
        let pieces = before.piecesWithOrphansEmptied
        let anew = sections.contains { before.pairs[$0] == nil }
        if !anew {
            XCTAssertEqual(after.outside, pieces.joined(), "case \(number): the user's text changed")
            return false
        }
        // A section written anew may bring line breaks with it, and nothing else.
        var rest = Substring(after.outside)
        for piece in pieces where !piece.isEmpty {
            guard let found = rest.range(of: piece) else {
                XCTFail("case \(number): the user's text is missing: \(piece.debugDescription)")
                return true
            }
            XCTAssertTrue(rest[..<found.lowerBound].allSatisfy { $0 == "\n" || $0 == "\r\n" }, "case \(number): text added")
            rest = rest[found.upperBound...]
        }
        XCTAssertTrue(rest.allSatisfy { $0 == "\n" || $0 == "\r\n" }, "case \(number): text added at the end")
        return true
    }

    /// The pair rule once more, apart from the code under test: a body's pairs, its heading
    /// line included, and the markers that belong to none.
    private struct Pairs {
        var lines: [Substring] = []
        var inPair: Set<Int> = []
        var orphans: [NoteSection: [Int]] = [:]
        var pairs: [NoteSection: Int] = [:]

        init(_ note: String) {
            lines = physicalLines(note[note.range(of: "\n---\n")!.upperBound...])
            let markers: [(Int, NoteSection, Bool)] = lines.indices.compactMap { index in
                let content = lineContent(lines[index]).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
                for section in NoteSection.allCases {
                    if content == section.marker { return (index, section, false) }
                    if content == section.closingMarker { return (index, section, true) }
                }
                return nil
            }
            var next = 0
            while next < markers.count {
                let (index, section, closes) = markers[next]
                if !closes, next + 1 < markers.count, markers[next + 1].1 == section, markers[next + 1].2, pairs[section] == nil {
                    pairs[section] = 1
                    let above = index > 0 ? lineContent(lines[index - 1]) : ""
                    let hashes = above.prefix { $0 == "#" }.count
                    let heading = (1...6).contains(hashes) && (above.dropFirst(hashes).first.map { $0 == " " || $0 == "\t" } ?? true)
                    inPair.formUnion((heading ? index - 1 : index)...markers[next + 1].0)
                    next += 2
                } else {
                    orphans[section, default: []].append(index)
                    next += 1
                }
            }
        }

        /// Everything outside the pairs.
        var outside: String { lines.indices.filter { !inPair.contains($0) }.map { String(lines[$0]) }.joined() }

        /// The runs of lines outside the pairs, every orphan marker's line left empty.
        var piecesWithOrphansEmptied: [String] {
            let stray = Set(orphans.values.joined())
            var pieces: [String] = [], piece = ""
            for index in lines.indices {
                if inPair.contains(index) {
                    if !piece.isEmpty { pieces.append(piece) }
                    piece = ""
                } else {
                    piece += stray.contains(index) ? String(lines[index][lineContent(lines[index]).endIndex...]) : String(lines[index])
                }
            }
            if !piece.isEmpty { pieces.append(piece) }
            return pieces
        }
    }
}
