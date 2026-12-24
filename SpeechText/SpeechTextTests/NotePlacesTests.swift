// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import SpeechTextCore

// MARK: - Where a note and its audio go (NotePlaces.swift)

final class NotePlacesTests: XCTestCase {

    private let started = NoteDate(text: "2026-11-25T14:02:17+02:00")!

    private func places(_ choices: NoteChoices = NoteChoices(style: .obsidian), app: String = "Zoom", title: String? = nil,
                        started: NoteDate? = nil, taken: Set<String> = []) -> NotePlaces {
        // A volume as the Mac's are by default: case and accents do not tell two names apart.
        let folded = Set(taken.map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) })
        return NotePlaces(started: started ?? self.started, app: app, title: title, choices: choices) {
            folded.contains($0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil))
        }
    }

    func testTheDefaultNames() {
        XCTAssertEqual(places().note, "2026/11/2026-11-25 14.02 Zoom.md")
        XCTAssertEqual(places(title: "Weekly sync").note, "2026/11/2026-11-25 14.02 Weekly sync.md")
        let both = NoteChoices(style: .obsidian, fileNamePattern: "{date} {app} – {title} ({time})")
        XCTAssertEqual(places(both, title: "Sync").name, "2026-11-25 Zoom – Sync (14.02)")
        XCTAssertEqual(places(NoteChoices(style: .obsidian, fileNamePattern: "{date} {unknown}")).name, "2026-11-25 {unknown}")
    }

    /// The date and the time are the call's own, on the clock it was held by.
    func testTheTimeIsOnTheCallsClock() {
        let newYear = NoteDate(text: "2026-12-31T23:30:00-05:00")!
        XCTAssertEqual(places(started: newYear).note, "2026/12/2026-12-31 23.30 Zoom.md")
        let kyiv = NoteDate(newYear.date, in: TimeZone(identifier: "Europe/Kyiv")!)
        XCTAssertEqual(places(started: kyiv).note, "2027/01/2027-01-01 06.30 Zoom.md")
    }

    /// The places made again from a note's path are the ones it was given, with no search.
    func testThePlacesOfAPathAreTheOnesItWasMadeWith() {
        for layout in NoteLayout.allCases {
            for audio in NoteAudio.allCases {
                let made = places(NoteChoices(style: .obsidian, layout: layout, audio: audio), title: "v1.2 launch. Part 2")
                XCTAssertEqual(NotePlaces(note: made.note, audio: audio), made)
            }
        }
    }

    func testTheLayouts() {
        XCTAssertEqual(places(NoteChoices(style: .obsidian, layout: .oneFolder)).note, "2026-11-25 14.02 Zoom.md")
        XCTAssertEqual(places(NoteChoices(style: .obsidian, layout: .byYear)).note, "2026/2026-11-25 14.02 Zoom.md")
        XCTAssertEqual(places(NoteChoices(style: .obsidian, layout: .byYearAndMonth)).folder, "2026/11")
        XCTAssertEqual(places(started: NoteDate(text: "2027-03-01T09:00:00+01:00")!).folder, "2027/03")
    }

    /// What a disk, Windows or Obsidian refuses becomes a space, and spaces close up.
    func testRefusedCharactersBecomeSpaces() {
        XCTAssertEqual(places(title: "Q4: plan / review? <draft>").name, "2026-11-25 14.02 Q4 plan review draft")
        XCTAssertEqual(places(title: "Sync #2 [team] ^x | \"y\" * \\z").name, "2026-11-25 14.02 Sync 2 team x y z")
        XCTAssertEqual(places(title: "tab\there\nnew\u{0}line\u{200B}").name, "2026-11-25 14.02 tab here new line")
        XCTAssertEqual(places(title: "...hidden.").name, "2026-11-25 14.02 hidden")
        XCTAssertEqual(places(title: "Оксана і Тарас").name, "2026-11-25 14.02 Оксана і Тарас")
        XCTAssertEqual(places(title: "evil\u{202E}gpj.exe").name, "2026-11-25 14.02 evil gpj.exe")
        XCTAssertEqual(places(title: "👩‍👩‍👧 family").name, "2026-11-25 14.02 👩‍👩‍👧 family")
    }

    /// A character is refused for what any of its scalars is — `/` joined to a zero-width
    /// joiner, `#` in a keycap — so no title, whatever it holds, puts a path separator or a
    /// refused character into a name, nor makes it hidden or empty.
    func testNoTitlePutsARefusedCharacterIntoAName() {
        XCTAssertEqual(places(title: "A/\u{200D}B").name, "2026-11-25 14.02 A B")
        XCTAssertEqual(places(title: "Room #\u{FE0F}\u{20E3}1").name, "2026-11-25 14.02 Room 1")
        XCTAssertEqual(places(title: "x:\u{301}y").name, "2026-11-25 14.02 x y")
        let refused = Set("/\\:*?\"<>|#^[]".unicodeScalars)
        let pool: [Unicode.Scalar] = Array("/\\:*?\"<>|#^[] .a".unicodeScalars)
            + ["\u{200D}", "\u{301}", "\u{FE0F}", "\u{20E3}", "\u{0}", "\u{202E}", "\u{200B}", "я", "👩", "\n", "\t"]
        var state: UInt64 = 0x0A11_0FF5
        func next(_ count: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(count))
        }
        for pattern in [NoteChoices.defaultFileNamePattern, "{title}", "{title}{app}"] {
            for _ in 0..<1_000 {
                var title = String.UnicodeScalarView()
                for _ in 0..<(1 + next(12)) { title.append(pool[next(pool.count)]) }
                let found = places(NoteChoices(style: .obsidian, fileNamePattern: pattern), title: String(title))
                let name = found.name
                XCTAssertFalse(name.unicodeScalars.contains { refused.contains($0) || $0.properties.generalCategory == .control },
                               "\(String(title).debugDescription) gave \(name.debugDescription)")
                XCTAssertFalse(name.isEmpty)
                XCTAssertNotEqual(name.unicodeScalars.first, ".")
                XCTAssertEqual(found.note.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).count, 3)
                XCTAssertFalse(name.unicodeScalars.first.map { $0.properties.generalCategory == .nonspacingMark } ?? true)
            }
        }
    }

    /// A title made only of what is refused is no title; a name with nothing left is the
    /// date and the time; a name Windows keeps for a device gets them in front.
    func testANameOfOnlyRefusedCharacters() {
        XCTAssertEqual(places(title: "///").name, "2026-11-25 14.02 Zoom")
        let titleOnly = NoteChoices(style: .obsidian, fileNamePattern: "{title}")
        XCTAssertEqual(places(titleOnly, app: "|", title: "/:*").name, "2026-11-25 14.02")
        XCTAssertEqual(places(NoteChoices(style: .obsidian, fileNamePattern: "?")).name, "2026-11-25 14.02")
        XCTAssertEqual(places(titleOnly, title: "con").name, "2026-11-25 14.02 con")
        XCTAssertEqual(places(titleOnly, title: "LPT1.txt").name, "2026-11-25 14.02 LPT1.txt")
        XCTAssertEqual(places(titleOnly, title: "Console").name, "Console")
    }

    /// A title the length limit cuts to nothing gives way as an empty one does.
    func testATitleCutToNothingGivesWay() {
        let marks = "a" + String(repeating: "\u{0327}", count: 200)
        let titleOnly = NoteChoices(style: .obsidian, fileNamePattern: "{title}")
        XCTAssertEqual(places(titleOnly, title: marks).name, "Zoom")
        XCTAssertEqual(places(title: marks).name, "2026-11-25 14.02 Zoom")
        XCTAssertEqual(places(titleOnly, app: marks, title: marks).note, "2026/11/2026-11-25 14.02.md")
    }

    /// A name the length limit cuts down to one Windows keeps for a device gets the date and
    /// the time in front as one typed that way does, and still fits.
    func testANameCutToADevicesGetsTheDate() {
        let marks = "a" + String(repeating: "\u{0327}", count: 200)
        let titleOnly = NoteChoices(style: .obsidian, fileNamePattern: "{title}")
        for (title, name) in [("CON" + marks, "CON"), ("nul " + marks, "nul"), ("COM1." + marks, "COM1")] {
            XCTAssertEqual(places(titleOnly, title: title).name, "2026-11-25 14.02 \(name)")
            XCTAssertEqual(places(titleOnly, app: title, title: nil).name, "2026-11-25 14.02 \(name)")
        }
        let long = places(titleOnly, title: "CON." + String(repeating: "я", count: 400)).name
        XCTAssertTrue(long.hasPrefix("2026-11-25 14.02 CON.яяя"), long)
        XCTAssertLessThanOrEqual(long.decomposedStringWithCanonicalMapping.utf8.count, NotePlaces.maxNameBytes)
    }

    /// A long title is cut by the bytes a disk counts, decomposed as HFS+ stores them, at a
    /// whole character, with room left for " 2" and ".m4a".
    func testALongTitleIsCutByBytes() {
        for letter in ["я", "é", "👩‍👩‍👧", "a"] {
            let name = places(title: String(repeating: letter, count: 400)).name
            XCTAssertLessThanOrEqual(name.decomposedStringWithCanonicalMapping.utf8.count, NotePlaces.maxNameBytes, letter)
            XCTAssertGreaterThan(name.decomposedStringWithCanonicalMapping.utf8.count, NotePlaces.maxNameBytes - 30, letter)
            XCTAssertTrue(name.dropFirst("2026-11-25 14.02 ".count).allSatisfy { String($0) == letter }, letter)
            XCTAssertLessThanOrEqual((name + " 99.m4a").decomposedStringWithCanonicalMapping.utf8.count, 255)
        }
    }

    /// Two calls in the same minute keep two notes, and a name is taken by the note or by
    /// the audio where this one's would go — whatever its case.
    func testCollisions() {
        XCTAssertEqual(places(taken: ["2026/11/2026-11-25 14.02 Zoom.md"]).name, "2026-11-25 14.02 Zoom 2")
        XCTAssertEqual(places(taken: ["2026/11/2026-11-25 14.02 Zoom.md", "2026/11/2026-11-25 14.02 Zoom 2.md"]).name,
                       "2026-11-25 14.02 Zoom 3")
        XCTAssertEqual(places(taken: ["2026/11/attachments/2026-11-25 14.02 zoom.M4A"]).name, "2026-11-25 14.02 Zoom 2")
        let beside = NoteChoices(style: .obsidian, audio: .besideNote)
        XCTAssertEqual(places(beside, taken: ["2026/11/attachments/2026-11-25 14.02 Zoom.m4a"]).name, "2026-11-25 14.02 Zoom")
        XCTAssertEqual(places(beside, taken: ["2026/11/2026-11-25 14.02 Zoom.m4a"]).name, "2026-11-25 14.02 Zoom 2")
        let notKept = NoteChoices(style: .obsidian, audio: .doNotKeep)
        XCTAssertEqual(places(notKept, taken: ["2026/11/attachments/2026-11-25 14.02 Zoom.m4a"]).name, "2026-11-25 14.02 Zoom")
        XCTAssertEqual(places(taken: ["2026/11/2026-11-25 14.02 Zóom.md"]).name, "2026-11-25 14.02 Zoom 2")
    }

    func testWhereTheAudioGoes() {
        func audio(_ choice: NoteAudio) -> String? { places(NoteChoices(style: .obsidian, audio: choice)).audio }
        XCTAssertEqual(audio(.attachmentsFolder), "2026/11/attachments/2026-11-25 14.02 Zoom.m4a")
        XCTAssertEqual(audio(.besideNote), "2026/11/2026-11-25 14.02 Zoom.m4a")
        XCTAssertNil(audio(.deleteWhenFinal))
        XCTAssertNil(audio(.doNotKeep))
        XCTAssertEqual(places(NoteChoices(style: .obsidian, layout: .oneFolder)).audio, "attachments/2026-11-25 14.02 Zoom.m4a")
    }

    /// Obsidian embeds the audio by name, Markdown links it by its path from the note, and
    /// the plain style only names the path.
    func testTheAudiosLinkInEachStyle() {
        for style in NoteStyle.allCases {
            let link = places(NoteChoices(style: style)).audioLink(style: style)
            XCTAssertEqual(link?.frontMatter, NoteExample.audio(style).frontMatter)
            XCTAssertEqual(link?.body, NoteExample.audio(style).body)
        }
        let titled = places(NoteChoices(style: .obsidian), title: "Plan (v2)")
        XCTAssertEqual(titled.audioLink(style: .obsidian),
                       NotePlaces.AudioLink(frontMatter: "[[2026-11-25 14.02 Plan (v2).m4a]]", body: "![[2026-11-25 14.02 Plan (v2).m4a]]"))
        XCTAssertEqual(titled.audioLink(style: .markdown),
                       NotePlaces.AudioLink(frontMatter: "attachments/2026-11-25 14.02 Plan (v2).m4a",
                                            body: "[2026-11-25 14.02 Plan (v2).m4a](attachments/2026-11-25%2014.02%20Plan%20%28v2%29.m4a)"))
        XCTAssertEqual(titled.audioLink(style: .plain),
                       NotePlaces.AudioLink(frontMatter: "attachments/2026-11-25 14.02 Plan (v2).m4a", body: nil))
        let beside = places(NoteChoices(style: .markdown, audio: .besideNote), title: "Оксана")
        XCTAssertEqual(beside.audioLink(style: .markdown)?.body,
                       "[2026-11-25 14.02 Оксана.m4a](2026-11-25%2014.02%20%D0%9E%D0%BA%D1%81%D0%B0%D0%BD%D0%B0.m4a)")
        XCTAssertNil(places(NoteChoices(style: .obsidian, audio: .doNotKeep)).audioLink(style: .obsidian))
    }

    /// The audio's file and its link come from one value, whatever the name begins with:
    /// a skin tone, a mark or a joiner at the start would cling to the `/` before it, so it
    /// is not kept, and the path and the link name the same file.
    func testTheAudiosFileAndLinkAreOneName() {
        let titleOnly = { (layout: NoteLayout, audio: NoteAudio) in
            NoteChoices(style: .markdown, layout: layout, fileNamePattern: "{title}", audio: audio)
        }
        let tone = places(titleOnly(.byYear, .besideNote), title: "\u{1F3FB}hi")
        XCTAssertEqual(tone.name, "hi")
        XCTAssertEqual(tone.audio, "2026/hi.m4a")
        XCTAssertEqual(tone.audioLink(style: .markdown), NotePlaces.AudioLink(frontMatter: "hi.m4a", body: "[hi.m4a](hi.m4a)"))
        for title in ["\u{1F3FB}hi", "\u{0301}é", "\u{200D}x", "\u{FE0F}y", "\u{093F}z", ". \u{0327}w"] {
            for layout in NoteLayout.allCases {
                for audio in [NoteAudio.besideNote, .attachmentsFolder] {
                    let place = places(titleOnly(layout, audio), title: title)
                    XCTAssertEqual(("/" + place.name).count, place.name.count + 1, title)
                    let fromNote = place.audioFromNote
                    XCTAssertEqual(fromNote.map { $0.hasSuffix(place.name + ".m4a") }, true, title)
                    XCTAssertEqual(place.audio, [place.folder, fromNote ?? ""].filter { !$0.isEmpty }.joined(separator: "/"), title)
                    for style in NoteStyle.allCases where style != .obsidian {
                        XCTAssertEqual(place.audioLink(style: style)?.frontMatter, fromNote, title)
                    }
                    XCTAssertEqual(place.audioLink(style: .obsidian)?.frontMatter, "[[\(place.name).m4a]]", title)
                }
            }
        }
    }

    /// A name costs time in proportion to the title: a title of a hundred thousand marks,
    /// dots or letters is named in one pass, not one pass a character.
    func testALongTitleIsNamedInOnePass() {
        let titleOnly = NoteChoices(style: .obsidian, fileNamePattern: "{title}")
        XCTAssertEqual(places(titleOnly, title: String(repeating: "\u{0301}", count: 100_000) + "Plan").name, "Plan")
        XCTAssertEqual(places(titleOnly, title: String(repeating: ". ", count: 100_000) + "Plan").name, "Plan")
        XCTAssertEqual(places(titleOnly, title: "Plan" + String(repeating: " .", count: 100_000)).name, "Plan")
        XCTAssertEqual(places(titleOnly, title: String(repeating: "я", count: 100_000)).name, String(repeating: "я", count: 120))
    }

    /// Obsidian when the folder or one above it holds `.obsidian/`, Markdown otherwise.
    func testTheDefaultStyleFollowsAVault() {
        let vault = URL(fileURLWithPath: "/Users/someone/Vault")
        let inside = vault.appendingPathComponent("Calls/2026")
        let vaults: (Set<String>) -> (URL) -> Bool = { found in { found.contains($0.standardizedFileURL.path) } }
        XCTAssertEqual(NoteStyle.defaultStyle(for: vault, isDirectory: vaults(["/Users/someone/Vault/.obsidian"])), .obsidian)
        XCTAssertEqual(NoteStyle.defaultStyle(for: inside, isDirectory: vaults(["/Users/someone/Vault/.obsidian"])), .obsidian)
        XCTAssertEqual(NoteStyle.defaultStyle(for: inside, isDirectory: vaults(["/Users/someone/Vault/Calls/2026/x/.obsidian"])),
                       .markdown)
        XCTAssertEqual(NoteStyle.defaultStyle(for: inside, isDirectory: vaults([])), .markdown)
        XCTAssertEqual(NoteStyle.defaultStyle(for: URL(fileURLWithPath: "/"), isDirectory: vaults(["/.obsidian"])), .obsidian)
    }
}
