// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - A call in the list

/// How a call stands, in a person's words: the three states of a note (`NoteStatus`), and the ones
/// only the app that records the call knows.
public enum CallState: CaseIterable, Equatable, Sendable {
    case recording, paused, saving
    /// The recording could not be saved, and is owed by its journal.
    case unsaved
    /// The note says `recording` and this app is not recording the call: what a crash or another
    /// Mac with the same folder leaves in it. *Recording* would be untrue here.
    case unfinished
    /// `live`.
    case draft
    case final

    public init(_ status: NoteStatus) {
        self = switch status {
        case .recording: .unfinished
        case .live: .draft
        case .final: .final
        }
    }

    public var title: String {
        switch self {
        case .recording: localized("Recording")
        case .paused: localized("Paused")
        case .saving: localized("Saving notes…")
        case .unsaved: localized("Not saved yet")
        case .unfinished: localized("Unfinished")
        case .draft: localized("Draft")
        case .final: localized("Final")
        }
    }

    /// What the word means, for the tooltip; nil where it says everything.
    public var meaning: String? {
        switch self {
        case .recording, .paused, .saving: nil
        case .unsaved: localized("The recording is kept on this Mac, and SpeechText tries again the next time it opens.")
        case .unfinished: localized("This note says its call is still being recorded, but SpeechText isn't recording it on this Mac.")
        case .draft: localized("The call has ended, and its note isn't final yet.")
        case .final: localized("SpeechText is done with this note.")
        }
    }
}

/// A call as the Notetaker page lists it, read from the front matter of its note. One row a file:
/// a note the user copied is two, and keeps its id in both, so a row is known by its file.
public struct ListedCall: Identifiable, Equatable, Sendable {
    public var note: URL
    public var call: UUID
    /// The title, or the app when no calendar named the call, or the file when a hand took both.
    public var name: String
    public var app: String?
    /// Nil when the note gives no time that can be read: it is the user's to edit.
    public var started: Date?
    public var lasted: TimeInterval?
    public var state: CallState
    public var people: [String]
    public var languages: [String]
    /// The note is under Application Support, waiting to be moved.
    public var isWaiting: Bool

    public var id: URL { note }

    /// The call whose note begins with `head`; nil when the note's reader takes it for none. What a
    /// hand wrote is read as a person means it: a `null` is nothing, and a time with no zone is this
    /// Mac's (`zone`). The app writes neither.
    public init?(head: String, of note: URL, isWaiting: Bool, zone: TimeZone = .current) {
        let reading = NoteReading(head), matter = reading.frontMatter
        guard let read = reading.note else { return nil }
        func said(_ text: String?) -> String? { text.map(oneLine).flatMap { $0.isEmpty ? nil : $0 } }
        func text(_ key: String) -> String? { matter.holdsNothing(key) ? nil : said(matter.text(key)) }
        func date(_ key: String) -> Date? { matter.text(key).flatMap { Self.date($0, zone: zone) } }
        func list(_ key: String) -> [String] { (matter.listWithoutNulls(key) ?? []).compactMap { said(NoteName.name(of: $0)) } }
        self.note = note
        call = read.id
        app = text("app")
        name = text("title") ?? app ?? note.deletingPathExtension().lastPathComponent
        started = date("started")
        lasted = started.flatMap { started in date("ended").map { $0.timeIntervalSince(started) } }.flatMap { $0 > 0 ? $0 : nil }
        state = CallState(read.status)
        (people, languages) = (list("participants"), list("languages"))
        self.isWaiting = isWaiting
    }

    /// `2026-11-25T14:02:17+02:00`, or the same with no offset, the seconds left out or not, as the
    /// clock in `zone` showed it.
    private static func date(_ text: String, zone: TimeZone) -> Date? {
        if let date = NoteDate(text: text) { return date.date }
        guard let clock = NoteDate(text: text + "Z") ?? NoteDate(text: text + ":00Z") else { return nil }
        // The offset is the one at the moment itself, which is an offset away from the one read.
        let near = clock.date.addingTimeInterval(-Double(zone.secondsFromGMT(for: clock.date)))
        return clock.date.addingTimeInterval(-Double(zone.secondsFromGMT(for: near)))
    }

