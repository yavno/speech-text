// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import SpeechTextCore

private let notes = URL(fileURLWithPath: "/Notes", isDirectory: true)
private let kyiv = TimeZone(identifier: "Europe/Kyiv")!

private func calendar(_ zone: TimeZone = kyiv) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar
}

/// A note as the app writes one, with `text` for a transcript.
private func written(_ id: UUID = UUID(), _ status: NoteStatus = .final, app: String? = "Zoom", title: String? = nil,
                     started: String? = "2026-11-25T14:02:17+02:00", ended: String? = "2026-11-25T14:54:17+02:00",
                     participants: [String]? = nil, languages: [String]? = nil, text: String = "") throws -> String {
    try CallNote(id: id, status: status, app: app, title: title, started: started.flatMap(NoteDate.init(text:)),
                 ended: ended.flatMap(NoteDate.init(text:)), participants: participants, languages: languages,
                 sections: [.transcript: text])
        .written(over: nil, words: NoteWords(language: "en"), choices: NoteChoices(style: .obsidian))
}

private func listed(_ note: String, _ file: String = "/Notes/a.md", isWaiting: Bool = false) -> ListedCall? {
    ListedCall(head: note, of: URL(fileURLWithPath: file), isWaiting: isWaiting)
}

// MARK: - A row, the days, the page (CallList.swift)

final class CallListTests: XCTestCase {

    func testARowSaysWhatTheNoteSays() throws {
        let id = UUID()
        let call = try XCTUnwrap(listed(written(id, title: "Weekly sync", participants: ["Me", "[[Oksana]]", "Speaker 2"], languages: ["uk", "en"])))
        XCTAssertEqual(call.call, id)
        XCTAssertEqual(call.name, "Weekly sync")
        XCTAssertEqual(call.state, .final)
        XCTAssertEqual(call.details(calendar: calendar()), "14:02 · 52 min · Zoom · Me, Oksana, Speaker 2 · Ukrainian, English")
        // The time is this Mac's, wherever the call was held.
        XCTAssertEqual(call.details(calendar: calendar(TimeZone(identifier: "UTC")!)).prefix(5), "12:02")
    }

    /// Today's notes: no title, nobody named, no language.
    func testWhatANoteDoesNotSayIsLeftOut() throws {
        let call = try XCTUnwrap(listed(written()))
        XCTAssertEqual(call.name, "Zoom")
        XCTAssertEqual(call.details(calendar: calendar()), "14:02 · 52 min")
        let recording = try XCTUnwrap(listed(written(.init(), .recording, ended: nil)))
        XCTAssertEqual(recording.details(calendar: calendar()), "14:02")
        let bare = try XCTUnwrap(listed(written(app: nil, started: nil, ended: nil), "/Notes/Lesson with Lucía.md"))
        XCTAssertEqual(bare.name, "Lesson with Lucía")
        XCTAssertEqual(bare.details(), "")
    }

    func testHowLongACallLasted() throws {
        for (ended, length) in [("14:02:18", "1 s"), ("14:02:59", "42 s"), ("14:03:16", "59 s"), ("14:03:17", "1 min"), ("15:02:17", "1 h"),
                                ("16:07:20", "2 h 5 min")] {
            let call = try XCTUnwrap(listed(written(ended: "2026-11-25T\(ended)+02:00")))
            XCTAssertEqual(call.details(calendar: calendar()), "14:02 · \(length)")
        }
        // An end before the start is a hand's, and a length of nothing says nothing.
        for ended in ["2026-11-25T14:02:17+02:00", "2026-11-25T13:00:00+02:00", "yesterday"] {
            XCTAssertNil(try XCTUnwrap(listed(written(ended: ended))).lasted)
        }
        // The clocks going back in the middle of a call add no hour to it.
        let night = try XCTUnwrap(listed(written(started: "2026-10-25T03:30:00+03:00", ended: "2026-10-25T03:10:00+02:00")))
        XCTAssertEqual(night.lasted, 40 * 60)
    }

