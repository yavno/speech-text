// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - From a closed journal to the kept file and the note

/// What became of a call once its recording ended, or of a journal found at launch.
public struct CallOutcome: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// The note is `final` and the journal is gone.
        case final
        /// The note is `live`, its audio kept; `Notetaker.finish` makes it final.
        case live
        /// The journal still holds the call's audio, whole: the file or the note could not be
        /// made, or the disk did not take the stop that lets the audio go. `Notetaker.recover`
        /// tries again, at the next launch or when asked.
        case unsaved(CallTrouble)
        /// The journal was left as it is: a later version's, or one whose start cannot be read.
        case leftAlone
    }

    public var id: UUID
    public var state: State
    public var note: URL?
    /// The kept file; nil when there is none.
    public var audio: URL?
    /// The note is under Application Support, waiting to be moved (`Notetaker.move`): no notes
    /// folder was chosen, or the note could not be written there.
    public var waits = false
    /// What stopped the recording, when it was not asked to stop.
    public var trouble: CallTrouble?
}

/// What becomes of a closed journal: the kept file, the note, the stop record, the journal's
/// end. A stop and a recovery at launch are the same steps in the same order, each of which can
/// be made again over what a crash left of it (docs/decisions.md › A stop and a recovery are one
/// path).
struct CallKeeping: Sendable {
    /// The notetaker's folder under Application Support, on the local disk.
    var support: URL
    /// The notes folder's choices; the *Audio* one is the journal's, whatever is passed here.
    var choices: NoteChoices
    var encoder: CallAudioEncoder

    /// The places between two steps, so that a test can look at the disk at each.
    enum Step: CaseIterable, Sendable {
        case noteWritten, encoded, staged, kept, linked, stopped, emptied, finalWritten
    }
    var reached: @Sendable (Step) -> Void = { _ in }

    /// How far the kept file's length may be from the recording's, in samples: 0.2 s. An AAC
    /// encoder adds up to 2,112 samples before the sound and fills its last packet of 1,024, and
    /// a decoder that does not take them off reports up to 3,135 more. A starting point: the
    /// encoder's own slice measures what its files read back as.
    static let tolerance = CallJournal.sampleRate / 5

    // MARK: Folders

    var journals: URL { support.appendingPathComponent("Journals", isDirectory: true) }
    var waiting: URL { support.appendingPathComponent("Waiting", isDirectory: true) }