    /// What stands under the name: when it began, on this Mac's clock as the days are, how long it
    /// lasted, its app where the name is not that already, who spoke and in what. What the note
    /// does not say is left out.
    public func details(calendar: Calendar = .current) -> String {
        [started.map { HistoryFormat.clock($0, calendar: calendar) }, lasted.flatMap(Self.length), app == name ? nil : app,
         people.joined(separator: ", "), languages.map { languageName($0, english: nil) }.joined(separator: ", ")]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// "42 s", then "52 min", "1 h 5 min": the history's words for a moment, Home's for the rest.
    static func length(_ seconds: TimeInterval) -> String? {
        seconds.rounded() < 60 ? HistoryFormat.length(seconds) : HomeFormat.durationText(minutes: seconds / 60)
    }
}

/// A call the app has in hand: being recorded, being saved, or saved and not taken over by the list
/// yet (`NotetakerPageModel`). It is listed from what the app knows of it and not from its note.
public struct CallInHand: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var app: String
    public var started: Date
    /// The strip's own state of it, so that the time is the one the strip shows.
    public var banner: CallBanner
    /// What became of it, once that is known, and how long it is.
    public var outcome: CallOutcome?
    public var lasted: TimeInterval?

    public init(id: UUID, app: String, started: Date, banner: CallBanner, outcome: CallOutcome? = nil, lasted: TimeInterval? = nil) {
        (self.id, self.app, self.started, self.banner, self.outcome, self.lasted) = (id, app, started, banner, outcome, lasted)
    }

    public var state: CallState {
        switch (outcome?.state, banner.state) {
        case (.final, _): .final
        case (.live, _): .draft
        case (.unsaved, _), (.leftAlone, _): .unsaved
        case (nil, .recording): .recording
        case (nil, .paused): .paused
        case (nil, _): .saving
        }
    }

    public var isWaiting: Bool { outcome?.waits == true }