    /// What a hand types: nothing said as YAML says it, and a time with no zone, which is this Mac's.
    func testWhatAHandWrote() throws {
        func edited(_ lines: [String: String]) throws -> ListedCall {
            var note = try written(participants: ["Me"])
            for (key, value) in lines {
                note = note.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.hasPrefix(key + ":") ? "\(key): \(value)" : String($0) }.joined(separator: "\n")
                if !note.contains("\n\(key): ") { note = note.replacingOccurrences(of: "type: call\n", with: "type: call\n\(key): \(value)\n") }
            }
            return try XCTUnwrap(ListedCall(head: note, of: notes.appendingPathComponent("Lesson.md"), isWaiting: false, zone: kyiv))
        }
        for nothing in ["null", "~", ""] { XCTAssertEqual(try edited(["title": nothing]).name, "Zoom") }
        XCTAssertEqual(try edited(["title": "null", "app": "~"]).name, "Lesson")
        XCTAssertEqual(try edited(["title": "\"null\""]).name, "null", "quoted, it is the word")
        XCTAssertEqual(try edited(["participants": "[null, Oksana, ~, \"null\"]"]).people, ["Oksana", "null"])
        XCTAssertEqual(try edited(["participants": "\n  - ~\n  - 'null'\n  - Taras"]).people, ["null", "Taras"])
        XCTAssertEqual(try edited(["languages": "[no, uk]"]).languages, ["no", "uk"])

