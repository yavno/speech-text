// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import os
import XCTest
@testable import SpeechTextCore

private let kyiv = TimeZone(identifier: "Europe/Kyiv")!
private let began = NoteDate(text: "2026-11-25T14:02:17+02:00")!

private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = kyiv
    return calendar
}

/// A note as the app writes one.
private func written(_ id: UUID = UUID(), _ status: NoteStatus = .final, _ lines: [NoteLine] = [], title: String? = "Spanish lesson",
                     audio: String? = nil, summary: String? = nil, tasks: String? = nil, language: String = "en") throws -> String {
    var sections: [NoteSection: String] = [.transcript: NoteLine.transcript(lines)]
    (sections[.summary], sections[.actionItems]) = (summary, tasks)
    return try CallNote(id: id, status: status, app: "Zoom", title: title, started: began,
                        ended: NoteDate(began.date.addingTimeInterval(686), in: kyiv), audio: audio, sections: sections)
        .written(over: nil, words: NoteWords(language: language), choices: NoteChoices(style: .obsidian))
}

private func page(_ text: String, yourName: String = "") -> CallPageNote? {
    CallPageNote(text, at: URL(fileURLWithPath: "/Notes/a.md"), isWaiting: false, yourName: yourName)
}

private let lines = [NoteLine(time: 245, speaker: "Speaker 1", text: "¿Adónde fuiste?", translation: "Куди ти їздила?"),
                     NoteLine(time: 252, speaker: "Me", text: "До Валенсії."), NoteLine(time: 252, speaker: "Speaker 1", text: "Ah, sí."),
                     NoteLine(time: 3845, speaker: "Me", text: "Дякую.")]

// MARK: - The note (CallPageNote.swift, NoteMarkdown.swift)

final class CallPageNoteTests: XCTestCase {

    private func shown(_ text: String) -> [String] {
        NoteBlock.blocks(in: text).map { block in
            let mark = switch block.kind {
            case .paragraph: "¶"
            case .heading: "#"
            case .item(let mark): mark
            case .task(let isDone): isDone ? "[x]" : "[ ]"
            }
            return String(repeating: "  ", count: block.level) + mark + " " + String(block.text.characters)
        }
    }

    func testASummarysMarkdown() {
        XCTAssertEqual(shown("""
            We spoke of the past tense
            and of Valencia.

            A second paragraph.
            ### Agreed
            - one
              goes on
                - deeper
                - deeper still
            * back
            3. third
            12) twelfth

            - [ ] write ten sentences
            \t- [x] done
            - [link]
            -not an item
            #nor a heading
            """), ["¶ We spoke of the past tense and of Valencia.", "¶ A second paragraph.", "# Agreed", "• one goes on", "  • deeper",
                   "  • deeper still", "• back", "3. third", "12. twelfth", "[ ] write ten sentences", "  [x] done",
                   "• [link] -not an item #nor a heading"])
        XCTAssertEqual(shown(""), [])
        XCTAssertEqual(shown("\n \n"), [])
        // What the writer does to a line that looks like a marker.
        XCTAssertEqual(shown("\\<!-- speechtext:summary -->"), ["¶ <!-- speechtext:summary -->"])
    }

    func testEmphasisIsKeptAndALinkLeadsNowhere() throws {
        let text = try XCTUnwrap(NoteBlock.blocks(in: "*me gustó* and **bold**, [a page](https://example.com), [[Oksana]], [[People/Taras|Taras]], ![[a.png]]").first).text
        XCTAssertEqual(String(text.characters), "me gustó and bold, a page, Oksana, Taras, a.png")
        XCTAssertEqual(text.runs.compactMap(\.inlinePresentationIntent), [.emphasized, .stronglyEmphasized])
        XCTAssertTrue(text.runs.allSatisfy { $0.link == nil && $0.imageURL == nil })
    }

    func testAPageHoldsWhatItsNoteSays() throws {
        let id = UUID()
        let note = try XCTUnwrap(page(written(id, .live, lines, audio: "[[a.m4a]]", summary: "We spoke.", tasks: "- [ ] write")))
        XCTAssertEqual([note.call.name, note.call.state.title], ["Spanish lesson", "Draft"])
        XCTAssertEqual(note.call.call, id)
        XCTAssertEqual(note.lines.map(\.said), lines)
        XCTAssertEqual(note.lines.map(\.isMine), [false, true, false, true])
        XCTAssertEqual(note.summary.map(\.kind), [.paragraph])
        XCTAssertEqual(note.actionItems.map(\.kind), [.task(isDone: false)])
        XCTAssertTrue(note.hasSummary)
        XCTAssertEqual(note.audio, "[[a.m4a]]")
        XCTAssertEqual(note.lines[0].spoken, "Speaker 1, 4 minutes, 5 seconds, ¿Adónde fuiste?, Куди ти їздила?")

        // As stage 1 writes it: nothing in any section, and a key with nothing in it names no file.
        let bare = try XCTUnwrap(page(written()))
        XCTAssertEqual(bare.lines, [])
        XCTAssertFalse(bare.hasSummary)
        XCTAssertNil(bare.audio)
        for nothing in ["null", "", "~"] { XCTAssertNil(try page(written(audio: "x").replacingOccurrences(of: "audio: x", with: "audio: \(nothing)"))?.audio) }
        XCTAssertNil(page("# Shopping\n"))
    }

    /// A call there was no engine for says so, in whatever language the note was written; one in
    /// which nobody spoke does not, nor one with a line.
    func testACallThatWasNotTranscribed() throws {
        XCTAssertGreaterThan(NoteWords.shippedLanguages.count, 1)
        for language in NoteWords.shippedLanguages {
            let words = NoteWords(language: language)
            func text(_ transcript: String) throws -> CallPageNote? {
                try page(CallNote(id: UUID(), status: .final, app: "Zoom", title: nil, started: began, ended: nil, audio: "[[a.m4a]]", sections: [.transcript: transcript])
                    .written(over: nil, words: words, choices: NoteChoices(style: .obsidian)))
            }
            XCTAssertEqual(try text("![[a.m4a]]\n\n" + words.noTranscript)?.isNotTranscribed, true, language)
            XCTAssertEqual(try text(words.noTranscript)?.isNotTranscribed, true, language)
            XCTAssertEqual(try text("![[a.m4a]]")?.isNotTranscribed, false, language)
            XCTAssertEqual(try text(words.noTranscript + "\n\n" + NoteLine.transcript(lines))?.isNotTranscribed, false, language)
        }
    }