    func journal(_ id: UUID) -> URL { journals.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true) }
    func waiting(_ id: UUID) -> URL { waiting.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true) }

    /// Where a call's note and audio are: in the notes folder, or waiting in a folder of the
    /// call's own.
    struct Home {
        var root: URL
        var places: NotePlaces
        var waits: Bool

        var note: URL { root.appendingPathComponent(places.note, isDirectory: false) }
        var audio: URL? { places.audio.map { root.appendingPathComponent($0, isDirectory: false) } }
    }

    /// A call whose note waits keeps it there until a person moves it, even if its folder comes
    /// back: the app offers the move, and a note that moved by itself would leave two behind.
    private func home(of start: CallJournalStart) -> Home {
        let waits = waitingHome(of: start)
        guard let folder = start.folder, let note = start.note, !isFile(waits.note) else { return waits }
        return Home(root: folder, places: NotePlaces(note: note, audio: start.audio), waits: false)
    }

    private func waitingHome(of start: CallJournalStart) -> Home {
        let path = start.note ?? NotePlaces(started: start.started, app: start.app, title: start.title, choices: choices) { _ in false }.note
        return Home(root: waiting(start.id), places: NotePlaces(note: (path as NSString).lastPathComponent, audio: start.audio), waits: true)
    }

    // MARK: The steps

    /// Takes a closed journal as far as it goes. `recovering` is a journal found at launch: its
    /// note ends `live`, where an ordinary stop's ends `final`. Nil for a journal that held
    /// nothing at all, which is deleted.
    func settle(_ directory: URL, id: UUID, recovering: Bool) async -> CallOutcome? {
        var outcome = CallOutcome(id: id, state: .leftAlone)
        guard var replay = try? CallJournal.replay(directory: directory) else {
            // A crash while the journal was being made or deleted. Only an empty folder goes.
            return rmdir(directory.path) == 0 ? nil : outcome
        }
        guard let start = replay.start else {
            guard replay.laterFormat == nil, replay.recordBytes == 0, replay.samples.values.allSatisfy({ $0 == 0 }) else { return outcome }
            try? remove(directory)
            return nil
        }
        do {
            if replay.stop == .none {
                try await keep(directory, &replay)
            } else {
                // It may be a stop that was written and never reached the disk, and the journal's
                // audio goes on the strength of it: `stopped` says the disk holds it now.
                do { try CallJournal.stop(directory, audio: nil) } catch CallJournalError.stopped {}
            }
        } catch {
            let home = home(of: start)
            let trouble = (error as? Failed)?.trouble ?? CallTrouble(writing: error)
            dlog("Notetaker", "a call is still owed by its journal: \(trouble), \(logged(error))", level: .error)
            return CallOutcome(id: id, state: .unsaved(trouble), note: isFile(home.note) ? home.note : nil, waits: home.waits)
        }
        empty(directory)
        reached(.emptied)

        let home = home(of: start)
        outcome.state = .live
        outcome.note = isFile(home.note) ? home.note : nil
        outcome.waits = home.waits
        if case .kept(let audio) = replay.stop { outcome.audio = audio }
        // A call with no file has nothing left to wait for. One whose audio goes once the note
        // is final waits for a person even after an ordinary stop: until there is a transcript,
        // its audio is all there is of it. A note that says `final` already is one whose
        // journal a crash kept from going.
        let finishes = replay.stop == .notKept || (!recovering && start.audio != .deleteWhenFinal) || isFinal(home.note, id: id)
        guard finishes else { return outcome }
        do {
            try finish(directory, replay)
            outcome.state = .final
            if start.audio == .deleteWhenFinal { outcome.audio = nil }
        } catch {
            dlog("Notetaker", "a note could not be made final: \(logged(error))", level: .error)
        }
        return outcome
    }

    private struct Failed: Error { var trouble: CallTrouble }

    /// From a journal with no stop to one with its stop. The journal's audio is only read here,
    /// so whatever fails, and wherever, leaves the call whole in it.
    private func keep(_ directory: URL, _ replay: inout CallJournalReplay) async throws {
        let start = replay.start!
        let samples = replay.samples.values.max() ?? 0
        if replay.ended == nil { replay.ended = ended(directory, start, samples: samples) }
        let silent = samples > 0 ? CallTrack.allCases.filter { isSilent(CallJournal.url(of: $0, in: directory)) } : []
        let tracks = silent.isEmpty ? nil : CallTrack.allCases.filter { !silent.contains($0) }.map(\.rawValue)

        try write(replay, status: .live, audio: false, tracks: tracks)
        reached(.noteWritten)

        var audio: URL?
        if samples > 0, start.audio != .doNotKeep {
            let encoded = encodedURL(in: directory)
            try await encode(CallTracks(microphone: CallJournal.url(of: .microphone, in: directory),
                                        call: CallJournal.url(of: .call, in: directory), samples: samples), to: encoded)
            reached(.encoded)
            audio = try place(encoded, directory, replay, tracks: tracks)
            reached(.linked)
        }
        try CallJournal.stop(directory, audio: audio)
        replay.stop = audio.map { .kept($0) } ?? .notKept
        reached(.stopped)
    }

    private func encode(_ tracks: CallTracks, to url: URL) async throws {
        let file: CallAudioFile
        do {
            try await encoder.encode(tracks, to: url)
            file = try await encoder.read(url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            dlog("Notetaker", "the encoder failed: \(logged(error))", level: .error)
            throw Failed(trouble: CallTrouble.isDiskFull(error as NSError) ? .diskFull : .encoderFailed)
        }
        guard file.channels == 2, file.samples > 0, abs(file.samples - tracks.samples) <= Self.tolerance else {
            try? FileManager.default.removeItem(at: url)
            dlog("Notetaker", "the encoded file is not the recording: \(file.channels) channels, \(file.samples) samples of \(tracks.samples)", level: .error)
            throw Failed(trouble: .wrongFile)
        }
    }

    /// Puts the checked file where the *Audio* choice says and names it in the note. When the
    /// folder takes one but not the other, both go to wait, together.
    private func place(_ encoded: URL, _ directory: URL, _ replay: CallJournalReplay, tracks: [String]?) throws -> URL {
        let start = replay.start!
        if start.audio == .deleteWhenFinal {
            // Never in the notes folder: it stays in the journal's, and goes with it.
            let kept = directory.appendingPathComponent("audio.m4a", isDirectory: false)
            try replace(kept, with: encoded)
            reached(.kept)
            return kept
        }
        let first = home(of: start)
        if !first.waits {
            var copied = false
            do {
                try reachable(first)
                try copy(encoded, to: first.audio!, id: start.id)
                copied = true
                reached(.kept)
                try write(note(replay, status: .live, home: first, audio: true, tracks: tracks), to: first)
                return first.audio!
            } catch {
                dlog("Notetaker", "the notes folder did not take the call, it waits: \(logged(error))", level: .error)
                if copied { try? FileManager.default.removeItem(at: first.audio!) }
                let waits = waitingHome(of: start)
                try write(note(replay, status: .live, home: waits, audio: false, tracks: tracks), to: waits)
            }
        }
        let waits = waitingHome(of: start)
        try copy(encoded, to: waits.audio!, id: start.id)
        reached(.kept)
        try write(note(replay, status: .live, home: waits, audio: true, tracks: tracks), to: waits)
        return waits.audio!
    }

    /// Deletes what the stop record says is kept elsewhere: the journal's audio, and the
    /// encoder's file it was copied from.
    private func empty(_ directory: URL) {
        for url in CallTrack.allCases.map({ CallJournal.url(of: $0, in: directory) }) + [encodedURL(in: directory)] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Writes the note `final` and deletes the journal, its lines with it: they are other
    /// people's words, and from here the note is the truth. The note is written where it is or
    /// not at all, since a copy elsewhere would be a second truth.
    func finish(_ directory: URL, _ replay: CallJournalReplay) throws {
        let start = replay.start!, home = home(of: start)
        if !isFinal(home.note, id: start.id) {
            var kept = false
            if case .kept = replay.stop { kept = true }
            try write(note(replay, status: .final, home: home, audio: kept, tracks: nil), to: home)
        }
        reached(.finalWritten)
        try remove(directory)
    }

    /// The records go last: a folder left half deleted still says whose audio it holds.
    private func remove(_ directory: URL) throws {
        let files = FileManager.default
        empty(directory)
        try? files.removeItem(at: directory.appendingPathComponent("audio.m4a", isDirectory: false))
        try files.removeItem(at: directory)
    }

    private func encodedURL(in directory: URL) -> URL { directory.appendingPathComponent("encoded.m4a", isDirectory: false) }

    /// When a call with no record of its end was last written to: the files' own times, since
    /// the length of the audio leaves out every pause. Never before the audio says.
    private func ended(_ directory: URL, _ start: CallJournalStart, samples: Int) -> Date {
        let times = CallTrack.allCases.compactMap {
            try? FileManager.default.attributesOfItem(atPath: CallJournal.url(of: $0, in: directory).path)[.modificationDate] as? Date
        }
        let least = start.started.date.addingTimeInterval(CallTimeline.time(ofFrame: samples))
        return max(samples > 0 ? times.max() ?? least : least, least)
    }

    /// Whether a track holds nothing but zeros, which is what a tap without its permission
    /// gives, and a track whose capture never started.
    private func isSilent(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? file.close() }
        while let bytes = try? file.read(upToCount: 1 << 20), !bytes.isEmpty {
            // All one byte, and that one zero.
            let silent = bytes.withUnsafeBytes { $0[0] == 0 && memcmp($0.baseAddress!, $0.baseAddress! + 1, $0.count - 1) == 0 }
            if !silent { return false }
        }
        return true
    }

    // MARK: The note

    /// Writes the call's note at its home, or where it waits when its home does not take it: the
    /// folder is not there, the write fails, or the file there is not this call's open note.
    @discardableResult
    func write(_ replay: CallJournalReplay, status: NoteStatus, audio: Bool, tracks: [String]? = nil) throws -> Home {
        let start = replay.start!, home = home(of: start)
        do {
            try write(note(replay, status: status, home: home, audio: audio, tracks: tracks), to: home)
            return home
        } catch where !home.waits {
            dlog("Notetaker", "the notes folder did not take the note, it waits: \(logged(error))", level: .error)
            let waits = waitingHome(of: start)
            try write(note(replay, status: status, home: waits, audio: audio, tracks: tracks), to: waits)
            return waits
        }
    }

    private func write(_ note: (CallNote, NoteWords), to home: Home) throws {
        if home.waits {
            try FileManager.default.createDirectory(at: home.root, withIntermediateDirectories: true)
        } else {
            try reachable(home)
        }
        var (note, words) = note
        let existing = try text(home.note)
        // A note that is there keeps its other sections: the session has nothing to put in them.
        if existing?.isEmpty == false { note.sections = note.sections.filter { $0.key == .transcript } }
        let written = try note.written(over: existing, words: words, choices: choices)
        guard written != existing else { return }
        try save(written, to: home.note)
    }

    private func note(_ replay: CallJournalReplay, status: NoteStatus, home: Home, audio: Bool, tracks: [String]?) -> (CallNote, NoteWords) {
        let start = replay.start!, lines = replay.lines
        let words = words(lines)
        let link = audio ? home.places.audioLink(style: choices.style) : nil
        var sections = Dictionary(uniqueKeysWithValues: NoteSection.allCases.map { ($0, "") })
        sections[.transcript] = NoteLine.transcript(
            NoteLine.lines(lines, names: replay.speakerNames, choices: choices, words: words), audio: link?.body)
        let note = CallNote(
            id: start.id, status: status, app: start.app, title: start.title, started: start.started,
            ended: replay.ended.map { NoteDate(date: $0, secondsFromGMT: start.started.secondsFromGMT) },
            participants: participants(replay), languages: languages(lines), audio: link?.frontMatter, tracks: tracks, sections: sections)
        return (note, words)
    }

    private func words(_ lines: [CallLine]) -> NoteWords {
        NoteWords(language: NoteWords.language(forCall: NoteWords.callLanguage(named: [], lines: lines)))
    }

    private func participants(_ replay: CallJournalReplay) -> [String]? {
        replay.lines.isEmpty ? nil
            : NoteName.participants(replay.lines, names: replay.speakerNames, choices: choices, words: words(replay.lines))
    }

    /// What the lines are in, the most spoken first.
    private func languages(_ lines: [CallLine]) -> [String]? {
        var left = lines.filter { $0.language != nil }
        var languages: [String] = []
        while let next = NoteWords.callLanguage(named: [], lines: left) {
            languages.append(next)
            left.removeAll { $0.language == next }
        }
        return languages.isEmpty ? nil : languages
    }

    private func isFinal(_ url: URL, id: UUID) -> Bool {
        // The word itself: `NoteReading.status` calls final whatever it cannot read, which is
        // right for a note the app must not write over and wrong for a journal it may delete.
        guard let reading = (try? text(url)).map(NoteReading.init) else { return false }
        return reading.id == id && reading.frontMatter.text("status") == NoteStatus.final.rawValue
    }

    // MARK: A waiting note, moved

    /// The note that waits in a call's folder.
    func waitingNote(_ id: UUID) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: waiting(id).path)) ?? []
        return files.sorted().first { $0.hasSuffix(".md") }.map { waiting(id).appendingPathComponent($0, isDirectory: false) }
    }

    /// Moves a waiting note and its audio into `folder`, under the names and with the links they
    /// would have had there. A note of the same call that the folder still holds, from before it
    /// went out of reach, is written over, unless the waiting one holds words of the user's that
    /// it lacks; then, as for any name taken, this one gets " 2". Copies first and deletes last,
    /// so a crash leaves the note where it waited, and the move can be made again.
    func move(_ id: UUID, to folder: URL) throws -> URL {
        guard let source = waitingNote(id), let text = try text(source) else { throw CocoaError(.fileNoSuchFile) }
        guard let note = NoteReading(text).note, note.id == id, let started = note.started else { throw NoteWriteRefusal.notACallNote }
        let directory = journal(id)
        let replay = (try? CallJournal.replay(directory: directory)).flatMap { $0.start == nil ? nil : $0 }

        // The audio where it waits, and the choice that put it there.
        let kinds = (replay?.start).map { [$0.audio] } ?? NoteAudio.allCases
        let found = kinds.lazy.map { (choice: $0, places: NotePlaces(note: source.lastPathComponent, audio: $0)) }
            .first { found in found.places.audio.map { isFile(waiting(id).appendingPathComponent($0)) } ?? false }
        let audio = found.map { waiting(id).appendingPathComponent($0.places.audio!) }
        var choices = choices
        choices.audio = replay?.start?.audio ?? found?.choice ?? .doNotKeep

        func moved(to places: NotePlaces, over base: String) throws -> String {
            var note = note
            if let participants = replay.flatMap(participants) { note.participants = participants }
            if let found, let link = places.audioLink(style: choices.style) {
                note.audio = link.frontMatter
                if let transcript = note.sections[.transcript] {
                    let old = Set(NoteStyle.allCases.compactMap { found.places.audioLink(style: $0)?.body })
                    var rest = transcript.components(separatedBy: "\n")
                    if let first = rest.first, old.contains(first) { rest = Array(rest.dropFirst().drop { $0.isEmpty }) }
                    note.sections[.transcript] = [link.body, rest.joined(separator: "\n")].compactMap { $0 }
                        .filter { !$0.isEmpty }.joined(separator: "\n\n")
                }
            }
            return try note.written(over: base, words: words(replay?.lines ?? []), choices: choices, askedByUser: true)
        }

        // The text of this call's note at a path in the folder, when the write can be made over it.
        func ours(_ path: String) -> String? {
            let places = NotePlaces(note: path, audio: choices.audio)
            guard let there = try? self.text(folder.appendingPathComponent(path)), NoteReading(there).id == id,
                  (try? moved(to: places, over: there)) != nil else { return nil }
            if NoteReading(there).status == .final {
                // Final is the truth, so only what an interrupted move wrote.
                return (try? moved(to: places, over: text)) == there ? there : nil
            }
            let words = NoteText(text).usersText
            return words.isEmpty || words == NoteText(there).usersText ? there : nil
        }
        var base: String?
        let places = NotePlaces(started: started, app: note.app ?? "", title: note.title, choices: choices) { path in
            let url = folder.appendingPathComponent(path)
            if path.hasSuffix(".md") {
                base = ours(path)
                return base == nil && exists(url)
            }
            // Audio under the name of this call's note is this call's.
            return base == nil && exists(url) && !(audio.map { FileManager.default.contentsEqual(atPath: $0.path, andPath: url.path) } ?? false)
        }
        let home = Home(root: folder, places: places, waits: false)
        try reachable(home)
        if let audio { try copy(audio, to: home.audio!, id: id) }
        try save(moved(to: places, over: base ?? text), to: home.note)
        if replay != nil { try CallJournal.moved(directory, folder: folder, note: places.note, audio: audio == nil ? nil : home.audio) }

        for file in [audio, source].compactMap({ $0 }) { try FileManager.default.removeItem(at: file) }
        // Whatever else is in there is not the app's to delete, and a folder that is not empty stays.
        if let audio, audio.deletingLastPathComponent() != waiting(id) { rmdir(audio.deletingLastPathComponent().path) }
        rmdir(waiting(id).path)
        return home.note
    }

    // MARK: Files

    /// The notes folder itself is never made: at the path of a drive that is unplugged or a
    /// cloud folder not mounted, that would be another folder, which hides the real one's
    /// absence and is hidden by its return.
    private func reachable(_ home: Home) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: home.root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CocoaError(.fileNoSuchFile)
        }
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func isFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    /// A file's text, nil when there is no file. One that is there and cannot be read, or is
    /// not UTF-8, throws: taken for no file, it would be written over.
    private func text(_ url: URL) throws -> String? {
        guard exists(url) else { return nil }
        let data = try Data(contentsOf: url)
        let text = String(decoding: data, as: UTF8.self)
        guard text.utf8.elementsEqual(data) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return text
    }

    private func save(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    /// Copies a file into a folder that may be on another volume: whole under a name of its own
    /// first, its size checked and its bytes on the disk, then given its name in one step over
    /// what an unfinished stop left there. What is deleted next is the only other copy.
    private func copy(_ file: URL, to url: URL, id: UUID) throws {
        let files = FileManager.default
        let folder = url.deletingLastPathComponent()
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let staged = folder.appendingPathComponent(".\(id.uuidString.lowercased()).partial", isDirectory: false)
        try? files.removeItem(at: staged)
        do {
            try files.copyItem(at: file, to: staged)
            func size(_ url: URL) throws -> NSNumber? { try files.attributesOfItem(atPath: url.path)[.size] as? NSNumber }
            guard try size(staged) == size(file) else { throw CocoaError(.fileWriteUnknown) }
            reached(.staged)
            try replace(url, with: staged)
        } catch {
            try? files.removeItem(at: staged)
            throw error
        }
    }

    private func replace(_ url: URL, with file: URL) throws {
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        try handle.synchronize()
        guard rename(file.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

extension NoteText {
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
}
