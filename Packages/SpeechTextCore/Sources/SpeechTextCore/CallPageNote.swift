// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Foundation

// MARK: - What a call's page reads

/// A call's note as its page shows it.
public struct CallPageNote: Equatable, Sendable {
    /// One line of the transcript. It is known by its place: a note may hold one line twice.
    public struct Line: Identifiable, Equatable, Sendable {
        public var id: Int
        public var said: NoteLine
        /// Whether the user said it.
        public var isMine: Bool
        /// What is drawn of the text and the translation (`drawn`): `said` has them whole.
        public var text: String
        public var translation: String?
        public var isCut: Bool

        init(id: Int, said: NoteLine, isMine: Bool) {
            (self.id, self.said, self.isMine) = (id, said, isMine)
            let text = drawn(said.text), translation = said.translation.map(drawn)
            (self.text, self.translation, isCut) = (text.0, translation?.0, text.isCut || translation?.isCut == true)
        }

        /// Nil where a hand left the name blank.
        public var speaker: String? { said.speaker.allSatisfy(\.isWhitespace) ? nil : said.speaker }

        /// What VoiceOver reads, the line being one element.
        public var spoken: String {
            [speaker, spokenTime(TimeInterval(said.time)), text, translation].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    public var call: ListedCall
    public var lines: [Line]
    /// Whether the note says in place of its lines that there was nothing to transcribe the call
    /// with (`NoteWords.noTranscript`), which is not that nobody spoke.
    public var isNotTranscribed: Bool
    /// What the note has in the two sections below, as it is written there.
    public var written: CallSummary
    public var summary: [NoteBlock]
    public var actionItems: [NoteBlock]
    /// The recording as the note links it; nil when it names none.
    var audio: String?

    public var hasSummary: Bool { !summary.isEmpty || !actionItems.isEmpty }

    /// Nil for a file that is no call's note. `yourName` is how the user is named in notes now.
    init?(_ text: String, at url: URL, isWaiting: Bool, yourName: String) {
        guard let call = ListedCall(head: String(text[..<NoteText(text).body.startIndex]), of: url, isWaiting: isWaiting) else { return nil }
        self.call = call
        let reading = NoteReading(text)
        lines = reading.lines.enumerated().map { Line(id: $0, said: $1, isMine: Self.isMe($1.speaker, yourName: yourName)) }
        isNotTranscribed = lines.isEmpty && (reading.sections[.transcript] ?? "").split(separator: "\n").contains { Self.noTranscript.contains(String($0)) }
        written = CallSummary(in: reading)
        summary = NoteBlock.blocks(in: written.summary)
        actionItems = NoteBlock.blocks(in: written.actionItems)
        audio = reading.frontMatter.holdsNothing("audio") ? nil : reading.frontMatter.text("audio").flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A line of a note keeps no track, so the user is told by their name: the one they gave, or
    /// the note's own word for them in any language a note is written in.
    private static func isMe(_ speaker: String, yourName: String) -> Bool { speaker == yourName || words.contains(speaker) }
    private static let words = Set(NoteWords.shippedLanguages.map { NoteWords(language: $0).me })
    private static let noTranscript = Set(NoteWords.shippedLanguages.map { NoteWords(language: $0).noTranscript })

    /// The time of the line being said at `time`, in the note's whole seconds, and so of every line
    /// that began in that second; nil before the first. A note says when a line begins and not when
    /// it ends, so through a silence it is the last one said. The lines may stand in any order: a
    /// hand may have moved them.
    func said(at time: TimeInterval) -> Int? {
        lines.lazy.map(\.said.time).filter { TimeInterval($0) <= time }.max()
    }

    /// The whole transcript for the clipboard: the note's own lines without the marks around the
    /// name, so that it reads in an app that knows no Markdown.
    public var transcript: String {
        lines.map { line in
            let said = line.said, clock = String(format: "%02d:%02d:%02d", said.time / 3600, said.time / 60 % 60, said.time % 60)
            return "[\(clock)] \(said.speaker): \(said.text)" + (said.translation.map { "\n> " + $0 } ?? "")
        }.joined(separator: "\n")
    }
}

/// As much of one text as a page draws: 4,000 characters, some three pages of a book, and more than
/// anybody says in one breath. A file may hold a line of any length, and to lay one out of megabytes
/// would hold the app up. A first guess. Twice as many code points at the most, since one character
/// may have any number of them.
func drawn(_ text: String) -> (String, isCut: Bool) {
    let few = Substring(text.unicodeScalars.prefix(8000))
    let end = few.index(few.startIndex, offsetBy: 4000, limitedBy: few.endIndex) ?? few.endIndex
    return end < text.endIndex ? (text[..<end] + "…", true) : (text, false)
}

extension ListedCall {
    /// What stands beside the name on the call's page: "Today, 15:40 · 11 min".
    public func when(now: Date = Date(), calendar: Calendar = .current, locale: Locale = CallDay.dateLocale) -> String {
        [started.map { callDay($0, now: now, calendar: calendar, locale: locale) }, lasted.flatMap(Self.length)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

extension CallInHand {
    public func when(now: Date = Date(), calendar: Calendar = .current, locale: Locale = CallDay.dateLocale) -> String {
        [callDay(started, now: now, calendar: calendar, locale: locale), outcome == nil ? nil : lasted.flatMap(ListedCall.length)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

private func callDay(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
    CallDay.title(of: date, now: now, calendar: calendar, locale: locale) + ", " + HistoryFormat.clock(date, calendar: calendar)
}

/// A moment in a recording as its page writes it: "04:12", and "1:04:12" past the hour. The second
/// it is in, not the nearest, so that it agrees with the lines'.
public func playedTime(_ seconds: TimeInterval) -> String {
    let seconds = Int(max(0, seconds))
    return seconds < 3600 ? String(format: "%02d:%02d", seconds / 60, seconds % 60)
        : String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
}

/// The same in words, for VoiceOver: "4 minutes, 12 seconds".
public func spokenTime(_ seconds: TimeInterval) -> String {
    Duration.seconds(Int(max(0, seconds))).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide).locale(uiLocale))
}

// MARK: - Where the recording is

/// What there is of a call's recording.
public enum CallRecording: Equatable, Sendable {
    /// The file as it was found: another size or time is another recording, to be read again.
    public struct File: Equatable, Sendable {
        public var url: URL
        public var length: TimeInterval
        var size: Int64
        var changed: TimeInterval
    }

    case there(File)
    /// A cloud keeps it and this Mac does not have it.
    case notDownloaded(URL)
    /// The note names one that is not there.
    case missing
    /// It is there, and nothing on this Mac plays it.
    case unplayable
    /// A final note that names none: it was not kept.
    case notKept
    /// A note that names none and is not final, so one may still come.
    case notYet

    /// Where a link in a note at `note` may lead: from the note's own folder, as the Markdown and
    /// plain styles write it and Obsidian's for a file beside the note; and, since Obsidian's link
    /// is the bare name, among the attachments there.
    static func places(of link: String, from note: URL) -> [URL] {
        let (path, isBare) = path(of: link), folder = note.deletingLastPathComponent()
        return ([path] + (isBare ? [NotePlaces.attachmentsFolder + "/" + (path as NSString).lastPathComponent] : [])).map { place($0, in: folder) }
    }

    /// The same in the vault the notes folder is in: where the user's own setting puts attachments,
    /// and, for a link that Obsidian wrote with its path, from the vault's top. Obsidian would look
    /// through the whole vault; a file moved further than this is not where the note says.
    static func places(of link: String, inVault vault: URL, attachments: URL) -> [URL] {
        let (path, isBare) = path(of: link)
        return isBare ? [place((path as NSString).lastPathComponent, in: attachments), place(path, in: vault)] : []
    }

    /// The folder Obsidian puts a note's attachments in. `settings` is the vault's `app.json`, whose
    /// `attachmentFolderPath` is a path from the vault's top, or from the note's own folder where it
    /// begins with `./`, and the vault's top when it is absent or empty. Obsidian documents none of
    /// this: it is what its forum and a parser of that file say (read 2026-12-18).
    static func attachments(ofVault vault: URL, settings: Data?, note: URL) -> URL {
        let read = settings.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let path = read?["attachmentFolderPath"] as? String ?? ""
        return place(path.hasPrefix("/") ? String(path.dropFirst()) : path, in: path.hasPrefix("./") ? note.deletingLastPathComponent() : vault)
    }

    /// `[[name|shown as]]` and `[[name#part]]`: no file the app names has either character.
    private static func path(of link: String) -> (String, isBare: Bool) {
        let name = NoteName.name(of: link)
        return name == link ? (link, false) : (String(name.prefix { $0 != "|" && $0 != "#" }), true)
    }

    private static func place(_ path: String, in folder: URL) -> URL {
        path.isEmpty ? folder.standardizedFileURL : URL(fileURLWithPath: path, relativeTo: folder).standardizedFileURL
    }
}

/// The disk as a call's page asks it, all of it off the main thread (`Notetaker.answer`). What a
/// cloud keeps and this Mac does not have is never opened but by `fetch`, since opening it fetches
/// it. A test stands in for the two that need a cloud.
struct CallPageDisk: Sendable {
    var isInCloud: @Sendable (stat) -> Bool = { $0.st_flags & UInt32(SF_DATALESS) != 0 }
    /// Returns once the file is on this Mac: whoever keeps it downloads it before the first byte.
    var fetch: @Sendable (URL) throws -> Void = { url in
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        _ = try file.read(upToCount: 1)
    }

    enum Answer: Equatable {
        case note(CallPageNote, CallRecording)
        case notDownloaded
        /// Nothing there, or no call's note, or another call's.
        case gone
        /// There, and not to be read.
        case unreadable
    }

    private enum Look {
        case none, inCloud
        case file(stat)
    }

    /// `isInside` judges the folder a file is really in, links resolved.
    private func look(_ url: URL, isInside: (String) -> Bool = { _ in true }) -> Look {
        var info = stat()
        let folder = url.deletingLastPathComponent().path
        // The folder first: to look into one that is in a cloud fetches its names.
        guard let real = Self.real(folder), isInside(real) else { return .none }
        if stat(folder, &info) == 0, isInCloud(info) { return .inCloud }
        // The file may be a link itself.
        guard let file = Self.real(url.path), isInside((file as NSString).deletingLastPathComponent),
              stat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .none }
        return isInCloud(info) ? .inCloud : .file(info)
    }

    /// Nil for what is not there.
    private static func real(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// How large a note is read, in bytes: 16 MB, some 80,000 lines. A first guess.
    private static let most = 16 << 20

    /// `root` is the folder a recording may be in: the notes folder, or the one a note waits in.
    func read(_ call: UUID, at url: URL, in root: URL, isWaiting: Bool, yourName: String) -> Answer {
        switch look(url) {
        case .none: return .gone
        case .inCloud: return .notDownloaded
        case .file(let info): if info.st_size > Self.most { return .unreadable }
        }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { return .unreadable }
        guard let note = CallPageNote(text, at: url, isWaiting: isWaiting, yourName: yourName), note.call.call == call else { return .gone }
        return .note(note, recording(of: note, in: root))
    }

    /// A note says where its recording is, and anybody may have written the note: what is not really
    /// in the notes folder, or where the vault around it keeps attachments, is not where it may say.
    private func recording(of note: CallPageNote, in root: URL) -> CallRecording {
        guard let link = note.audio else { return note.call.state == .final ? .notKept : .notYet }
        guard let inside = Self.real(root.path) else { return .missing }
        func isInside(_ folder: String) -> Bool { folder == inside || folder.hasPrefix(inside + "/") }
        let there = recording(at: CallRecording.places(of: link, from: note.call.note), isInside: isInside)
        // Looked for last: the setting is in a file above the folder the user chose, and macOS may ask
        // them about that one.
        guard there == nil, !note.call.isWaiting, let vault = NoteStyle.vault(of: root, isDirectory: Self.isDirectory) else { return there ?? .missing }
        let attachments = CallRecording.attachments(ofVault: vault, settings: settings(ofVault: vault), note: note.call.note)
        // The setting may be another's, in a vault that is shared: it counts only inside the vault.
        guard let kept = Self.real(attachments.path), let top = Self.real(vault.path), kept == top || kept.hasPrefix(top + "/") else { return .missing }
        return recording(at: CallRecording.places(of: link, inVault: vault, attachments: attachments)) { isInside($0) || $0 == kept } ?? .missing
    }

    private func settings(ofVault vault: URL) -> Data? {
        let url = vault.appendingPathComponent(".obsidian/app.json")
        guard case .file(let info) = look(url), info.st_size < 1 << 20 else { return nil }
        return try? Data(contentsOf: url)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// The first of these that there is.
    private func recording(at places: [URL], isInside: (String) -> Bool) -> CallRecording? {
        for url in places {
            switch look(url, isInside: isInside) {
            case .none: continue
            case .inCloud: return .notDownloaded(url)
            case .file(let info):
                guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return .unplayable }
                return .there(CallRecording.File(
                    url: url, length: Double(file.length) / file.processingFormat.sampleRate, size: info.st_size,
                    changed: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9))
            }
        }
        return nil
    }
}