    /// The user is told by name, in whatever language the note was written.
    func testWhoTheUserIs() throws {
        let said = [NoteLine(time: 0, speaker: "Я", text: "a"), NoteLine(time: 1, speaker: "Lucía", text: "b"), NoteLine(time: 2, speaker: "Me", text: "c")]
        let mine = Set(try XCTUnwrap(page(written(.init(), .final, said), yourName: "Lucía")).lines.filter(\.isMine).map(\.said.speaker))
        XCTAssertEqual(mine, Set(["Lucía", "Me"] + NoteWords.shippedLanguages.map { NoteWords(language: $0).me }).intersection(said.map(\.speaker)))
    }

    /// The line that began last, and every line that began in its second; whatever their order.
    func testWhichLineIsBeingSaid() throws {
        let note = try XCTUnwrap(page(written(.init(), .final, lines)))
        XCTAssertEqual([0, 244.9, 245, 251.99, 252, 3844, 3845, 9999].map { note.said(at: $0) }, [nil, nil, 245, 245, 252, 252, 3845, 3845])
        let mixed = try XCTUnwrap(page(written(.init(), .final, lines.reversed())))
        XCTAssertEqual([244, 250, 300, 4000].map { mixed.said(at: $0) }, [nil, 245, 252, 3845])
        XCTAssertNil(try XCTUnwrap(page(written())).said(at: 5))
    }

    func testTheTranscriptForTheClipboard() throws {
        XCTAssertEqual(try page(written(.init(), .final, Array(lines.prefix(2))))?.transcript,
                       "[00:04:05] Speaker 1: ¿Adónde fuiste?\n> Куди ти їздила?\n[00:04:12] Me: До Валенсії.")
    }

    func testTimes() throws {
        XCTAssertEqual([-1, 0, 59.9, 252, 3599, 3600, 7504.6].map(playedTime), ["00:00", "00:00", "00:59", "04:12", "59:59", "1:00:00", "2:05:04"])
        XCTAssertEqual(CallSpeed.allCases.map(\.title), ["1×", "1.5×", "2×"])
        XCTAssertEqual(CallSpeed.allCases.map(\.next), [.faster, .double, .normal])
        let call = try XCTUnwrap(page(written())).call, english = Locale(identifier: "en_US")
        func when(_ now: String) -> String? { NoteDate(text: now).map { call.when(now: $0.date, calendar: calendar, locale: english) } }
        XCTAssertEqual(when("2026-11-25T20:00:00+02:00"), "Today, 14:02 · 11 min")
        XCTAssertEqual(when("2026-11-26T20:00:00+02:00"), "Yesterday, 14:02 · 11 min")
        XCTAssertEqual(when("2026-12-17T20:00:00+02:00"), "November 25, 2026, 14:02 · 11 min")
    }

    /// A text of any length is drawn to a length that can be drawn, and kept whole for the clipboard.
    func testATextWithoutEnd() throws {
        let long = String(repeating: "слово ", count: 100_000)
        let note = try XCTUnwrap(page(written(.init(), .final, [NoteLine(time: 0, speaker: "Me", text: long, translation: "short"),
                                                               NoteLine(time: 1, speaker: "Me", text: "short", translation: long),
                                                               NoteLine(time: 2, speaker: "Me", text: String(repeating: "a", count: 4000))],
                                              summary: long + "\n\nshort")))
        XCTAssertEqual(note.lines.map(\.isCut), [true, true, false])
        XCTAssertEqual(note.lines[0].text.count, 4001)
        XCTAssertEqual(note.lines[0].text.last, "…")
        XCTAssertEqual(note.lines[1].translation?.count, 4001)
        XCTAssertLessThan(note.lines[0].spoken.count, 4100)
        XCTAssertGreaterThan(note.transcript.count, 1_000_000)
        XCTAssertEqual(note.summary.map(\.isCut), [true, false])
        XCTAssertEqual(note.summary[0].text.characters.count, 4001)
    }

    /// A hand can leave a name blank.
    func testALineWithNoName() throws {
        let text = try written(.init(), .final, lines).replacingOccurrences(of: "**Me:**", with: "** :**")
        let line = try XCTUnwrap(page(text)?.lines[1])
        XCTAssertNil(line.speaker)
        XCTAssertFalse(line.isMine)
        XCTAssertEqual(line.spoken, "4 minutes, 12 seconds, До Валенсії.")
    }