    public func details(calendar: Calendar = .current) -> String {
        [HistoryFormat.clock(started, calendar: calendar), outcome == nil ? nil : lasted.flatMap(ListedCall.length)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - The days

public struct CallDay: Identifiable, Equatable, Sendable {
    /// Nil for the calls whose notes give no time.
    public var start: Date?
    public var title: String
    public var calls: [ListedCall]

    public var id: Date { start ?? .distantPast }

    /// The calls by day, the newest first in each and the days too, and last those with no time.
    /// A day is this Mac's, as the time in a row is, whatever offset the note was written with:
    /// the list answers when it was for the person who reads it.
    public static func group(_ calls: [ListedCall], now: Date = Date(), calendar: Calendar = .current,
                             locale: Locale = dateLocale) -> [CallDay] {
        Dictionary(grouping: calls) { $0.started.map(calendar.startOfDay) }
            .map { day, calls in
                CallDay(start: day, title: title(of: day, now: now, calendar: calendar, locale: locale), calls: calls.sorted(by: isBefore))
            }
            .sorted { $0.id > $1.id }
    }

    private static func isBefore(_ a: ListedCall, _ b: ListedCall) -> Bool {
        let (first, second) = (a.started ?? .distantPast, b.started ?? .distantPast)
        return first != second ? first > second : a.note.path < b.note.path
    }

    static func title(of day: Date?, now: Date, calendar: Calendar, locale: Locale) -> String {
        guard let day else { return localized("No date") }
        if calendar.isDate(day, inSameDayAs: now) { return localized("Today") }
        if let before = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: before) { return localized("Yesterday") }
        return day.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    /// The Mac's own way with a date, its region's included, unless that is in a language the app's
    /// words are not in.
    public static var dateLocale: Locale {
        Locale.current.language.languageCode == uiLocale.language.languageCode ? .current : uiLocale
    }
}

// MARK: - The page

/// What the calls' list was made of the last time it was read (`Notetaker.calls`).
public struct CallListing: Equatable, Sendable {
    public enum Answer: Equatable, Sendable {
        case whole
        /// Being asked: what waits on this Mac is all there is yet.
        case reading
        /// Not there, not chosen, or not to be listed.
        case away
        /// One question went unanswered for `Notetaker.listPatience`. Nothing read this time is
        /// listed, so that a part is never taken for the whole.
        case silent
    }

    /// The notes folder it was read for.
    public var folder: URL?
    public var answer: Answer
    public var calls: [ListedCall]
    /// The notes of calls the app was working on, which `calls` leaves out: what such a note says
    /// may have changed since, and the list is read again once the work is done.
    public var atWork: [UUID: URL] = [:]
    /// Files past `CallFolderScan.limit`, which nothing looked into.
    public var unread = 0
    /// Files and folders that a cloud keeps and this Mac does not have.
    public var notDownloaded = 0

    public init(of folder: URL?, _ answer: Answer, calls: [ListedCall] = [], unread: Int = 0, notDownloaded: Int = 0) {
        (self.folder, self.answer, self.calls, self.unread, self.notDownloaded) = (folder, answer, calls, unread, notDownloaded)
    }

    /// `waiting` are the notes kept on this Mac, and `scan` what the folder held, if it said. One
    /// call may be in both: a folder that went away in the middle of a call keeps the note it had,
    /// and the one that waits is the one that went on. So that one is listed.
    init(of folder: URL?, waiting: [ListedCall], scan: CallFolderScan?, answer: Answer, atWork busy: Set<UUID>) {
        self.init(of: folder, answer, unread: scan?.unread ?? 0, notDownloaded: scan?.notDownloaded ?? 0)
        let waits = Set(waiting.map(\.call))
        for call in (scan?.calls ?? []).filter({ !waits.contains($0.call) }) + waiting {
            if busy.contains(call.call) { atWork[call.call] = call.note } else { calls.append(call) }
        }
    }

    /// What the page shows after this one, read for the same folder before it: a folder that is slow
    /// to answer takes nothing off the page, which goes on showing what the folder last held.
    func following(_ before: CallListing?) -> CallListing {
        guard answer == .silent, let before = before?.of(folder) else { return self }
        var listing = self
        let here = Set(calls.map(\.call))
        for call in before.calls where !call.isWaiting && !here.contains(call.call) {
            if atWork[call.call] == nil { listing.calls.append(call) } else { listing.atWork[call.call] = call.note }
        }
        (listing.unread, listing.notDownloaded) = (before.unread, before.notDownloaded)
        return listing
    }

    /// Whether the list, read since a call was saved, answers for it: it has the call, or it was
    /// read whole, with the call or without it.
    func answers(for call: UUID) -> Bool {
        calls.contains { $0.call == call } || (answer == .whole && atWork[call] == nil)
    }

    /// The listing as long as it is of the folder chosen now: after another is chosen, what the one
    /// before held or failed to say is no answer.
    public func of(_ folder: URL?) -> CallListing? { self.folder?.path == folder?.path ? self : nil }
}

/// What the Notetaker page shows besides the calls themselves.
public struct NotetakerPage: Equatable, Sendable {
    /// The one line in place of the calls, or above those that are there all the same.
    public enum Line: Equatable, Sendable {
        case reading
        case away
        case silent
        case empty
    }

    public var line: Line?
    /// The notes folder's row, so that another can be chosen; without it one quiet line says where
    /// the notes go.
    public var showsFolder: Bool
    /// The row that moves the notes kept on this Mac.
    public var offersMove: Bool

    /// Whether the page opens on the first-use screen, from the settings alone: nothing is stored
    /// as done, and someone who chose a folder in Settings or on the strip never sees it. Asked
    /// once, as the page opens: the screen stays while its own button chooses the folder.
    public static func opensOnFirstUse(_ settings: NotetakerSettings) -> Bool { settings.folder == nil }

    /// `listing` is nil until the folder chosen now has been read (`CallListing.of`).
    public init(listing: CallListing?, status: NotesFolderStatus?, hasCallInHand: Bool) {
        line = switch listing {
        case nil: .reading
        case let listing? where listing.answer == .reading: .reading
        case let listing? where listing.answer == .away: .away
        case let listing? where listing.answer == .silent: .silent
        case let listing? where !listing.calls.isEmpty || hasCallInHand: nil
        // The only calls there are were being worked on.
        case let listing? where !listing.atWork.isEmpty: .reading
        // With files left out nobody can say that there are none (`omissions`).
        case let listing?: Self.omissions(listing).isEmpty ? .empty : nil
        }
        showsFolder = line == .away
        offersMove = status.map { !$0.waiting.isEmpty } ?? false
    }

    /// What was left out of the list, said so that a part is never taken for the whole.
    public static func omissions(_ listing: CallListing) -> [String] {
        var lines: [String] = []
        if listing.unread > 0 {
            lines.append(localized("Only the \(CallFolderScan.limit) files changed last in your notes folder were read. Calls in the others aren't listed."))
        }
        if listing.notDownloaded > 0 {
            lines.append(localized("\(listing.notDownloaded) items in your notes folder aren't downloaded to this Mac. Calls in them aren't listed."))
        }
        return lines
    }
}

// MARK: - Reading the folder

/// The calls in a notes folder, found a little at a time: a folder is asked one short question
/// after another, each held to a patience (`Notetaker.answer`), so that a large one takes as long as
/// it takes, only one that stops answering is given up, and a page that is closed stops it.
struct CallFolderScan: Sendable {
    /// How far below the folder a note can be: the deepest layout's year and month.
    static let depth = 2
    /// How many Markdown files are looked into, those changed last first. A first guess, and high
    /// on purpose: in a vault most files are no calls and are changed after the calls are, so a low
    /// one would leave out the calls themselves. On this Mac's disk it takes 3 to 6 s
    /// (docs/decisions.md › The list of calls is the folder, read anew).
    static let limit = 50_000
    /// How long one question may take, in seconds, but for a file or a folder that holds it up by
    /// itself: the last one begun is finished, however slow.
    static let step: TimeInterval = 0.25
    /// How much of a file is read in search of the front matter's end. A call's takes less than one
    /// kilobyte, and this is room for a thousand people invited.
    static let headBytes = 64 * 1024

    private(set) var calls: [ListedCall] = []
    private(set) var unread = 0
    private(set) var notDownloaded = 0
    /// When the newest of what could not be looked into came to be there, for who has to know that a note
    /// is nowhere: a file kept by a cloud or that cannot be read by when it was made, which a rename
    /// leaves as it is, and a folder kept by a cloud by when something was last put in it. A folder that
    /// cannot be read may have had it put deeper, which it does not say, so it is always the newest.
    private(set) var unseen = Date.distantPast

    /// Names not looked at yet, with how many folders are above each.
    private var names: [(path: String, depth: Int)] = []
    private var files: [(path: String, changed: TimeInterval)] = []
    private var isSorted = false
    private let limit: Int

    /// Nil when the folder cannot be listed. It may be a link itself: it is the one the user chose.
    init?(_ folder: URL, limit: Int = CallFolderScan.limit) {
        self.limit = limit
        guard let inside = Self.names(in: folder.path, depth: 0) else { return nil }
        names = inside
    }

    var isDone: Bool { names.isEmpty && files.isEmpty }

    /// Goes on for about `seconds`, and by one name or file at least.
    mutating func advance(for seconds: TimeInterval = CallFolderScan.step) {
        let end = DispatchTime.now() + seconds
        repeat {
            if let (path, depth) = names.popLast() {
                look(at: path, depth: depth)
            } else if !isSorted {
                isSorted = true
                // Read from the end, so the newest are there.
                files.sort { $0.changed < $1.changed }
                unread = max(0, files.count - limit)
                files.removeFirst(unread)
            } else if let file = files.popLast() {
                if let call = Self.head(of: file.path).flatMap({ ListedCall(head: $0, of: URL(fileURLWithPath: file.path, isDirectory: false), isWaiting: false) }) {
                    calls.append(call)
                } else if access(file.path, R_OK) != 0 {
                    var info = stat()
                    if lstat(file.path, &info) == 0 { miss(info.st_birthtimespec) }
                }
            }
        } while !isDone && DispatchTime.now() < end
    }

    /// A hidden name is a program's own: a note in Obsidian's `.trash` was thrown away. A link is
    /// followed nowhere, so nothing outside the folder is ever read and nothing is read twice. What
    /// a cloud has and this Mac has not is left alone: opening it would fetch it, or wait for a
    /// network that is gone.
    private mutating func look(at path: String, depth: Int) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        let kind = info.st_mode & S_IFMT
        let isNote = kind == S_IFREG && (path as NSString).pathExtension.lowercased() == "md"
        guard isNote || (kind == S_IFDIR && depth < Self.depth) else { return }
        if info.st_flags & UInt32(SF_DATALESS) != 0 {
            notDownloaded += 1
            miss(isNote ? info.st_birthtimespec : info.st_mtimespec)
        } else if isNote {
            files.append((path, TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9))
        } else if let inside = Self.names(in: path, depth: depth + 1) {
            names += inside
        } else {
            unseen = .distantFuture
        }
    }

    private mutating func miss(_ time: timespec) {
        unseen = max(unseen, Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1e9))
    }

    private static func names(in folder: String, depth: Int) -> [(path: String, depth: Int)]? {
        (try? FileManager.default.contentsOfDirectory(atPath: folder))?
            .filter { !$0.hasPrefix(".") }.map { ((folder as NSString).appendingPathComponent($0), depth) }
    }

    /// A file's text to the end of its front matter, found by the note's own reader; nil for a file
    /// with none, one that cannot be read and one that is not text.
    static func head(of path: String) -> String? {
        let file = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var data = Data()
        var size = 4096
        while size <= headBytes {
            var piece = [UInt8](repeating: 0, count: size - data.count)
            let got = read(file, &piece, piece.count)
            guard got >= 0 else { return nil }
            data.append(contentsOf: piece.prefix(got))
            guard data.starts(with: Data("---".utf8)) || data.starts(with: Data("\u{FEFF}---".utf8)) else { return nil }
            // A line cut short could pass for the closing one, and half a character for no text.
            let whole = got == 0 ? data[...] : data[...(data.lastIndex(of: 0x0A) ?? data.startIndex)]
            guard let text = String(data: whole, encoding: .utf8) else { return nil }
            let note = NoteText(text)
            if note.frontMatter != nil { return String(text[..<note.body.startIndex]) }
            if got == 0 { return nil }
            if data.count == size { size *= 2 }
        }
        return nil
    }
}