        for started in ["2026-11-25T14:02:17", "2026-11-25 14:02", "2026-11-25T14:02"] {
            XCTAssertEqual(try edited(["started": started]).details(calendar: calendar()), "14:02 · 52 min · Me")
        }
        // Winter's offset by the time, not by the hour it would be in UTC: 04:30 is after the change.
        XCTAssertEqual(try edited(["started": "2026-10-25 04:30"]).started, NoteDate(text: "2026-10-25T04:30:00+02:00")?.date)
        XCTAssertEqual(try edited(["started": "2026-10-25 02:30"]).started, NoteDate(text: "2026-10-25T02:30:00+03:00")?.date)
        for none in ["yesterday", "14:02", "2026-11-25"] { XCTAssertNil(try edited(["started": none]).started, none) }
    }

    /// Only a note the contract's reader takes for a call's is one, whatever a hand did around it.
    func testWhichFileIsACall() throws {
        let note = try written()
        XCTAssertNotNil(listed(note.replacingOccurrences(of: "\n", with: "\r\n")))
        XCTAssertNotNil(listed("\u{FEFF}" + note))
        XCTAssertNotNil(listed(note.replacingOccurrences(of: "tags: [call]", with: "tags:\n  - work\nmood: good")))
        for other in ["", "# Shopping\n", "---\ntitle: A page\ntags: [call]\n---\n", "Above\n" + note,
                      note.replacingOccurrences(of: "schema: 1", with: "schema: 2"),
                      note.replacingOccurrences(of: "id: ", with: "id: x"), note.replacingOccurrences(of: "status: final\ntags: [call]\n---", with: "")] {
            XCTAssertNil(listed(other), String(other.prefix(60)))
        }
        XCTAssertEqual(listed(note.replacingOccurrences(of: "status: final", with: "status: done"))?.state, .final)
    }

    /// A folder that goes slow takes nothing off the page but what is now elsewhere.
    func testASlowFolderLeavesTheListAsItWas() throws {
        func call(_ name: String, isWaiting: Bool = false) throws -> ListedCall { try XCTUnwrap(listed(written(), "/Notes/\(name).md", isWaiting: isWaiting)) }
        let (stays, works, waited, waits) = try (call("stays"), call("works"), call("waited", isWaiting: true), call("waits", isWaiting: true))
        let before = CallListing(of: notes, .whole, calls: [stays, works, waited], unread: 2, notDownloaded: 3)
        var slow = CallListing(of: notes, .silent, calls: [waits])
        slow.atWork = [works.call: works.note]
        let after = slow.following(before)
        XCTAssertEqual(Set(after.calls.map(\.note)), [stays.note, waits.note])
        XCTAssertEqual(after.atWork, [works.call: works.note])
        XCTAssertEqual([after.unread, after.notDownloaded], [2, 3])
        XCTAssertEqual(NotetakerPage(listing: after, status: nil, hasCallInHand: false).line, .silent)
        XCTAssertEqual(CallListing(of: URL(fileURLWithPath: "/Other"), .silent).following(before).calls, [])
        XCTAssertEqual(CallListing(of: notes, .away).following(before).calls, [])
        XCTAssertEqual(CallListing(of: notes, .whole, calls: [stays]).following(before).calls, [stays])
    }

    /// *Recording* is only ever said by the app that records.
    func testTheWordsForAState() {
        XCTAssertEqual(NoteStatus.allCases.map { CallState($0).title }, ["Unfinished", "Draft", "Final"])
        XCTAssertTrue(NoteStatus.allCases.allSatisfy { CallState($0).meaning != nil })
        func inHand(_ state: CallBanner.State) -> CallState {
            CallInHand(id: UUID(), app: "Zoom", started: Date(), banner: CallBanner(state: state, callName: "Zoom")).state
        }
        XCTAssertEqual([inHand(.recording(1)), inHand(.paused(1)), inHand(.saving)].map(\.title), ["Recording", "Paused", "Saving notes…"])
        XCTAssertEqual(Set(CallState.allCases.map(\.title)).count, CallState.allCases.count)
    }

    private func day(_ started: String?, _ file: String) throws -> ListedCall { try XCTUnwrap(listed(written(started: started, ended: nil), file)) }

    func testTheDays() throws {
        let calls = try [
            day("2026-11-23T09:00:00+02:00", "/Notes/c.md"), day(nil, "/Notes/none.md"),
            day("2026-11-25T09:00:00+02:00", "/Notes/b.md"), day("2025-01-02T09:00:00+02:00", "/Notes/d.md"),
            // 23:30 in Lisbon is the next day in Kyiv.
            day("2026-11-24T23:30:00+00:00", "/Notes/a.md"), day("2026-11-24T09:00:00+02:00", "/Notes/e.md"),
            day("2026-11-25T09:00:00+02:00", "/Notes/a2.md"), day("2026-11-26T00:10:00+02:00", "/Notes/f.md"),
        ]
        let now = try XCTUnwrap(NoteDate(text: "2026-11-25T18:00:00+02:00")).date
        func days(_ locale: String, _ zone: TimeZone = kyiv) -> [CallDay] {
            CallDay.group(calls, now: now, calendar: calendar(zone), locale: Locale(identifier: locale))
        }
        XCTAssertEqual(days("en_US").map(\.title),
                       ["November 26, 2026", "Today", "Yesterday", "November 23, 2026", "January 2, 2025", "No date"])
        XCTAssertEqual(days("en_US")[1].calls.map(\.note.lastPathComponent), ["a2.md", "b.md", "a.md"], "newest first, and one order for a tie")
        XCTAssertEqual(days("en_GB")[3].title, "23 November 2026")
        XCTAssertEqual(days("en_US", TimeZone(identifier: "Europe/Lisbon")!).map(\.calls.count), [3, 2, 1, 1, 1])
        XCTAssertEqual(CallDay.group([]), [])
    }

    func testWhatThePageShows() throws {
        let call = try XCTUnwrap(listed(written()))
        let nobody = NotesFolderStatus(isThere: true, style: .markdown, waiting: [])
        let waits = NotesFolderStatus(isThere: false, style: .markdown, waiting: [UUID()])
        func line(_ listing: CallListing?, inHand: Bool = false) -> NotetakerPage.Line? {
            NotetakerPage(listing: listing, status: nobody, hasCallInHand: inHand).line
        }
        for inHand in [false, true] {
            XCTAssertEqual(line(nil, inHand: inHand), .reading)
            XCTAssertEqual(line(CallListing(of: notes, .away), inHand: inHand), .away)
            XCTAssertEqual(line(CallListing(of: notes, .away, calls: [call]), inHand: inHand), .away, "with the notes kept here under it")
            XCTAssertNil(line(CallListing(of: notes, .whole, calls: [call]), inHand: inHand))
        }
        XCTAssertEqual(line(CallListing(of: notes, .whole)), .empty)
        XCTAssertNil(line(CallListing(of: notes, .whole), inHand: true))
        XCTAssertNil(line(CallListing(of: notes, .whole, unread: 1)), "a call may be among those")
        XCTAssertNil(line(CallListing(of: notes, .whole, notDownloaded: 1)))
        XCTAssertEqual(line(CallListing(of: notes, .silent)), .silent)
        XCTAssertEqual(line(CallListing(of: notes, .reading, calls: [call])), .reading)
        // Another folder was chosen since: what the one before held is no answer.
        XCTAssertEqual(CallListing(of: notes, .whole).of(URL(fileURLWithPath: "/Notes")), CallListing(of: notes, .whole))
        XCTAssertNil(CallListing(of: notes, .whole, calls: [call]).of(URL(fileURLWithPath: "/Other")))
        XCTAssertNil(CallListing(of: nil, .away).of(notes))
        var recovering = CallListing(of: notes, .whole)
        recovering.atWork = [call.call: call.note]
        XCTAssertEqual(line(recovering), .reading, "a call is being saved, so the folder is not empty")

        for status in [nil, nobody, waits] {
            for listing in [nil, CallListing(of: notes, .away), CallListing(of: notes, .whole, calls: [call])] {
                let page = NotetakerPage(listing: listing, status: status, hasCallInHand: false)
                XCTAssertEqual(page.offersMove, status == waits)
                XCTAssertEqual(page.showsFolder, page.line == .away)
            }
        }
        XCTAssertTrue(NotetakerPage.opensOnFirstUse(NotetakerSettings { _ in nil }))
        XCTAssertTrue(NotetakerPage.opensOnFirstUse(NotetakerSettings { [SettingsKeys.consentGiven: true][$0] }))
        XCTAssertFalse(NotetakerPage.opensOnFirstUse(NotetakerSettings { [SettingsKeys.notesFolder: "/Gone"][$0] }), "away, and chosen all the same")
    }

    func testWhatIsLeftOutIsSaid() {
        XCTAssertEqual(NotetakerPage.omissions(CallListing(of: notes, .whole)), [])
        XCTAssertEqual(NotetakerPage.omissions(CallListing(of: notes, .whole, unread: 1, notDownloaded: 1)), [
            "Only the 50,000 files changed last in your notes folder were read. Calls in the others aren't listed.",
            "1 item in your notes folder isn't downloaded to this Mac. Calls in it aren't listed.",
        ])
    }
}