    /// Two thousand lines, what two hours of talk come to. The bound is for a busy machine.
    func testALongNote() throws {
        let many = (0..<2000).map { NoteLine(time: $0 * 3, speaker: $0 % 2 == 0 ? "Me" : "Them", text: String(repeating: "Так, у п'ятницю. ", count: 6)) }
        let text = try written(.init(), .final, many)
        let start = Date(), note = try XCTUnwrap(page(text))
        print("a note of 2,000 lines read in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        XCTAssertEqual(note.lines.count, 2000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }
}

// MARK: - A folder with a call in it

/// A notes folder under a temporary one, as the app leaves it.
private final class Folder: Sendable {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("CallPageTests-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
    var notes: URL { root.appendingPathComponent("Notes", isDirectory: true) }
    var support: URL { root.appendingPathComponent("Support", isDirectory: true) }

    init() throws { try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true) }
    deinit { remove() }
    /// For a test case that keeps one, since XCTest keeps the test case.
    func remove() { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func put(_ text: String, _ path: String) throws -> URL { try put(Data(text.utf8), path) }

    @discardableResult
    func put(_ data: Data, _ path: String) throws -> URL {
        let url = notes.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    /// A recording made by the real encoder, with a sample of each track from its place in it.
    @discardableResult
    func record(_ path: String, seconds: Double, _ sample: @Sendable (_ track: CallTrack, _ time: Double) -> Double) async throws -> URL {
        let count = Int(seconds * 16_000), url = notes.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var files: [URL] = []
        for track in [CallTrack.microphone, .call] {
            let samples = (0..<count).map { Int16(sample(track, Double($0) / 16_000) * 32_000) }
            files.append(root.appendingPathComponent("\(track).pcm"))
            try samples.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: files.last!)
        }
        try await AACCallEncoder().encode(CallTracks(microphone: files[0], call: files[1], samples: count), to: url)
        return url
    }
}

private func tone(_ hertz: Double, _ time: Double, _ level: Double = 0.4) -> Double { sin(2 * .pi * hertz * time) * level }

// MARK: - Where the recording is (CallPageDisk, CallRecording)

final class CallPageDiskTests: XCTestCase {

    func testALinkLeadsFromItsNote() {
        let note = URL(fileURLWithPath: "/Notes/2026/11/a.md")
        func places(_ link: String) -> [String] { CallRecording.places(of: link, from: note).map(\.path) }
        XCTAssertEqual(places("[[a.m4a]]"), ["/Notes/2026/11/a.m4a", "/Notes/2026/11/attachments/a.m4a"])
        XCTAssertEqual(places("[[sound/a.m4a|the call]]"), ["/Notes/2026/11/sound/a.m4a", "/Notes/2026/11/attachments/a.m4a"])
        XCTAssertEqual(places("attachments/a b.m4a"), ["/Notes/2026/11/attachments/a b.m4a"])
        XCTAssertEqual(places("../a.m4a"), ["/Notes/2026/a.m4a"])
        // Every style writes one that leads back, wherever the recording is kept.
        for (style, audio) in [NoteStyle.obsidian, .markdown, .plain].flatMap({ style in [NoteAudio.besideNote, .attachmentsFolder].map { (style, $0) } }) {
            let to = NotePlaces(started: began, app: "Zoom", title: "It's (one)", choices: NoteChoices(style: style, audio: audio)) { _ in false }
            let root = URL(fileURLWithPath: "/Notes"), link = to.audioLink(style: style)!.frontMatter
            XCTAssertTrue(CallRecording.places(of: link, from: root.appendingPathComponent(to.note)).map(\.path).contains("/Notes/" + to.audio!))
        }
    }

    func testEveryStateOfANoteAndItsRecording() async throws {
        let folder = try Folder(), id = UUID(), disk = CallPageDisk()
        func read(_ text: String, _ disk: CallPageDisk) throws -> CallPageDisk.Answer {
            disk.read(id, at: try folder.put(text, "2026/11/a.md"), in: folder.notes, isWaiting: false, yourName: "")
        }
        func recording(_ text: String, _ disk: CallPageDisk) throws -> CallRecording? {
            if case .note(_, let recording) = try read(text, disk) { recording } else { nil }
        }
        let note = try written(id, audio: "[[a.m4a]]")
        XCTAssertEqual(try recording(written(id), disk), .notKept)
        for status in [NoteStatus.live, .recording] { XCTAssertEqual(try recording(written(id, status), disk), .notYet) }
        XCTAssertEqual(try recording(note, disk), .missing)
        let sound = try await folder.record("2026/11/attachments/a.m4a", seconds: 2.5) { _, time in tone(300, time) }
        guard case .there(let file)? = try recording(note, disk) else { return XCTFail("it is there") }
        XCTAssertEqual(file.url.path, sound.path)
        XCTAssertEqual(file.length, 2.5)
        XCTAssertEqual(try recording(note, disk), .there(file), "unchanged, it is the same recording")
        try folder.put("no sound", "2026/11/attachments/a.m4a")
        XCTAssertEqual(try recording(note, disk), .unplayable)

        // In a cloud: told by the file or by its folder, and neither is opened.
        func cloud(_ name: String) -> CallPageDisk {
            var inode = stat()
            XCTAssertEqual(stat(folder.notes.appendingPathComponent(name).path, &inode), 0)
            return CallPageDisk(isInCloud: { [number = inode.st_ino] in $0.st_ino == number })
        }
        for name in ["2026/11/attachments/a.m4a", "2026/11/attachments"] {
            XCTAssertEqual(try recording(note, cloud(name)), .notDownloaded(URL(fileURLWithPath: sound.path)))
        }
        XCTAssertEqual(try read(note, cloud("2026/11/a.md")), .notDownloaded)

        XCTAssertEqual(try read("# Shopping\n", disk), .gone)
        XCTAssertEqual(try read(written(), disk), .gone, "another call's")
        let url = folder.notes.appendingPathComponent("2026/11/a.md")
        try Data([0xFF, 0xFE, 0xFF]).write(to: url)
        XCTAssertEqual(disk.read(id, at: url, in: folder.notes, isWaiting: false, yourName: ""), .unreadable)
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(disk.read(id, at: url, in: folder.notes, isWaiting: false, yourName: ""), .gone)
    }
}

/// What a note says of its recording is taken inside the notes folder alone, and where the vault
/// around it keeps its attachments: anybody may have written the note.
final class CallRecordingPlaceTests: XCTestCase {
    private var folder: Folder!
    private let id = UUID()
    private var vault: URL { folder.root.appendingPathComponent("Vault") }
    private var calls: URL { vault.appendingPathComponent("Calls") }

    override func setUp() async throws {
        folder = try Folder()
        try FileManager.default.createDirectory(at: calls.appendingPathComponent("2026"), withIntermediateDirectories: true)
        try await folder.record("sound.m4a", seconds: 0.5) { _, time in tone(300, time) }
    }

    override func tearDown() { folder.remove() }

    /// Puts a recording at a path under the temporary folder.
    @discardableResult
    private func sound(_ path: String) throws -> URL {
        let url = folder.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: folder.notes.appendingPathComponent("sound.m4a"), to: url)
        return url
    }

    private func link(_ path: String, to destination: URL) throws {
        try FileManager.default.createSymbolicLink(at: folder.root.appendingPathComponent(path), withDestinationURL: destination)
    }

    /// Where the recording of a note in Vault/Calls/2026 is found, under the temporary folder.
    private func found(_ link: String, in root: URL? = nil, isWaiting: Bool = false, disk: CallPageDisk = CallPageDisk()) throws -> String? {
        let root = root ?? calls, note = root.appendingPathComponent("2026/a.md")
        try Data(written(id, audio: link).utf8).write(to: note)
        guard case .note(_, let recording) = disk.read(id, at: note, in: root, isWaiting: isWaiting, yourName: "") else { return "no note" }
        return switch recording {
        case .there(let file): String(file.url.path.dropFirst(folder.root.path.count + 1))
        case .missing: nil
        default: "\(recording)"
        }
    }

    func testAPathThatLeadsOut() throws {
        let outside = try sound("Elsewhere/out.m4a")
        for leadsOut in [outside.path, "[[\(outside.path)]]", "../../../Elsewhere/out.m4a", "[[../../../Elsewhere/out.m4a]]"] { XCTAssertNil(try found(leadsOut), leadsOut) }
        try sound("Vault/Calls/2026/in.m4a")
        XCTAssertEqual(try found("[[in.m4a]]"), "Vault/Calls/2026/in.m4a")
        XCTAssertEqual(try found("../2026/in.m4a"), "Vault/Calls/2026/in.m4a")
        XCTAssertEqual(try found(calls.path + "/2026/in.m4a"), "Vault/Calls/2026/in.m4a", "a whole path that stays inside")
        // A folder whose name only begins alike is another one.
        try sound("Vault/Calls too/out.m4a")
        XCTAssertNil(try found("../../Calls too/out.m4a"))
    }

    /// Links are followed and judged by where they lead.
    func testALinkOnTheDisk() throws {
        let outside = try sound("Elsewhere/out.m4a"), inside = try sound("Vault/Calls/kept/in.m4a")
        try link("Vault/Calls/2026/out.m4a", to: outside)
        try link("Vault/Calls/2026/attachments", to: outside.deletingLastPathComponent())
        try link("Vault/Calls/2026/in.m4a", to: inside)
        XCTAssertNil(try found("out.m4a"))
        XCTAssertNil(try found("[[out.m4a]]"))
        XCTAssertEqual(try found("in.m4a"), "Vault/Calls/2026/in.m4a")
        // The notes folder the user chose may be one.
        try link("Chosen", to: calls)
        XCTAssertEqual(try found("in.m4a", in: folder.root.appendingPathComponent("Chosen")), "Chosen/2026/in.m4a")
        // Nor is one that leads out said to be in a cloud, where a click would fetch it.
        XCTAssertNil(try found("out.m4a", disk: CallPageDisk(isInCloud: { $0.st_size > 10_000 && $0.st_mode & S_IFMT == S_IFREG })))
        var elsewhere = stat()
        XCTAssertEqual(stat(outside.deletingLastPathComponent().path, &elsewhere), 0)
        XCTAssertNil(try found("[[out.m4a]]", disk: CallPageDisk(isInCloud: { [number = elsewhere.st_ino] in $0.st_ino == number })))
    }

    private func settings(_ path: String?) throws {
        let url = vault.appendingPathComponent(".obsidian")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data((path.map { "{\"attachmentFolderPath\": \"\($0)\"}" } ?? "{}").utf8).write(to: url.appendingPathComponent("app.json"))
    }

    func testTheVaultsOwnAttachments() throws {
        try sound("Vault/Files/set.m4a")
        try sound("Vault/top.m4a")
        try sound("Vault/Calls/2026/sounds/beside.m4a")
        try sound("Vault/Private/other.m4a")
        XCTAssertNil(try found("[[set.m4a]]"), "no vault, no attachments of its own")
        for (path, name, place) in [("Files", "set.m4a", "Vault/Files/set.m4a"), ("/", "top.m4a", "Vault/top.m4a"), ("./sounds", "beside.m4a", "Vault/Calls/2026/sounds/beside.m4a"),
                                    (nil, "top.m4a", "Vault/top.m4a")] as [(String?, String, String)] {
            try settings(path)
            XCTAssertEqual(try found("[[\(name)]]"), place)
            for other in ["[[other.m4a]]", "[[Private/other.m4a]]", "[[../Elsewhere/out.m4a]]", "Files/set.m4a"] { XCTAssertNil(try found(other), other) }
        }
        try settings("Files")
        XCTAssertEqual(try found("[[Files/set.m4a]]"), "Vault/Files/set.m4a", "as Obsidian writes a name that is there twice")
        XCTAssertNil(try found("[[top.m4a]]"))
        // A shared vault's setting may be anybody's, and leads nowhere out of the vault.
        try sound("Elsewhere/out.m4a")
        try FileManager.default.createSymbolicLink(at: vault.appendingPathComponent("Linked"), withDestinationURL: vault.deletingLastPathComponent().appendingPathComponent("Elsewhere"))
        for out in ["../Elsewhere", "/../Elsewhere", "./../../../Elsewhere", "Files/../../Elsewhere", "Linked"] {
            try settings(out)
            XCTAssertNil(try found("[[out.m4a]]"), out)
        }
        try settings("Files")
        // A note that waits on this Mac is in no vault of the user's.
        XCTAssertNil(try found("[[set.m4a]]", isWaiting: true))
        try Data("no JSON".utf8).write(to: vault.appendingPathComponent(".obsidian/app.json"))
        XCTAssertEqual(try found("[[top.m4a]]"), "Vault/top.m4a")
    }

    /// One character may have any number of code points, and what is drawn of it has not.
    func testATextIsDrawnToALimit() {
        XCTAssertEqual(drawn("word").0, "word")
        let exactly = String(repeating: "ї", count: 4000)
        XCTAssertFalse(drawn(exactly).isCut)
        XCTAssertEqual(drawn(exactly + "а").0, exactly + "…")
        XCTAssertTrue(drawn(exactly + "а").isCut)
        for marks in [10, 100_000] {
            let (text, isCut) = drawn(String(repeating: "е" + String(repeating: "\u{301}", count: marks), count: 4000 / marks + 2000))
            XCTAssertTrue(isCut)
            XCTAssertLessThanOrEqual(text.unicodeScalars.count, 8001)
        }
    }

    /// A file that is no note by its size is not read.
    func testAFileTooLargeForANote() throws {
        let note = calls.appendingPathComponent("2026/a.md")
        try Data(written(id).utf8).write(to: note)
        let file = try FileHandle(forWritingTo: note)
        try file.truncate(atOffset: 17 << 20)
        try file.close()
        XCTAssertEqual(CallPageDisk().read(id, at: note, in: calls, isWaiting: false, yourName: ""), .unreadable)
    }
}

// MARK: - The waveform (CallWaveform.swift)

final class CallWaveformTests: XCTestCase {

    func testBars() {
        let wave = CallWaveform(microphone: [0, 20_000, 5_000, 5_000], call: [500, 500, 500, 500])
        XCTAssertEqual(wave.bars(2), [.init(microphone: 1, call: 0.5), .init(microphone: 0.5, call: 0.5)], "the mean; and noise is not drawn as speech")
        XCTAssertEqual(wave.bars(4).map(\.microphone), [0, 1, 0.25, 0.25])
        XCTAssertEqual(wave.bars(8).map(\.microphone), [0, 0, 1, 1, 0.25, 0.25, 0.25, 0.25], "more bars than there are pieces")
        XCTAssertEqual(wave.bars(3).count, 3)
        XCTAssertEqual(wave.bars(0), [])
        XCTAssertEqual(CallWaveform(microphone: [], call: []).bars(5), [])
        XCTAssertEqual(CallWaveform(microphone: [20_000], call: []).bars(2).map(\.call), [0, 0], "a file with one channel")
    }

    /// However the samples come, a tenth of a second keeps its loudest, below zero too.
    func testSamplesThatComeInPieces() {
        let samples = (0..<4000).map { Int16($0 == 100 ? Int(Int16.min) : $0 == 2000 ? 500 : 3) }
        for pieces in [[4000], [700, 900, 1, 2399], [1601, 1598, 801]] {
            var peaks = CallWaveform.Peaks(), at = 0
            for length in pieces {
                samples[at..<(at + length)].withUnsafeBufferPointer { peaks.take($0) }
                at += length
            }
            XCTAssertEqual(peaks.whole, [32_768, 500, 3], "\(pieces)")
        }
    }

    /// Each track is in its own place and at its own times, the last short piece included.
    func testARecordingIsReadToItsEnd() async throws {
        let folder = try Folder()
        let url = try await folder.record("a.m4a", seconds: 12.05) { track, time in
            track == .microphone ? (time < 3 ? tone(300, time) : 0) : (time >= 6 ? tone(500, time, 0.2) : 0)
        }
        let read = try await CallWaveform.read(url), wave = try XCTUnwrap(read)
        XCTAssertEqual([wave.microphone.count, wave.call.count], [121, 121])
        let bars = wave.bars(12)
        XCTAssertEqual(bars.map { $0.microphone > 0.5 }, (0..<12).map { $0 < 3 })
        XCTAssertEqual(bars.map { $0.call > 0.5 }, (0..<12).map { $0 >= 6 })
        XCTAssertEqual(Double(wave.microphone[10]), 12_800, accuracy: 1_500)

        let task = Task { try await CallWaveform.read(url) }
        task.cancel()
        let cancelled = try await task.value
        XCTAssertNil(cancelled)
        do {
            _ = try await CallWaveform.read(folder.notes.appendingPathComponent("gone.m4a"))
            XCTFail("read")
        } catch {}
    }
}

// MARK: - The player, its sound rendered into memory (CallPlayer.swift)

@MainActor
final class CallPlayerTests: XCTestCase {
    private var folder: Folder!
    private var player: CallPlayer!
    private let device = Device()

    /// Which device the Mac would have.
    private final class Device: @unchecked Sendable {
        private let lock = NSLock()
        private var number: AudioDeviceID = 1
        var id: AudioDeviceID { get { lock.withLock { number } } set { lock.withLock { number = newValue } } }
    }

    override func setUp() async throws {
        folder = try Folder()
        player = CallPlayer(output: .memory(device: { [device] in device.id }))
    }

    override func tearDown() async throws { folder.remove() }

    /// The microphone hums at 300 Hz and the call at 700.
    private func load(seconds: Double = 6) async throws {
        let url = try await folder.record("a.m4a", seconds: seconds) { track, time in tone(track == .microphone ? 300 : 700, time) }
        player.load(CallRecording.File(url: url, length: seconds, size: 0, changed: 0))
    }

    /// Plays on for so long, and gives what was heard in each ear.
    private func heard(_ seconds: Double) async throws -> [[Float]] {
        let sound = try XCTUnwrap(player.sound), buffer = AVAudioPCMBuffer(pcmFormat: CallSound.memoryFormat, frameCapacity: 4096)!
        var ears: [[Float]] = [[], []]
        while Double(ears[0].count) < seconds * 48_000 {
            let status = try sound.withEngine { engine -> AVAudioEngineManualRenderingStatus in
                let status = try engine.renderOffline(4096, to: buffer)
                sound.look()
                return status
            }
            guard status == .success else { break }
            for ear in 0..<2 { ears[ear] += UnsafeBufferPointer(start: buffer.floatChannelData![ear], count: Int(buffer.frameLength)) }
        }
        // What it said of the time meanwhile comes on this thread.
        for _ in 0..<20 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(5))
        return ears
    }

    /// How much of a tone is in the sound, over pieces of 50 ms: a change of speed keeps a tone and
    /// not its phase.
    private func level(_ hertz: Double, in sound: ArraySlice<Float>) -> Double {
        let piece = 2400, sound = Array(sound), pieces = sound.count / piece
        return (0..<pieces).map { number in
            var (sine, cosine) = (0.0, 0.0)
            for index in 0..<piece {
                let turn = 2 * Double.pi * hertz * Double(index) / 48_000, sample = Double(sound[number * piece + index])
                (sine, cosine) = (sine + sample * sin(turn), cosine + sample * cos(turn))
            }
            return 2 * (sine * sine + cosine * cosine).squareRoot() / Double(piece)
        }.reduce(0, +) / Double(pieces)
    }

    /// Both sides in both ears, at their own pitch whatever the speed.
    func testBothSidesAreHeardInBothEarsAtEverySpeed() async throws {
        try await load()
        for speed in CallSpeed.allCases {
            player.speed = speed
            player.seek(to: 0)
            player.play()
            let ears = try await heard(2)
            XCTAssertEqual(ears[0], ears[1], "the same in both")
            for hertz in [300.0, 700] { XCTAssertEqual(level(hertz, in: ears[0][48_000...]), 0.4 * 0.95, accuracy: 0.06, "as loud as in the file: \(hertz) at \(speed)") }
            for other in [150.0, 450, 600, 1050, 1400] { XCTAssertLessThan(level(other, in: ears[0][48_000...]), 0.05, "\(other) at \(speed)") }
            XCTAssertEqual(player.time, 2 * speed.rawValue, accuracy: 0.3)
            player.pause()
        }
    }

    /// The microphone hears the call: both sides are the same sound, as loud as there is room for.
    func testTheTwoSidesTogetherAreNotTooLoud() async throws {
        let url = try await folder.record("a.m4a", seconds: 4) { _, time in tone(300, time, 0.5) + tone(1130, time, 0.49) }
        player.load(CallRecording.File(url: url, length: 4, size: 0, changed: 0))
        for speed in CallSpeed.allCases {
            player.speed = speed
            player.seek(to: 0)
            player.play()
            let loudest = try await heard(1.8)[0].map(abs).max() ?? 0
            XCTAssertLessThanOrEqual(loudest, 1, "at \(speed)")
            XCTAssertGreaterThan(loudest, 0.7, "at \(speed)")
            player.pause()
        }
    }

    /// A press that was called off while the queue waited for a device opens none when it comes to it.
    func testAPlayThatWasCalledOff() async throws {
        let opened = OSAllocatedUnfairLock(initialState: 0), answers = DispatchSemaphore(value: 0), isAsked = expectation(description: "the device is asked")
        player = CallPlayer(output: .memory(device: {
            if opened.withLock({ $0 += 1; return $0 }) == 1 {
                isAsked.fulfill()
                answers.wait()
            }
            return 1
        }))
        try await load()
        player.play()
        await fulfillment(of: [isAsked], timeout: 60)
        player.pause()
        player.play()
        player.pause()
        let sound = try XCTUnwrap(player.sound)
        answers.signal()
        XCTAssertNil(sound.withEngine { $0 }, "nothing plays once the queue has caught up")
        XCTAssertEqual(opened.withLock { $0 }, 1)
        player.play()
        XCTAssertNotNil(sound.withEngine { $0 })
        XCTAssertEqual(opened.withLock { $0 }, 2)
    }

    /// It says that it plays once it does, and a device that never starts, or stops in the middle, is
    /// given up; the next play has another sound, since this one's queue may be held for good.
    func testADeviceThatDoesNotStart() async throws {
        player = CallPlayer(output: .memory(device: { 1 }), patience: 0.2)
        try await load()
        func until(_ state: CallPlayer.State) async throws {
            for _ in 0..<2000 where player.state != state { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(player.state, state)
        }
        player.seek(to: 2)
        player.play()
        XCTAssertEqual(player.state, .starting)
        let first = player.sound
        try await until(.paused)
        XCTAssertTrue(player.failed)
        XCTAssertEqual(player.time, 2)
        player.play()
        XCTAssertFalse(player.failed)
        XCTAssertFalse(first === player.sound)
        _ = try await heard(1)
        XCTAssertEqual(player.state, .playing)
        // The same moment again is no news.
        for _ in 0..<40 where player.state == .playing {
            player.sound?.withEngine { [sound = player.sound] _ in sound?.look() }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(player.state, .paused, "given up while it went on saying the same")
        XCTAssertTrue(player.failed)
        XCTAssertEqual(player.time, 3, accuracy: 0.2)
        // Called off while it starts, it has not failed.
        player.play()
        player.pause()
        XCTAssertEqual(player.state, .paused)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(player.failed)
    }

    func testPauseSeekAndTheEnd() async throws {
        try await load()
        XCTAssertEqual(player.length, 6)
        player.play()
        XCTAssertEqual(player.state, .starting)
        _ = try await heard(1)
        XCTAssertEqual(player.state, .playing)
        player.pause()
        let paused = player.time
        XCTAssertEqual(paused, 1, accuracy: 0.2)
        let silence = try await heard(1)
        XCTAssertEqual(silence, [[], []], "nothing is left running")
        XCTAssertEqual(player.time, paused)

        player.seek(to: 5)
        XCTAssertEqual(player.time, 5)
        XCTAssertEqual(player.state, .paused, "a move starts nothing")
        player.play()
        player.seek(to: 3)
        _ = try await heard(1)
        XCTAssertEqual(player.time, 4, accuracy: 0.2)
        // What it said of itself before it was moved comes after that, and is old.
        let sound = try XCTUnwrap(player.sound)
        sound.withEngine { _ in sound.look() }
        player.seek(to: 2)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(player.time, 2)
        player.seek(to: 4)
        let rest = try await heard(5)
        XCTAssertLessThan(rest[0].count, 48_000 * 5 / 2, "it ended by itself")
        XCTAssertEqual(player.time, 6)
        XCTAssertEqual(player.state, .paused)
        player.play()
        _ = try await heard(0.5)
        XCTAssertEqual(player.time, 0.5, accuracy: 0.2, "from the end it begins anew")

        for (asked, moved) in [(-3.0, 0.0), (99, 6)] {
            player.seek(to: asked)
            XCTAssertEqual(player.time, moved)
        }
        player.unload()
        XCTAssertEqual([player.time, player.length], [0, 0])
        player.play()
        XCTAssertEqual(player.state, .paused, "there is nothing to play")
    }

    /// Headphones that went leave the recording where it was; ones that only changed their format,
    /// as Bluetooth ones do when they are first played on, do not stop it.
    func testTheOutputDeviceGoes() async throws {
        try await load()
        player.play()
        _ = try await heard(1)
        func change(_ meanwhile: () -> Void = {}) async throws {
            let sound = try XCTUnwrap(player.sound), engine = sound.withEngine { engine -> AVAudioEngine in
                engine.stop()
                return engine
            }
            meanwhile()
            sound.withEngine { _ in NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine) }
            _ = try await heard(0.5)
        }
        try await change()
        XCTAssertEqual(player.state, .playing)
        XCTAssertEqual(player.time, 1.5, accuracy: 0.3, "it goes on from where it was")
        try await change { player.seek(to: 1) }
        XCTAssertEqual(player.time, 1.5, accuracy: 0.3, "moved before the notice of it had come")
        device.id = 2
        try await change()
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.time, 1.5, accuracy: 0.3)
        player.play()
        _ = try await heard(0.5)
        XCTAssertEqual(player.time, 2, accuracy: 0.3)
        for _ in 0..<4 { try await change() }
        XCTAssertEqual(player.state, .paused, "a device that does nothing but change is not played on for ever")
    }

    func testAFileThatIsGone() async throws {
        player.load(CallRecording.File(url: folder.notes.appendingPathComponent("gone.m4a"), length: 6, size: 0, changed: 0))
        player.play()
        _ = try await heard(1)
        XCTAssertTrue(player.failed)
        XCTAssertEqual(player.state, .paused)
        try await load()
        XCTAssertFalse(player.failed)
    }
}

// MARK: - The page of one call (CallPageModel.swift)

@MainActor
final class CallPageModelTests: XCTestCase {
    private var folder: Folder!
    private var notetaker: Notetaker!
    private var list: NotetakerPageModel!
    private var page: CallPageModel!
    private let cloud = Cloud()

    /// A cloud that keeps one file, and a folder that hangs.
    private final class Cloud: @unchecked Sendable {
        private let lock = NSCondition()
        private var kept: ino_t?, hangs = false, fails = false, asked = 0

        var count: Int { lock.withLock { asked } }
        func keep(_ url: URL?, fails: Bool = false) {
            var info = stat()
            let number = url.flatMap { stat($0.path, &info) == 0 ? info.st_ino : nil }
            lock.withLock { (kept, self.fails) = (number, fails) }
        }
        func hang(_ hangs: Bool) { lock.withLock { self.hangs = hangs; lock.broadcast() } }
        var disk: CallPageDisk {
            CallPageDisk(isInCloud: { [self] info in
                lock.lock()
                defer { lock.unlock() }
                asked += 1
                while hangs { lock.wait() }
                return info.st_ino == kept
            }, fetch: { [self] _ in
                if lock.withLock({ fails }) { throw POSIXError(.ENETDOWN) }
                keep(nil)
            })
        }
    }

    private struct Quiet: CallAudioSource {
        func start(_ deliver: @escaping @Sendable (CallAudioBuffer) -> Void) throws {}
        func stop() {}
    }

    override func setUp() async throws { try make() }

    override func tearDown() async throws {
        cloud.hang(false)
        folder.remove()
    }