// MARK: - A folder read (CallFolderScan, Notetaker.calls)

final class CallFolderTests: XCTestCase {
    private var root: URL!
    private var folder: URL { root.appendingPathComponent("Notes", isDirectory: true) }
    private var support: URL { root.appendingPathComponent("Support", isDirectory: true) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CallFolderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func put(_ text: String, _ path: String, in directory: URL? = nil) throws -> URL {
        let url = (directory ?? folder).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func scanned(limit: Int = CallFolderScan.limit) throws -> CallFolderScan {
        var scan = try XCTUnwrap(CallFolderScan(folder, limit: limit))
        while !scan.isDone { scan.advance() }
        return scan
    }

    private func names(_ calls: [ListedCall]) -> [String] { calls.map(\.note.lastPathComponent).sorted() }

    @MainActor private func notetaker() -> Notetaker { Notetaker(support: support, encoder: AACCallEncoder()) }

    /// As deep as any layout puts a note, and no deeper.
    func testEveryLayoutIsFoundAndNothingDeeper() throws {
        let started = try XCTUnwrap(NoteDate(text: "2026-11-25T14:02:17+02:00"))
        for layout in NoteLayout.allCases {
            let place = NotePlaces(started: started, app: "\(layout)", title: nil, choices: NoteChoices(style: .markdown, layout: layout)) { _ in false }
            XCTAssertLessThanOrEqual(place.note.split(separator: "/").count - 1, CallFolderScan.depth)
            try put(written(), place.note)
        }
        try put(written(), "Clients/Acme/mine.MD")
        try put(written(), "2026/11/25/deeper.md")
        XCTAssertEqual(names(try scanned().calls),
                       ["2026-11-25 14.02 byYear.md", "2026-11-25 14.02 byYearAndMonth.md", "2026-11-25 14.02 oneFolder.md", "mine.MD"])
    }

    /// None of these is an error, and none hides the call beside it.
    func testWhatIsNoCallIsSkipped() throws {
        try put(written(), "call.md")
        try put("# Shopping\n", "page.md")
        try put("", "empty.md")
        try put("---", "dashes.md")
        try put(written(), "call.txt")
        try put(written(), ".trash/thrown away.md")
        try put(written(), ".hidden.md")
        try Data([0x2D, 0x2D, 0x2D, 0x0A, 0xFF, 0xFE, 0x0A, 0x2D, 0x2D, 0x2D, 0x0A]).write(to: folder.appendingPathComponent("not text.md"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("a folder.md"), withIntermediateDirectories: true)
        XCTAssertEqual(mkfifo(folder.appendingPathComponent("pipe.md").path, 0o600), 0)
        let closed = try put(written(), "closed.md"), shut = folder.appendingPathComponent("shut")
        try put(written(), "shut/inside.md")
        for (url, mode) in [(closed, 0), (shut, 0)] { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shut.path) }
        XCTAssertEqual(names(try scanned().calls), ["call.md"])
    }

    /// A link is followed nowhere but at the top: the folder the user chose may be one.
    func testALinkLeadsNowhere() throws {
        let files = FileManager.default
        try put(written(), "outside.md", in: root.appendingPathComponent("Elsewhere"))
        try files.createSymbolicLink(at: folder.appendingPathComponent("2026"), withDestinationURL: root.appendingPathComponent("Elsewhere"))
        try files.createSymbolicLink(at: folder.appendingPathComponent("link.md"), withDestinationURL: root.appendingPathComponent("Elsewhere/outside.md"))
        try files.createSymbolicLink(at: folder.appendingPathComponent("round"), withDestinationURL: folder)
        try put(written(), "inside.md")
        XCTAssertEqual(names(try scanned().calls), ["inside.md"])
        let link = root.appendingPathComponent("Link")
        try files.createSymbolicLink(at: link, withDestinationURL: folder)
        var scan = try XCTUnwrap(CallFolderScan(link))
        while !scan.isDone { scan.advance() }
        XCTAssertEqual(scan.calls.map(\.note.path), [link.path + "/inside.md"])
    }

    /// The front matter alone is read, to its end wherever that is, and a body with a hundred
    /// thousand lines costs nothing.
    func testOnlyTheHeadIsRead() throws {
        let body = String(repeating: "[00:00:04] **Me:** Так, у п'ятницю.\n\n", count: 100_000)
        XCTAssertEqual(CallFolderScan.head(of: try put(written(text: body), "long.md").path)?.hasSuffix("tags: [call]\n---\n"), true)
        let everyone = (0..<800).map { "Учасник номер \($0)" }
        let head = try XCTUnwrap(CallFolderScan.head(of: try put(written(participants: everyone), "many.md").path))
        XCTAssertGreaterThan(head.utf8.count, 16 * 1024)
        XCTAssertEqual(listed(head)?.people, everyone)
        let tooMany = try put(written(participants: (0..<4000).map { "Учасник номер \($0)" }), "too many.md")
        XCTAssertNil(CallFolderScan.head(of: tooMany.path), "more than is looked through")
        // The note may end with the front matter, its last line without an end.
        XCTAssertNotNil(CallFolderScan.head(of: try put("---\na: b\n---", "bare.md").path))
        XCTAssertNil(CallFolderScan.head(of: try put("---\na: b\n----", "no end.md").path))
        // A closing line looks like one at any byte the reading may stop at.
        for length in 4080...4100 {
            let line = "---x: " + String(repeating: "a", count: 20)
            let text = "---\nk: " + String(repeating: "a", count: length - 8) + "\n" + line + "\n---\nBody\n"
            XCTAssertEqual(CallFolderScan.head(of: try put(text, "edge.md").path), String(text.dropLast(5)), "\(length)")
        }
    }

    /// With more files than are looked into, those changed last are, and how many were not is known.
    func testPastTheLimitTheNewestAreRead() throws {
        for number in 0..<10 {
            let url = try put(written(), "\(number).md")
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(1_000_000 + number))], ofItemAtPath: url.path)
        }
        let scan = try scanned(limit: 3)
        XCTAssertEqual(names(scan.calls), ["7.md", "8.md", "9.md"])
        XCTAssertEqual(scan.unread, 7)
        XCTAssertEqual(CallListing(of: folder, waiting: [], scan: scan, answer: .whole, atWork: []).unread, 7)
    }

    /// However short a question is, each gets somewhere.
    func testAFolderIsReadInSteps() throws {
        for number in 0..<20 { try put(written(), "2026/\(number % 4)/\(number).md") }
        var scan = try XCTUnwrap(CallFolderScan(folder)), steps = 0
        while !scan.isDone {
            scan.advance(for: 0)
            steps += 1
        }
        XCTAssertEqual(scan.calls.count, 20)
        XCTAssertGreaterThan(steps, 40)
    }

    /// Reading changes no byte of the folder and adds no file, and what waits is listed with it.
    @MainActor func testTheFolderAndWhatWaits() async throws {
        let (waits, both) = (UUID(), UUID())
        try put(written(), "2026/11/call.md")
        try put(written(both, .recording), "2026/11/went away.md")
        try put(written(waits), "Waiting/\(waits.uuidString.lowercased())/waits.md", in: support)
        try put(written(both), "Waiting/\(both.uuidString.lowercased())/went on.md", in: support)
        let before = try snapshot()
        let found = await notetaker().calls(in: folder), listing = try XCTUnwrap(found)
        XCTAssertEqual(listing.answer, .whole)
        XCTAssertEqual(names(listing.calls), ["call.md", "waits.md", "went on.md"], "one row for a call that is in both places")
        XCTAssertEqual(names(listing.calls.filter(\.isWaiting)), ["waits.md", "went on.md"])
        XCTAssertEqual(try snapshot(), before)
    }

    private func snapshot() throws -> [String: Data] {
        var files: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            files[path] = (try? Data(contentsOf: root.appendingPathComponent(path))) ?? Data()
        }
        return files
    }

    /// A folder that is away gives what waits here, and so does one that is there and stops
    /// answering at any question, said to be silent and no part of it listed. Once it has answered
    /// it is asked again.
    @MainActor func testAFolderThatGivesNoAnswer() async throws {
        let waits = UUID()
        try put(written(waits), "Waiting/\(waits.uuidString.lowercased())/waits.md", in: support)
        try put(written(), "call.md")
        for gone in [nil, root.appendingPathComponent("Unplugged")] {
            let found = await notetaker().calls(in: gone)
            XCTAssertEqual(found.map { names($0.calls) }, ["waits.md"])
            XCTAssertEqual(found?.answer, .away)
            XCTAssertEqual(found?.folder, gone)
        }
        for silentFrom in [1, 2] {
            let notetaker = notetaker(), answer = DispatchSemaphore(value: 0), asked = Counter()
            notetaker.listPatience = 0.05
            notetaker.folderAsked = { if asked.next() == silentFrom { answer.wait() } }
            let found = await notetaker.calls(in: folder)
            XCTAssertEqual(found.map { names($0.calls) }, ["waits.md"])
            XCTAssertEqual(found?.answer, .silent)
            XCTAssertEqual(asked.value, silentFrom)
            notetaker.listPatience = 30
            answer.signal()
            var back = found
            for _ in 0..<500 where back?.answer != .whole {
                try await Task.sleep(for: .milliseconds(10))
                back = await notetaker.calls(in: folder)
            }
            XCTAssertEqual(back.map { names($0.calls) }, ["call.md", "waits.md"])
        }
    }

    /// What the page is owed is the page's: a call that starts, and Settings' look, ask the folder
    /// all the same. What a call is owed keeps the page from asking.
    @MainActor func testTheReadingCostsNoCallItsFolder() async throws {
        let settings = NotetakerSettings { [folder] in [SettingsKeys.notesFolder: folder.path][$0] }
        try put(written(), "call.md")
        let answer = DispatchSemaphore(value: 0), reader = notetaker()
        reader.listPatience = 0.05
        reader.folderAsked = { answer.wait() }
        let found = await reader.calls(in: folder)
        XCTAssertEqual(found?.answer, .silent)
        for asker in [Notetaker.Asker.call, .look] {
            let answered = await Notetaker.answer(of: folder, within: 30, for: asker) { true }
            XCTAssertEqual(answered, true)
        }
        // Nor does the page's look, when that is the one that hangs.
        let looks = DispatchSemaphore(value: 0)
        let unanswered = await Notetaker.lookForPage(settings, patience: 0.05) { looks.wait() }
        XCTAssertNil(unanswered, "no answer is not a folder that is away")
        let start = await Notetaker.look(settings)
        XCTAssertTrue(start.isThere)
        looks.signal()
        let list = await Notetaker.answer(of: folder, within: 30, for: .list) { true }
        XCTAssertNil(list)
        answer.signal()
        await Notetaker.listAnswered(by: folder)
        let again = await Notetaker.answer(of: folder, within: 30, for: .list) { true }
        XCTAssertEqual(again, true)

        let other = root.appendingPathComponent("Other"), later = DispatchSemaphore(value: 0)
        let call = await Notetaker.answer(of: other, within: 0.05) { later.wait(); return true }
        XCTAssertNil(call)
        for asker in Notetaker.Asker.allCases {
            let answered = await Notetaker.answer(of: other, within: 30, for: asker) { true }
            XCTAssertNil(answered)
        }
        later.signal()
    }

    /// The list has a patience of its own: what is too long for a call is not for it.
    @MainActor func testTheListWaitsLongerThanACall() async throws {
        try put(written(), "call.md")
        let notetaker = notetaker()
        notetaker.folderPatience = 0.01
        notetaker.folderAsked = { Thread.sleep(forTimeInterval: 0.1) }
        let found = await notetaker.calls(in: folder)
        XCTAssertEqual(found?.answer, .whole)
    }

    @MainActor private func until(_ isSo: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<5000 where !isSo() { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(isSo(), line: line)
    }

    /// The page has one question with a folder at a time: the next reader waits for its turn, and
    /// asks nothing if it was sent away meanwhile. What waits on this Mac is there at once.
    @MainActor func testOneQuestionAtATime() async throws {
        let waits = UUID()
        try put(written(waits), "Waiting/\(waits.uuidString.lowercased())/waits.md", in: support)
        try put(written(), "call.md")
        let notetaker = notetaker(), answer = DispatchSemaphore(value: 0), asked = Counter()
        notetaker.folderAsked = { if asked.next() == 1 { answer.wait() } }
        let first = Task { await notetaker.calls(in: folder) }
        try await until { asked.value > 0 }
        var early: [CallListing] = []
        let second = Task { await notetaker.calls(in: folder, early: { early.append($0) }) }
        let others = (0..<100).map { _ in Task { await notetaker.calls(in: folder) } }
        try await until { !early.isEmpty }
        guard !early.isEmpty else {
            answer.signal()
            return
        }
        XCTAssertEqual(early.map(\.answer), [.reading])
        XCTAssertEqual(names(early[0].calls), ["waits.md"])
        for other in others { other.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(asked.value, 1)
        // Another folder is asked all the same.
        let elsewhere = await notetaker.calls(in: root.appendingPathComponent("Support/Waiting"))
        XCTAssertEqual(elsewhere?.answer, .whole)
        answer.signal()
        for reader in [first, second] {
            let found = await reader.value
            XCTAssertEqual(found.map { names($0.calls) }, ["call.md", "waits.md"])
        }
        for other in others { let found = await other.value; XCTAssertNil(found) }
        XCTAssertLessThan(asked.value, 20, "the hundred that were sent away asked nothing")
    }

    /// A folder of many files is asked many questions, and one at most once the page has closed,
    /// which gives no list.
    @MainActor func testManyQuestionsAndNoneOnceCancelled() async throws {
        for number in 0..<200 { try put(written(), "\(number).md") }
        let notetaker = notetaker(), asked = Counter()
        notetaker.listStep = 0
        notetaker.folderAsked = { _ = asked.next() }
        let found = await notetaker.calls(in: folder)
        XCTAssertEqual(found?.calls.count, 200)
        XCTAssertGreaterThan(asked.value, 400, "a name and a file each")

        let some = Counter(), reading = TaskBox()
        notetaker.folderAsked = { if some.next() == 50 { reading.cancel() } }
        let task = Task { await notetaker.calls(in: folder) }
        reading.hold(task)
        let cancelled = await task.value
        XCTAssertNil(cancelled)
        XCTAssertEqual(some.value, 50)
    }

    /// Two thousand calls among as many other notes, which is about what a vault of some years
    /// holds. The bound is loose, for a busy machine; the time it took is printed.
    @MainActor func testTwoThousandNotes() async throws {
        let start = try XCTUnwrap(NoteDate(text: "2022-01-03T09:00:00+02:00")).date
        let body = String(repeating: "We ship on Friday, and then we look at it again.\n\n", count: 500)
        for number in 0..<2000 {
            let began = NoteDate(start.addingTimeInterval(Double(number) * 18 * 3600), in: kyiv)
            let place = NotePlaces(started: began, app: "Zoom", title: nil, choices: NoteChoices(style: .obsidian)) { _ in false }
            try put(written(started: began.text, ended: NoteDate(began.date.addingTimeInterval(1800), in: kyiv).text) + body, place.note)
            try put("# A page\n\n" + body, "Pages/\(number).md")
        }
        let began = Date(), found = await notetaker().calls(in: folder), read = Date().timeIntervalSince(began)
        let listing = try XCTUnwrap(found)
        let days = CallDay.group(listing.calls, calendar: calendar())
        let grouped = Date().timeIntervalSince(began) - read
        print("2,000 calls and 2,000 other notes: read in \(Int(read * 1000)) ms, \(days.count) days made in \(Int(grouped * 1000)) ms")
        XCTAssertEqual(listing.calls.count, 2000)
        XCTAssertEqual(listing.unread, 0)
        XCTAssertEqual(days.map(\.calls.count).reduce(0, +), 2000)
        XCTAssertLessThan(read, 20)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
    var value: Int { lock.withLock { count } }
}

/// A task to be cancelled from inside its own work, which may be there before the task is known.
private final class TaskBox: @unchecked Sendable {
    private let lock = NSCondition()
    private var task: Task<CallListing?, Never>?
    func hold(_ task: Task<CallListing?, Never>) { lock.withLock { self.task = task; lock.broadcast() } }
    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        while task == nil { lock.wait() }
        task?.cancel()
    }
}