    private func make(patience: TimeInterval = 30) throws {
        folder?.remove()
        folder = try Folder()
        notetaker = Notetaker(support: folder.support, encoder: AACCallEncoder())
        list = NotetakerPageModel(notetaker, folder: { [folder = folder!] in folder.notes })
        page = CallPageModel(list, folder: { [folder = folder!] in folder.notes }, yourName: { "" },
                             player: CallPlayer(output: .memory(device: { 1 })), disk: cloud.disk, patience: patience)
    }

    private func until(_ what: String, _ isSo: () -> Bool, line: UInt = #line) async throws {
        let end = Date(timeIntervalSinceNow: 60)
        while !isSo() {
            guard Date() < end else { return XCTFail("never: \(what)", line: line) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private func listed() async throws -> [ListedCall] {
        list.isOpen = true
        list.read()
        try await until("listed") { list.listing?.answer == .whole && !list.isReading }
        return list.listing!.calls
    }

    private func openNote() async throws {
        page.open(try await listed()[0])
        try await until("read") { page.page?.body != .reading }
    }

    private var recording: CallRecording? { if case .note(_, let recording)? = page.page?.body { recording } else { nil } }
    private var said: [NoteLine]? { if case .note(let note, _)? = page.page?.body { note.lines.map(\.said) } else { nil } }

    func testACallIsOpenedPlayedAndLeft() async throws {
        let id = UUID()
        let url = try folder.put(written(id, .final, [0, 1, 2].map { NoteLine(time: $0, speaker: "Me", text: "Line \($0).") }, audio: "[[a.m4a]]"), "a.md")
        try await folder.record("a.m4a", seconds: 3) { _, time in tone(300, time) }
        let call = try await listed()[0]
        page.open(call)
        XCTAssertEqual([page.page?.name, page.page?.state.title], ["Spanish lesson", "Final"], "from the row, before anything is read")
        XCTAssertEqual(page.page?.body, .reading)
        try await until("drawn") { page.waveform != nil }
        XCTAssertEqual(page.player.length, 3)
        XCTAssertNil(page.said, "not played yet")
        page.move(to: 2.5)
        XCTAssertEqual(page.said, 2)
        XCTAssertEqual(page.player.state, .paused)
        page.scrolled(isSaidInView: false)
        XCTAssertFalse(page.isFollowing)
        guard case .note(let note, _)? = page.page?.body else { return XCTFail("a note") }
        page.play(from: note.lines[1])
        XCTAssertEqual(page.said, 1)
        XCTAssertTrue(page.isFollowing)
        XCTAssertEqual(page.player.state, .starting)

        // Edited elsewhere: read again it is the new text, and the recording goes on as it was.
        try folder.put(written(id, .final, [NoteLine(time: 0, speaker: "Me", text: "Changed.")], audio: "[[a.m4a]]"), "a.md")
        let drawn = page.waveform
        page.read()
        try await until("read again") { said?.count == 1 }
        XCTAssertEqual(page.said, 0)
        XCTAssertEqual(page.player.state, .starting, "it goes on")
        XCTAssertEqual(page.waveform, drawn)

        // The app listens: nothing is played, and nothing starts again by itself.
        page.isHeldBack = true
        XCTAssertEqual(page.player.state, .paused)
        XCTAssertFalse(page.canPress)
        page.press()
        page.play(from: note.lines[2])
        XCTAssertEqual(page.player.state, .paused)
        XCTAssertEqual(page.player.time, 2, "a move is no sound")
        page.isHeldBack = false
        XCTAssertEqual(page.player.state, .paused)
        XCTAssertTrue(page.canPress)
        page.press()
        XCTAssertEqual(page.player.state, .starting)

        // Thrown away: what was read stays, and it is said.
        try FileManager.default.removeItem(at: url)
        page.read()
        try await until("gone") { page.page?.notice == .gone }
        XCTAssertEqual(said?.count, 1)
        XCTAssertNil(page.note, "there is none to open")
        page.close()
        XCTAssertNil(page.page)
        XCTAssertNil(page.waveform)
        XCTAssertEqual(page.player.state, .paused)
        XCTAssertEqual(page.player.length, 0)
    }

    /// A note renamed, or moved, while it is open is found by its call, in a list that still has
    /// where it was too; one that is nowhere is gone.
    func testANoteThatMoves() async throws {
        let id = UUID(), files = FileManager.default
        let first = try folder.put(written(id, .final, lines), "a.md")
        try await openNote()
        let second = folder.notes.appendingPathComponent("2026/renamed.md")
        try files.createDirectory(at: second.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: first, to: second)
        page.read()
        _ = try await listed()
        try await until("found") { page.page?.notice == nil && page.page?.note?.path == second.path }
        try files.copyItem(at: second, to: first)
        let copies = try await listed().map(\.note)
        page.open(list.listing!.calls[0])
        try await until("read") { said == lines }
        try files.removeItem(at: copies[0])
        page.read()
        try await until("the other copy") { page.page?.note == copies[1] && page.page?.notice == nil }
        try files.removeItem(at: copies[1])
        page.read()
        try await until("gone") { page.page?.notice == .gone }
        let asked = cloud.count
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(cloud.count, asked, "and it is not asked for again and again")
    }

    /// A folder that does not answer is given up, and read by itself once it has. Meanwhile it costs
    /// a call nothing.
    func testAFolderThatDoesNotAnswer() async throws {
        try make(patience: 0.05)
        try folder.put(written(.init(), .final, lines), "a.md")
        let call = try await listed()[0]
        cloud.hang(true)
        page.open(call)
        try await until("given up") { page.page?.body == .trouble(.silent) }
        let answered = await Notetaker.answer(of: folder.notes, within: 30) { true }
        XCTAssertEqual(answered, true)
        // Whoever waits for it can stop waiting, as the page does once it is closed.
        let waiter = Task { [folder = folder!] in await Notetaker.listAnswered(by: folder.notes, to: .look) }
        try await Task.sleep(for: .milliseconds(20))
        waiter.cancel()
        await waiter.value
        let asked = cloud.count
        page.read()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(cloud.count, asked, "it is asked nothing more until it has answered")
        cloud.hang(false)
        try await until("read by itself") { said == lines }
        XCTAssertNil(page.page?.notice)
    }

    /// Nothing in a cloud is fetched without a click, and a click that fails says so.
    func testAFileInACloud() async throws {
        let url = try folder.put(written(audio: "[[a.m4a]]"), "a.md")
        let sound = try await folder.record("a.m4a", seconds: 1) { _, time in tone(300, time) }
        let call = try await listed()[0]
        cloud.keep(url, fails: true)
        page.open(call)
        try await until("in a cloud") { page.page?.body == .trouble(.notDownloaded) }
        page.fetch(url)
        XCTAssertTrue(page.fetching.contains(url))
        try await until("not fetched") { page.notFetched.contains(url) && page.fetching.isEmpty }
        cloud.keep(url)
        page.fetch(url)
        try await until("read") { recording != nil }
        cloud.keep(sound)
        page.read()
        try await until("the recording is in a cloud") { if case .notDownloaded? = recording { true } else { false } }
        XCTAssertEqual(page.player.length, 0)
        guard case .notDownloaded(let there)? = recording else { return }
        page.fetch(there)
        try await until("it can be played") { page.player.length == 1 }
    }

    /// From its first second to its note: the page has the call's state and time, and fills by
    /// itself once the call is saved.
    func testACallBeingRecorded() async throws {
        let session = try await notetaker.start(app: "Zoom", folder: folder.notes, choices: NoteChoices(style: .markdown), microphone: Quiet(), call: Quiet())
        list.took(session)
        page.open(list.callsInHand[0])
        XCTAssertEqual(page.page?.body, .atWork)
        XCTAssertEqual([page.page?.name, page.page?.state.title], ["Zoom", "Recording"])
        list.refresh(stopping: session)
        XCTAssertEqual(page.page?.state, .saving)
        page.read()
        XCTAssertEqual(page.page?.body, .atWork, "its note says nothing yet")
        await notetaker.stop()
        let outcome = await notetaker.outcome(of: session)
        list.saved(outcome)
        try await until("its note") { said == [] }
        XCTAssertEqual(page.page?.state, .final)
        XCTAssertEqual(page.page?.note, outcome.note)
        _ = try await listed()
        XCTAssertEqual(list.callsInHand, [])
        XCTAssertNil(page.page?.inHand, "its note says how it stands from now on")
        XCTAssertEqual([page.page?.name, page.page?.state.title], ["Zoom", "Final"])
    }

    /// One whose recording is owed and that has no note says so and is not read for ever.
    func testACallThatIsNotSaved() async throws {
        let session = try await notetaker.start(app: "Zoom", folder: nil, choices: NoteChoices(style: .markdown), microphone: Quiet(), call: Quiet())
        list.took(session)
        page.open(list.callsInHand[0])
        list.saved(CallOutcome(id: session.start.id, state: .unsaved(.diskFull)))
        XCTAssertEqual(page.page?.body, .atWork)
        XCTAssertEqual(page.page?.state, .unsaved)
        await notetaker.stop()
        _ = await notetaker.outcome(of: session)
    }
}
