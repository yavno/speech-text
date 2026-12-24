// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - From a closed journal to the kept file and the note

/// What became of a call once its recording ended, or of a journal found at launch.
public struct CallOutcome: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// The note is `final` and the journal is gone.
        case final
        /// The call's audio is kept and its journal with it, and the note is `live`, or was made
        /// final by hand: `Notetaker.finish` ends both.
        case live
        /// The journal still holds the call's audio: the file or the note could not be made, the
        /// disk did not take the stop that lets the audio go, or the kept file is not, or cannot
        /// be seen to be, the one that was checked. `Notetaker.recover` tries again, at the next
        /// launch or when asked.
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
    /// The note is `live` for its summary alone, which is to be made now (`Notetaker.awaitsSummary`).
    public var awaitsSummary = false
    /// What went wrong with the recording itself (`CallSession.trouble`).
    public var trouble: CallTrouble?

    /// Whether the note, once the call is saved, goes by itself into the notes folder there is
    /// now: when it waited for nothing but a folder, none being chosen as the call began. One that
    /// waits because a folder was away stays until the user moves it.
    public func goes(into folder: URL?, chosenAtStart: URL?) -> Bool {
        waits && folder != nil && chosenAtStart == nil && (state == .final || state == .live)
    }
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
    /// False for a call found at launch that nobody may transcribe now. Its note says so, as that of
    /// a call that began with no engine does: an empty transcript would say that nobody spoke.
    var isTranscribed = true

    /// The places between two steps, so that a test can look at the disk at each.
    enum Step: CaseIterable, Sendable {
        case noteWritten, encoded, staged, kept, linked, stopping, stopped, emptying, emptied, finalWritten
        // Of a move: the audio is in the folder under the name chosen; so is the note; the journal,
        // if there is one, says so; the waiting audio is marked; the waiting note is deleted; and
        // its audio is.
        case audioMoved, noteMoved, moveRecorded, moveMarked, movedNoteDeleted, movedAudioDeleted
    }
    var reached: @Sendable (Step) -> Void = { _ in }
    /// Between the look that found a note's name free and the claim of it.
    var beforeClaim: @Sendable () -> Void = {}
    /// After a claim that failed, before the next look.
    var nameLost: @Sendable () -> Void = {}
    /// What the call's note is called now, without its extension, when that is not what its journal
    /// says (`renamed`).
    var noteName: String?

    /// How loud, of 32,768, a channel with no sound of its own may read back: 27, -62 dB. Stereo
    /// AAC codes the two channels together, so a loud one leaves a little of itself in one that
    /// was handed nothing but zeros: 14 at the most, from clicks at half of full scale, over
    /// clicks, tones, noise, bursts, square waves, an offset and generated speech at every level
    /// (64 kbit/s, macOS 27.0.1, 2026-12-15). Were only zeros taken for silence, a call's track
    /// lost beside a loud microphone would pass for one that was heard.
    static let leak: Int16 = 27

    /// How loud, of 32,768, a track has to be somewhere before a channel that reads back with no
    /// sound is refused for it: 104, -50 dB. What AAC takes away altogether is a click of one
    /// sample: the loudest that came back as nothing was 44, and one of 104 came back as 53 or
    /// more at each of 300 places, beside silence, noise and a tone. Anything longer than a click
    /// keeps its level down to 2 (the same run as `leak`).
    static let audible: Int16 = 104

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
        var places = NotePlaces(note: note, audio: start.audio)
        // The audio keeps the name the call gave it: a note that was renamed still links that.
        if let noteName { places.name = noteName }
        return Home(root: folder, places: places, waits: false)
    }

    /// What its user has renamed the call's note to: a note is addressed by its id, not by its
    /// path. Looked for where the journal's path has no note of this call, among the notes beside
    /// it and no further, until `end`. Nil when it is where it was, when it waits, and when it is
    /// not found: one moved elsewhere is written again under its first name, and so is one that was
    /// deleted, where that has not ended the call (`isForgotten`).
    ///
    /// The file that changed last is looked into first, since a rename is a change of the file: so a
    /// folder of thousands is not read through, and of two copies it is the one in use.
    func renamed(_ start: CallJournalStart, by end: DispatchTime) -> String? {
        let home = home(of: start)
        guard !home.waits, !isNote(home.note, of: start.id) else { return nil }
        return note(of: start.id, in: home.note.deletingLastPathComponent(), by: end)?.deletingPathExtension().lastPathComponent
    }

    /// The note of a call in a folder, whatever it is called.
    private func note(of id: UUID, in folder: URL, by end: DispatchTime) -> URL? {
        var notes: [(url: URL, changed: TimeInterval)] = []
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where !name.hasPrefix(".") && (name as NSString).pathExtension.lowercased() == "md" {
            guard DispatchTime.now() < end else { return nil }
            let url = folder.appendingPathComponent(name, isDirectory: false)
            var info = stat()
            guard lstat(url.path, &info) == 0 else { continue }
            notes.append((url, TimeInterval(info.st_ctimespec.tv_sec) + TimeInterval(info.st_ctimespec.tv_nsec) / 1e9))
        }
        for (url, _) in notes.sorted(by: { $0.changed > $1.changed }) {
            guard DispatchTime.now() < end else { return nil }
            if isNote(url, of: id) { return url }
        }
        return nil
    }

    /// Whether the folder the call's note goes into is there: with it away a save would make a second
    /// note, to wait on this Mac. One that was deleted is written again, as by any save.
    func isInReach(_ start: CallJournalStart) -> Bool { isDirectory(home(of: start).root) }

    /// Whether a file is the note of that call, from its front matter. One that a cloud has and this
    /// Mac has not is not opened, which would fetch it, nor is a pipe, which would never answer.
    private func isNote(_ url: URL, of id: UUID) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_flags & UInt32(SF_DATALESS) == 0 else { return false }
        return CallFolderScan.head(of: url.path).map(NoteReading.init)?.id == id
    }

    private func waitingHome(of start: CallJournalStart) -> Home {
        let path = start.note ?? NotePlaces(started: start.started, app: start.app, title: start.title, choices: choices) { _ in false }.note
        return Home(root: waiting(start.id), places: NotePlaces(note: (path as NSString).lastPathComponent, audio: start.audio), waits: true)
    }

    // MARK: The steps

    /// Takes a closed journal as far as it goes. `recovering` is a journal found at launch: its
    /// note ends `live`, where an ordinary stop's ends `final`. Nil for a journal that held
    /// nothing at all, which is deleted.
    ///
    /// With lines `toCome` it goes as far as the kept file and a `live` note that names it, and no
    /// further: they are made from the journal's audio and added to its records, and the stop is the
    /// last of those. Taken again with them `allIn`, it goes on.
    ///
    /// `summarizes` is whether a call gets a summary by itself now. One that has words, and none yet,
    /// is left `live` for it, with its journal and the mark in that (`summaryMark`), so that a launch
    /// after a quit or a crash goes on with it. With no mark nothing is sent by itself: that is a call
    /// from before there were summaries, or one whose summary failed.
    func settle(_ directory: URL, id: UUID, recovering: Bool, lines: Lines = .none, summarizes: Bool = false) async -> CallOutcome? {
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
        sweep(start)
        do {
            if replay.stop != .none {
                // It may be a stop that was written and never reached the disk, and the journal's
                // audio goes on the strength of it: `stopped` says the disk holds it now.
                do { try CallJournal.stop(directory, audio: nil) } catch CallJournalError.stopped {}
                switch kept(directory, replay) {
                case .same: break
                case .different where canKeepAgain(directory):
                    dlog("Notetaker", "the file a stop names is not the one that was kept, keeping it again", level: .error)
                    try? FileManager.default.removeItem(at: savedMark(in: directory))
                    try CallJournal.reopen(directory)
                    replay.stop = .none
                case .different: throw Failed(trouble: .wrongFile)
                // A folder that is not there says nothing of the file in it. Kept again now, the
                // call would have two once the folder is back.
                case .outOfReach: throw Failed(trouble: .outOfReach)
                }
            }
            if replay.stop == .none {
                let isClosed = isClosed(directory, replay, lines: lines, recovering: recovering)
                if isClosed {
                    dlog("Notetaker", "the note was made final by hand, \(replay.settled.count) line(s) are not written into it", level: .notice)
                }
                // What becomes of audio that lines are still owed from. With something to
                // transcribe with, whatever is cut and whatever was never heard is done first, and
                // the journal waits for that, a track that cannot be read included: that wins over
                // *Do not keep*, which is for a recording that has been used. With nothing, a call
                // whose file is kept leaves the lines that wait their audio, for a launch that has
                // something; and one that began with *Do not keep* ends here, what waits being what
                // could not be transcribed, since its user asked for the audio not to be kept.
                if lines == .none, start.audio == .doNotKeep {
                    for index in replay.lines.indices where replay.lines[index].missing == .waiting { replay.lines[index].missing = .failed }
                }
                let waits = !isClosed && (lines == .toCome || replay.settled.count < replay.lines.count)
                let audio = try await keep(directory, &replay, stops: !waits, writes: !isClosed)
                if waits {
                    let home = home(of: start)
                    if !home.waits, isFile(home.note) { FileManager.default.createFile(atPath: savedMark(in: directory).path, contents: nil) }
                    return CallOutcome(id: id, state: .live, note: isFile(home.note) ? home.note : nil, audio: audio, waits: home.waits)
                }
            }
            try flush([CallJournal.recordsURL(in: directory)])
            switch kept(directory, replay) {
            case .same: break
            case .different: throw Failed(trouble: .wrongFile)
            case .outOfReach: throw Failed(trouble: .outOfReach)
            }
        } catch {
            let home = home(of: start)
            let trouble = (error as? Failed)?.trouble ?? CallTrouble(writing: error)
            dlog("Notetaker", "a call is still owed by its journal: \(trouble), \(logged(error))", level: .error)
            return CallOutcome(id: id, state: .unsaved(trouble), note: isFile(home.note) ? home.note : nil, waits: home.waits)
        }
        empty(directory)
        reached(.emptied)
        if recovering, dropWithoutNote(id, by: .now() + Notetaker.folderPatience) { return nil }

        let home = home(of: start)
        outcome.state = .live
        outcome.note = isFile(home.note) ? home.note : nil
        outcome.waits = home.waits
        if case .kept(let audio) = replay.stop { outcome.audio = audio }
        // A call with no file has nothing left to wait for. One whose audio goes once the note
        // is final waits for `Notetaker.finish`, which a person asks for, and for nothing else —
        // not a stop, nor a note that says `final`, which its user may have typed: until there is
        // a transcript, that audio is all there is of it. For any other call a note that says so
        // already is one whose journal a crash kept from going, or that its user closed. And a
        // line that could not be transcribed, whatever was tried, leaves the note `live`: the
        // journal says where in the kept file it is, which the note does not, for whoever tries
        // again.
        if summarizes, isFile(summaryMark(in: directory)), outcome.note != nil, replay.settled.contains(where: { $0.missing == nil && !$0.text.isEmpty }),
           !isFinal(home.note, id: id), (try? text(home.note)).map({ CallSummary(in: NoteReading($0)).isEmpty }) == true {
            outcome.awaitsSummary = true
            return outcome
        }
        try? FileManager.default.removeItem(at: summaryMark(in: directory))
        guard (isFinal(home.note, id: id) && start.audio != .deleteWhenFinal) || ((!recovering || replay.stop == .notKept) && isOver(replay))
        else { return outcome }
        do {
            try finish(directory, replay)
            outcome.state = .final
        } catch {
            dlog("Notetaker", "a note could not be made final: \(logged(error))", level: .error)
        }
        return outcome
    }

    /// Whether the app has nothing more to do for a call that has its stop, its summary apart.
    private func isOver(_ replay: CallJournalReplay) -> Bool {
        replay.stop == .notKept || (replay.stop != .none && replay.start?.audio != .deleteWhenFinal && !replay.lines.contains { $0.missing != nil })
    }

    /// Where a call is with its lines when its journal is saved.
    enum Lines {
        /// Nothing makes them, or they were all in before the journal was saved at all.
        case none
        case toCome
        /// The journal was saved while they were to come, and is saved again now that they are in.
        case allIn
    }

    /// Whether the call was saved before, its lines still to come, and its user has made its note
    /// final since. The note is theirs then, as any final one is, and is written no more; nor is
    /// another made for what it lacks. After a crash the save before is known by what it left. A
    /// note that says so at the first save is another matter: the call has nothing else yet, and
    /// what its stop has to say waits, as with any note that does not take it.
    func isClosed(_ directory: URL, _ replay: CallJournalReplay, lines: Lines = .none, recovering: Bool) -> Bool {
        guard let start = replay.start, replay.stop == .none, lines == .allIn || (recovering && replay.ended != nil) else { return false }
        let home = home(of: start)
        guard let note = (try? text(home.note)).map(NoteReading.init), note.id == start.id, note.status == .final else { return false }
        if lines == .allIn { return true }
        return switch start.audio {
        // No file to know it by, but the save wrote when the call ended, which no note of a call
        // under way says.
        case .doNotKeep: note.frontMatter.text("ended") != nil
        case .deleteWhenFinal: isFile(directory.appendingPathComponent("audio.m4a", isDirectory: false))
        case .besideNote, .attachmentsFolder: note.audioFile != nil
        }
    }

    private struct Failed: Error { var trouble: CallTrouble }

    /// From a journal with no stop to one with its stop, or, where that is not to be written yet,
    /// to one whose file is kept. Returns the file. The journal's audio is only read here, so
    /// whatever fails, and wherever, leaves the call whole in it. With `writes` false the note is
    /// left as it is, and so is the call where its file cannot be kept without one.
    private func keep(_ directory: URL, _ replay: inout CallJournalReplay, stops: Bool, writes: Bool) async throws -> URL? {
        let start = replay.start!
        let samples = replay.samples.values.max() ?? 0
        // Every step below can be made again over part of what it made, the deletes after a stop
        // included, so a track may be gone already: its length and its silence say nothing then.
        let isWhole = CallTrack.allCases.allSatisfy { isFile(CallJournal.url(of: $0, in: directory)) }
        // With a track gone and no checked file there is nothing to keep the call from.
        guard start.audio == .doNotKeep || canKeepAgain(directory) else { throw Failed(trouble: .wrongFile) }
        if replay.ended == nil, isWhole { replay.ended = ended(directory, start, samples: samples) }
        let silent = samples > 0 && isWhole ? CallTrack.allCases.filter { isSilent(CallJournal.url(of: $0, in: directory)) } : []
        let tracks = silent.isEmpty ? nil : CallTrack.allCases.filter { !silent.contains($0) }.map(\.rawValue)

        if writes { try write(replay, status: .live, audio: false, tracks: tracks) }
        reached(.noteWritten)

        var audio: URL?
        let encoded = encodedURL(in: directory)
        if samples > 0 || isFile(encoded), start.audio != .doNotKeep {
            // A file under this name has passed its check, whatever stopped the steps after it.
            if !isFile(encoded) {
                try await encode(CallTracks(microphone: CallJournal.url(of: .microphone, in: directory),
                                            call: CallJournal.url(of: .call, in: directory), samples: samples), to: encoded)
            }
            reached(.encoded)
            audio = try place(encoded, directory, replay, tracks: tracks, writes: writes)
            reached(.linked)
        }
        guard stops else { return audio }
        reached(.stopping)
        try CallJournal.stop(directory, audio: audio)
        replay.stop = audio.map { .kept($0) } ?? .notKept
        reached(.stopped)
        return audio
    }

    /// Makes the file that is to be kept, in the journal's folder, and gives it its name there
    /// only once it has been read back and found to be the recording.
    private func encode(_ tracks: CallTracks, to url: URL) async throws {
        let made = url.deletingLastPathComponent().appendingPathComponent("encoding.m4a", isDirectory: false)
        let file: CallAudioFile
        do {
            try await encoder.encode(tracks, to: made)
            file = try await encoder.read(made)
        } catch {
            try? FileManager.default.removeItem(at: made)
            dlog("Notetaker", "the encoder failed: \(logged(error))", level: .error)
            throw Failed(trouble: CallTrouble.isDiskFull(error as NSError) ? .diskFull : .encoderFailed)
        }
        let lost = file.silent.filter { isAudible($0 == .microphone ? tracks.microphone : tracks.call) }
        guard file.channels == 2, file.isWhole(tracks.samples), lost.isEmpty else {
            try? FileManager.default.removeItem(at: made)
            dlog("Notetaker", "the encoded file is not the recording: \(file.channels) channels, \(file.samples) samples, \(file.recorded.valid) recorded, of \(tracks.samples), \(lost.count) silent", level: .error)
            throw Failed(trouble: .wrongFile)
        }
        try flush([made])
        try replace(url, with: made)
    }

    /// Puts the checked file where the *Audio* choice says and names it in the note. When the
    /// folder takes one but not the other, both go to wait, together.
    private func place(_ encoded: URL, _ directory: URL, _ replay: CallJournalReplay, tracks: [String]?, writes: Bool) throws -> URL {
        let start = replay.start!
        if start.audio == .deleteWhenFinal {
            // Never in the notes folder: it stays in the journal's, and goes with it.
            let kept = directory.appendingPathComponent("audio.m4a", isDirectory: false)
            let staged = try stage(encoded, in: directory, id: start.id)
            try replace(kept, with: staged)
            try flush([kept, directory])
            reached(.kept)
            return kept
        }
        let first = home(of: start)
        if !first.waits {
            var put: Put?
            do {
                try reachable(first)
                var made: Put
                if let named = named(first, of: start.id), FileManager.default.contentsEqual(atPath: named.audio!.path, andPath: encoded.path) {
                    // Put there by the save before this one, whatever its user has called it since.
                    made = Put(home: named, isNew: false)
                } else {
                    made = try self.put(encoded, in: first, of: start.id, named: audioFile(in: first.note, of: start.id))
                }
                put = made
                reached(.kept)
                if writes { try write(note(replay, status: .live, home: made.home, audio: true, tracks: tracks), to: made.home) }
                return made.home.audio!
            } catch where writes {
                dlog("Notetaker", "the notes folder did not take the call, it waits: \(logged(error))", level: .error)
                if let put { takeBack(put, like: encoded) }
                let waits = waitingHome(of: start)
                try write(note(replay, status: .live, home: waits, audio: false, tracks: tracks), to: waits)
            }
        }
        let waits = waitingHome(of: start)
        let made = try put(encoded, in: waits, of: start.id, named: audioFile(in: waits.note, of: start.id))
        reached(.kept)
        try write(note(replay, status: .live, home: made.home, audio: true, tracks: tracks), to: made.home)
        return made.home.audio!
    }

    /// What the file a stop names is, beside the one that was checked.
    private enum Kept {
        /// The journal's audio can go: they are the same byte for byte, or the stop names no
        /// file, or the journal has no audio left.
        case same
        /// It is gone, or another file.
        case different
        /// It cannot be looked at, which is no evidence either way.
        case outOfReach
    }

    /// The checked file is in the journal's folder until this has said `same`; a name in a record
    /// is only what was true when it was written, and the file may have been deleted since, or
    /// never have reached the disk.
    private func kept(_ directory: URL, _ replay: CallJournalReplay) -> Kept {
        guard case .kept(let audio) = replay.stop else { return .same }
        let encoded = encodedURL(in: directory)
        guard isFile(encoded) || CallTrack.allCases.contains(where: { exists(CallJournal.url(of: $0, in: directory)) }) else { return .same }
        let file = open(audio.path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else {
            guard [ENOENT, ENOTDIR].contains(errno) else { return .outOfReach }
            // Under the notes folder it is gone only if that folder is there without it.
            guard let folder = replay.start?.folder, isUnder(folder, audio) else { return .different }
            return isDirectory(folder) ? .different : .outOfReach
        }
        close(file)
        return isFile(encoded) && FileManager.default.contentsEqual(atPath: encoded.path, andPath: audio.path) ? .same : .different
    }

    private func isUnder(_ folder: URL, _ file: URL) -> Bool {
        file.standardizedFileURL.pathComponents.starts(with: folder.standardizedFileURL.pathComponents)
    }

    /// Removes the copy a crash left half way into the notes folder: hidden, as large as the
    /// audio, and this call's by its name, which holds the call's id. Where a copy is made again
    /// it takes the same name; this is for a call whose audio went elsewhere.
    private func sweep(_ start: CallJournalStart) {
        guard let folder = start.folder, let note = start.note,
              let audio = Home(root: folder, places: NotePlaces(note: note, audio: start.audio), waits: false).audio else { return }
        try? FileManager.default.removeItem(at: stagedURL(in: audio.deletingLastPathComponent(), id: start.id))
        try? FileManager.default.removeItem(at: stagedNoteURL(in: folder.appendingPathComponent(note).deletingLastPathComponent(), id: start.id))
    }

    private func stagedNoteURL(in folder: URL, id: UUID) -> URL {
        folder.appendingPathComponent(".\(id.uuidString.lowercased()).note.partial", isDirectory: false)
    }

    private func stagedURL(in folder: URL, id: UUID) -> URL {
        folder.appendingPathComponent(".\(id.uuidString.lowercased()).partial", isDirectory: false)
    }

    /// With the checked file there is something to keep again, and with both tracks there is
    /// something to make it from. One track alone would be kept as half a call.
    private func canKeepAgain(_ directory: URL) -> Bool {
        isFile(encodedURL(in: directory)) || CallTrack.allCases.allSatisfy { isFile(CallJournal.url(of: $0, in: directory)) }
    }

    /// Deletes what is kept elsewhere (`kept`): the journal's audio, and last the encoder's
    /// file, which says until then what the kept one has to be.
    private func empty(_ directory: URL) {
        for url in CallTrack.allCases.map({ CallJournal.url(of: $0, in: directory) }) + ["encoding.m4a", "encoded.m4a"].map(directory.appendingPathComponent) {
            try? FileManager.default.removeItem(at: url)
            reached(.emptying)
        }
    }

    /// Writes the note `final` and deletes the journal, its lines with it: they are other
    /// people's words, and from here the note is the truth. The note is written where it is or
    /// not at all, since a copy elsewhere would be a second truth.
    func finish(_ directory: URL, _ replay: CallJournalReplay) throws {
        guard kept(directory, replay) == .same else { throw CallError.notStopped }
        let start = replay.start!
        var home = home(of: start)
        if case .kept(let audio) = replay.stop { home.places = home.places.withAudio(named: audio.lastPathComponent) }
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
        try? files.removeItem(at: summaryMark(in: directory))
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

    /// Whether a track is, somewhere, louder than `audible`.
    private func isAudible(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        while let bytes = try? file.read(upToCount: 1 << 20), !bytes.isEmpty {
            let loud = bytes.withUnsafeBytes { bytes in
                UnsafeRawBufferPointer(rebasing: bytes[..<(bytes.count / 2 * 2)]).bindMemory(to: Int16.self)
                    .contains { $0 >= Self.audible || $0 <= -Self.audible }
            }
            if loud { return true }
        }
        return false
    }

    // MARK: The note

    /// Writes the call's note at its home, or where it waits when its home does not take it: the
    /// folder is not there, the write fails, or the file there is not this call's open note.
    @discardableResult
    func write(_ replay: CallJournalReplay, status: NoteStatus, audio: Bool, tracks: [String]? = nil) throws -> Home {
        let start = replay.start!, home = home(of: start)
        do {
            // One that names its file already goes on naming it while that is put there again.
            let named = status == .live ? named(home, of: start.id) : nil
            try write(note(replay, status: status, home: named ?? home, audio: audio || named != nil, tracks: tracks), to: home)
            return home
        } catch NoteWriteRefusal.final where status == .recording {
            // A call under way has nothing to say that a final note lacks; what its stop has to
            // say waits, as any other.
            throw NoteWriteRefusal.final
        } catch where !home.waits {
            dlog("Notetaker", "the notes folder did not take the note, it waits: \(logged(error))", level: .error)
            let waits = waitingHome(of: start)
            try write(note(replay, status: status, home: waits, audio: audio, tracks: tracks), to: waits)
            return waits
        }
    }

    /// The note of a call whose file is kept, written again with the lines that have come since.
    func writeLines(_ directory: URL) throws {
        let replay = try CallJournal.replay(directory: directory)
        guard let start = replay.start else { return }
        let home = home(of: start), named = named(home, of: start.id)
        try write(note(replay, status: .live, home: named ?? home, audio: named != nil, tracks: nil), to: home)
    }

    /// A call's home with its audio under the name its note gives it, whatever that had to be; nil
    /// when the note names none, or the call keeps none there.
    private func named(_ home: Home, of id: UUID) -> Home? {
        guard home.audio != nil, let file = audioFile(in: home.note, of: id) else { return nil }
        var home = home
        home.places = home.places.withAudio(named: file)
        return home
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
        guard existing == nil else { return try save(written, to: home) }
        // Something took the name since it was looked at: another call's note, moved here.
        guard try create(written, at: home, of: note.id) else { throw CocoaError(.fileWriteFileExists) }
    }

    private func note(_ replay: CallJournalReplay, status: NoteStatus, home: Home, audio: Bool, tracks: [String]?) -> (CallNote, NoteWords) {
        let start = replay.start!, lines = replay.settled
        let words = words(lines)
        let link = audio ? home.places.audioLink(style: choices.style) : nil
        var sections = Dictionary(uniqueKeysWithValues: NoteSection.allCases.map { ($0, "") })
        sections[.transcript] = NoteLine.transcript(
            NoteLine.lines(lines, names: replay.speakerNames, choices: choices, words: words), audio: link?.body)
        if lines.isEmpty, !isTranscribed || start.engine == nil { sections[.transcript] = [link?.body, words.noTranscript].compactMap { $0 }.joined(separator: "\n\n") }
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
        replay.settled.isEmpty ? nil
            : NoteName.participants(replay.settled, names: replay.speakerNames, choices: choices, words: words(replay.settled))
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

    /// The name of the audio file this call's note names, whatever its user made of it; nil when
    /// the note is another's, or names none.
    private func audioFile(in note: URL, of id: UUID) -> String? {
        guard let reading = (try? text(note)).map(NoteReading.init), reading.id == id else { return nil }
        return reading.audioFile
    }

    private func isFinal(_ url: URL, id: UUID) -> Bool {
        // The word itself: `NoteReading.status` calls final whatever it cannot read, which is
        // right for a note the app must not write over and wrong for a journal it may delete.
        guard let reading = (try? text(url)).map(NoteReading.init) else { return false }
        return reading.id == id && reading.frontMatter.text("status") == NoteStatus.final.rawValue
    }

    // MARK: The summary

    /// In the journal of a call from its first second, until its summary was made, has failed or is not
    /// wanted: an empty file, which no journal from before there were summaries has.
    private func summaryMark(in directory: URL) -> URL { directory.appendingPathComponent("summary", isDirectory: false) }
    func markForSummary(_ id: UUID) { FileManager.default.createFile(atPath: summaryMark(in: journal(id)).path, contents: nil) }

    /// A call's note, at one of `urls` or under another name beside it, with its text.
    func read(_ id: UUID, at urls: [URL], by end: DispatchTime) throws -> (url: URL, text: String) {
        guard let url = urls.first(where: { isNote($0, of: id) }) ?? urls.lazy.compactMap({ note(of: id, in: $0.deletingLastPathComponent(), by: end) }).first,
              // Asked of the very text that is read: another call's note may have taken the name in between.
              let text = try text(url), NoteReading(text).id == id else { throw CallSummaryFailure.noteGone }
        return (url, text)
    }

    /// Writes a summary into a call's note, in one write, and the note is `final` where that was all
    /// the app had to do for it: then its journal goes, as with any final note. Returns what the note
    /// has now; nil for one its user has made final meanwhile, unless they `asked` for the summary.
    ///
    /// The journal's lines are not written again, so what the user did to the rest of the note while
    /// the summary was made stays. What they did to the summary stays too: `before` is what was there
    /// when it was begun, and where that is no longer so nothing is written.
    func write(_ summary: CallSummary, of id: UUID, at urls: [URL], over before: CallSummary, asked: Bool, by end: DispatchTime) throws -> CallSummary? {
        let (url, text) = try read(id, at: urls, by: end), reading = NoteReading(text), directory = journal(id)
        let isOver = (try? CallJournal.replay(directory: directory)).map(isOver) ?? false
        var now: CallSummary?
        if asked || reading.status != .final {
            guard CallSummary(in: reading) == before else { throw CallSummaryFailure.changed }
            let words = NoteWords(language: NoteWords.language(forCall: reading.frontMatter.list("languages")?.first))
            let written = try NoteEdit.summarizing(with: summary, in: text, call: id, isFinal: isOver, words: words, choices: choices)
            try Data(written.utf8).write(to: url, options: .atomic)
            now = CallSummary(in: NoteReading(written))
        }
        if isOver { try? remove(directory) } else { forgetSummary(of: id) }
        return now
    }

    /// The summary was made, or failed and waits for its user: no launch begins it by itself.
    func forgetSummary(of id: UUID) { try? FileManager.default.removeItem(at: summaryMark(in: journal(id))) }

    /// Deletes the journal of a call that was saved whole and whose note its user has since deleted, or
    /// taken to another folder: there is nothing left to write for it, and what other people said is not
    /// kept for a note that is not there. Not while the folder itself is away, which says nothing of the
    /// note, nor while it cannot be read, nor with any file in the note's place, which may be the note in
    /// a cloud; and not where the audio is in the journal alone.
    func dropWithoutNote(_ id: UUID, by end: DispatchTime) -> Bool {
        let directory = journal(id)
        guard let replay = try? CallJournal.replay(directory: directory), let start = replay.start, replay.stop != .none,
              start.audio != .deleteWhenFinal, isGone(start, by: end) else { return false }
        dlog("Notetaker", "a saved call's note is gone, and its journal goes too", level: .notice)
        return (try? remove(directory)) != nil
    }

    /// Whether a call's note is surely neither where it was nor beside that under another name.
    private func isGone(_ start: CallJournalStart, by end: DispatchTime) -> Bool {
        let home = home(of: start), folder = home.note.deletingLastPathComponent()
        var info = stat()
        // What cannot be seen is not gone: the folder has to list what it holds, or not be there at all.
        return !home.waits && isInReach(start) && lstat(home.note.path, &info) != 0 && [ENOENT, ENOTDIR].contains(errno)
            && (!exists(folder) || (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil)
            && note(of: start.id, in: folder, by: end) == nil && DispatchTime.now() < end
    }

    /// Whether the user has deleted the note of a call that was saved while lines of it were still to
    /// come: then they are done with the call, and what is left of it is not to be sent to anyone. Only
    /// a note that is surely gone counts, as in `dropWithoutNote`, and here one moved within the notes
    /// folder is not: lines that nobody has yet hang on it. Not before the save (`savedMark`), when the
    /// recording may be in the journal alone, and not where the audio goes with the final note, for the
    /// same reason. And not where the folder the note was in is gone too, or the whole notes folder has
    /// nothing in it, which is how an empty mount point or a folder that a cloud has not brought back
    /// yet looks.
    func isForgotten(_ id: UUID, _ replay: CallJournalReplay, by end: DispatchTime) -> Bool {
        guard let start = replay.start, replay.stop == .none, replay.ended != nil, start.audio != .deleteWhenFinal,
              isFile(savedMark(in: journal(id))), isDirectory(home(of: start).note.deletingLastPathComponent()),
              (try? FileManager.default.contentsOfDirectory(atPath: home(of: start).root.path))?.isEmpty == false,
              isGone(start, by: end),
              var scan = CallFolderScan(home(of: start).root) else { return false }
        while !scan.isDone {
            guard DispatchTime.now() < end else { return false }
            scan.advance()
        }
        // A file that could not be looked into may be the note, unless it was there before the call was; a
        // folder that could not be read may always hold it.
        return scan.unread == 0 && scan.unseen < start.started.date && !scan.calls.contains { $0.call == id }
    }

    /// In the journal of a call whose lines are still to come once its recording and its note are in the
    /// notes folder: an empty file. Without it a note that is not there may never have been.
    private func savedMark(in directory: URL) -> URL { directory.appendingPathComponent("saved", isDirectory: false) }

    /// Deletes the journal of such a call. Its recording stays in the notes folder, where the user can
    /// see it: that is theirs to delete, as the note was.
    func forget(_ id: UUID) throws {
        dlog("Notetaker", "the note of a call was deleted with lines still to come, they are given up", level: .notice)
        try remove(journal(id))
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
    /// it lacks; then, as for any name taken, this one gets " 2". A name something takes after it
    /// was looked at is a name taken, too. Copies first and deletes last, and deletes nothing
    /// before both have been read back where they went: a crash leaves the note where it waited,
    /// and the move can be made again.
    func move(_ id: UUID, to folder: URL) throws -> URL {
        guard let source = waitingNote(id), let text = try text(source) else { throw CocoaError(.fileNoSuchFile) }
        guard let note = NoteReading(text).note, note.id == id, let started = note.started else { throw NoteWriteRefusal.notACallNote }
        let directory = journal(id)
        let replay = (try? CallJournal.replay(directory: directory)).flatMap { $0.start == nil ? nil : $0 }

        // The audio where it waits, and the choice that put it there.
        let kinds = (replay?.start).map { [$0.audio] } ?? NoteAudio.allCases
        let found = kinds.lazy.map { kind -> (choice: NoteAudio, places: NotePlaces) in
            let places = NotePlaces(note: source.lastPathComponent, audio: kind)
            let named = NoteReading(text).audioFile.flatMap { isOwn($0, base: places.name) ? $0 : nil }
            return (kind, named.map(places.withAudio) ?? places)
        }.first { found in found.places.audio.map { isFile(waiting(id).appendingPathComponent($0)) } ?? false }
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
            return try note.written(over: base, words: words(replay?.settled ?? []), choices: choices, askedByUser: true)
        }

        // The text of this call's note at a path in the folder, when the write can be made over it.
        func ours(_ path: String) -> String? {
            var places = NotePlaces(note: path, audio: choices.audio)
            guard let there = try? self.text(folder.appendingPathComponent(path)), NoteReading(there).id == id else { return nil }
            // The audio may have found another name than the note's.
            if let named = NoteReading(there).audioFile, isOwn(named, base: places.name) { places = places.withAudio(named: named) }
            guard (try? moved(to: places, over: there)) != nil else { return nil }
            if NoteReading(there).status == .final {
                // Final is the truth, so only what an interrupted move wrote.
                return (try? moved(to: places, over: text)) == there ? there : nil
            }
            let words = NoteText(text).usersText
            return words.isEmpty || words == NoteText(there).usersText ? there : nil
        }
        var base: String?
        func free() -> NotePlaces { NotePlaces(started: started, app: note.app ?? "", title: note.title, choices: choices) { path in
            let url = folder.appendingPathComponent(path)
            if path.hasSuffix(".md") {
                base = ours(path)
                return base == nil && isTaken(url)
            }
            // With this call's note there, the audio finds its own name beside it (`put`).
            return base == nil && isTaken(url) && !(audio.map { FileManager.default.contentsEqual(atPath: $0.path, andPath: url.path) } ?? false)
        } }
        var home = Home(root: folder, places: free(), waits: false), written = "", lost: Set<String> = [], turns = 0, copied: Put?
        try reachable(home)
        while true {
            let put = try audio.map { try self.put($0, in: home, of: id, named: base.flatMap { NoteReading($0).audioFile }) }
            if let put { home = put.home }
            copied = put
            reached(.audioMoved)
            do {
                // Copying the recording takes its time, and the note there is open to its user meanwhile.
                if base != nil, try self.text(home.note) != base {
                    if let put, let audio { takeBack(put, like: audio) }
                    turns += 1
                    guard turns < 3 else { throw CocoaError(.fileWriteFileExists) }
                    home.places = free()
                    continue
                }
                written = try moved(to: home.places, over: base ?? text)
                if base != nil {
                    try save(written, to: home)
                    break
                }
                if try create(written, at: home, of: id) { break }
            } catch {
                if let put, let audio { takeBack(put, like: audio) }
                throw error
            }
            // The name went to another between the look and the claim: look again. Each turn
            // copies the recording, so a name that cannot be had and is offered again ends it.
            if let put, let audio { takeBack(put, like: audio) }
            lost.insert(home.places.note)
            nameLost()
            home.places = free()
            guard !lost.contains(home.places.note) else { throw CocoaError(.fileWriteFileExists) }
        }
        let places = home.places
        reached(.noteMoved)
        // So is the waiting one: words that came since it was read are not in the copy, and it is about
        // to be deleted. It stays, and is moved as it is now the next time.
        guard try self.text(source) == text else {
            if base == nil, try self.text(home.note) == written {
                try FileManager.default.removeItem(at: home.note)
                if let copied, let audio { takeBack(copied, like: audio) }
            }
            throw CocoaError(.fileWriteUnknown)
        }
        guard try self.text(home.note) == written,
              audio.map({ FileManager.default.contentsEqual(atPath: $0.path, andPath: home.audio!.path) }) ?? true
        else { throw CocoaError(.fileWriteUnknown) }
        if let replay {
            try CallJournal.moved(directory, folder: folder, note: places.note, audio: audio == nil ? nil : home.audio)
            try flush([CallJournal.recordsURL(in: directory), directory])
            // From here the notes folder has what a save into it would have left (`isForgotten`).
            if replay.stop == .none, replay.ended != nil, audio != nil || choices.audio == .doNotKeep {
                FileManager.default.createFile(atPath: savedMark(in: directory).path, contents: nil)
            }
            reached(.moveRecorded)
        }

        // Deleting the note is the one step that ends its wait. Until then all that waited is
        // whole, and the move can be made again; from then on a mark says where the audio went, so
        // that what is left of it can be told from a recording nobody has. Were the audio deleted
        // before the note, a crash between them would leave a note that the next move links to
        // whatever has its audio's name.
        if let audio { try mark(MovedMark(waited: audio.path, audio: home.audio!.path), id: id) }
        reached(.moveMarked)
        try FileManager.default.removeItem(at: source)
        reached(.movedNoteDeleted)
        do {
            // On the disk before the audio goes, so that no loss of power brings the note back alone.
            try flush([waiting(id)])
            clearMoved(id)
            rmdir(waiting(id).path)
        } catch {
            dlog("Notetaker", "what a moved note left stays for the next launch: \(logged(error))", level: .error)
        }
        return home.note
    }

    // MARK: What a move leaves

    /// Says of a waiting note's audio where its copy is. It means something once the note it lies
    /// beside is gone; beside a note that still waits it is from a move that got no further.
    private struct MovedMark: Codable {
        var waited: String
        var audio: String
    }

    private func markURL(_ id: UUID) -> URL { waiting(id).appendingPathComponent(".moved", isDirectory: false) }

    private func mark(_ mark: MovedMark, id: UUID) throws {
        try JSONEncoder().encode(mark).write(to: markURL(id), options: .atomic)
        try flush([markURL(id), waiting(id)])
    }

    /// Deletes what a move left of a note that waited: at the end of the move, and at a launch
    /// after a crash. The audio goes only for a copy that is the same byte for byte where the mark
    /// says; with the folder away, or the copy moved or changed by its user, it stays, as large as
    /// the recording, and is looked at again at the next launch. Whatever else is in there is not
    /// the app's to delete, and a folder that is not empty stays.
    func clearMoved(_ id: UUID) {
        guard waitingNote(id) == nil else { return }
        let files = FileManager.default
        if let data = try? Data(contentsOf: markURL(id)), let mark = try? JSONDecoder().decode(MovedMark.self, from: data) {
            let waited = URL(fileURLWithPath: mark.waited, isDirectory: false)
            guard isUnder(waiting(id), waited) else { return }
            if isTaken(waited) {
                guard files.contentsEqual(atPath: waited.path, andPath: mark.audio), (try? files.removeItem(at: waited)) != nil else {
                    dlog("Notetaker", "a moved note's audio could not be found where it went, what waited of it stays", level: .error)
                    return
                }
            }
            reached(.movedAudioDeleted)
            try? files.removeItem(at: markURL(id))
            if waited.deletingLastPathComponent() != waiting(id) { rmdir(waited.deletingLastPathComponent().path) }
            rmdir(waiting(id).path)
        }
    }

    // MARK: Files

    /// The notes folder itself is never made: at the path of a drive that is unplugged or a
    /// cloud folder not mounted, that would be another folder, which hides the real one's
    /// absence and is hidden by its return.
    private func reachable(_ home: Home) throws {
        guard isDirectory(home.root) else { throw CocoaError(.fileNoSuchFile) }
    }

    func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Whether something has a name, a link that leads nowhere included: what a claim of the name
    /// goes by (`claim`). To `exists`, which follows a link, such a name is free.
    func isTaken(_ url: URL) -> Bool {
        var there = stat()
        return lstat(url.path, &there) == 0
    }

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

    /// Writes a note that is not there yet, under a name that only one writer can have: false
    /// when something has it, which is then left as it is. Looking first and writing after would
    /// put two calls into one file, the second over the first.
    private func create(_ text: String, at home: Home, of id: UUID) throws -> Bool {
        let folder = home.note.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staged = stagedNoteURL(in: folder, id: id)
        defer { try? FileManager.default.removeItem(at: staged) }
        try Data(text.utf8).write(to: staged)
        try flush([staged])
        beforeClaim()
        guard try claim(home.note, with: staged) else { return false }
        try flush(home.note, in: home)
        return true
    }

    private func save(_ text: String, to home: Home) throws {
        try FileManager.default.createDirectory(at: home.note.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: home.note, options: .atomic)
        try flush(home.note, in: home)
    }

    /// A file put into a call's home, and whether this put made it.
    private struct Put {
        var home: Home
        var isNew: Bool
    }

    /// Copies the checked file into a call's home, under the call's name for it, and returns with
    /// it on the disk, its name included. A file already there is written over only when it is
    /// this call's: the same file byte for byte, put there by a stop that got no further, or one
    /// under a name this call gives (`isOwn`) that the call's note names (`named`). The note's
    /// word alone is no proof, since its user can have it name a file of theirs. Any other file —
    /// the user's, another call's, there since after this call took its name — is left as it is
    /// and this one is called " 2", " 3", as a second call in the same minute is; the note beside
    /// it names the file it has.
    private func put(_ file: URL, in home: Home, of id: UUID, named: String?) throws -> Put {
        let first = home.audio!, folder = first.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staged = try stage(file, in: folder, id: id)
        var put: Put?
        do {
            let base = first.deletingPathExtension().lastPathComponent
            var names = [first.lastPathComponent]
            let named = named.flatMap { isOwn($0, base: base) ? $0 : nil }
            if let named, named != names[0] { names.insert(named, at: 0) }
            var count = 1
            while put == nil {
                if names.isEmpty {
                    count += 1
                    // More than anyone has of one name: something answers "taken" to all of them.
                    guard count < 10_000 else { throw CocoaError(.fileWriteFileExists) }
                    names.append("\(base) \(count).m4a")
                }
                let name = names.removeFirst(), url = folder.appendingPathComponent(name, isDirectory: false)
                var made = Put(home: home, isNew: true)
                made.home.places = home.places.withAudio(named: name)
                if try claim(url, with: staged) {
                    put = made
                } else if FileManager.default.contentsEqual(atPath: url.path, andPath: file.path) || (name == named && isFile(url)) {
                    try replace(url, with: staged)
                    made.isNew = false
                    put = made
                }
            }
            try flush(put!.home.audio!, in: home)
            return put!
        } catch {
            try? FileManager.default.removeItem(at: staged)
            if let put { takeBack(put, like: file) }
            throw error
        }
    }

    /// Whether a file's name is one a call whose audio is called `base` gives it: that, or that
    /// with " 2", " 3" and so on.
    private func isOwn(_ name: String, base: String) -> Bool {
        guard name != "\(base).m4a" else { return true }
        guard name.hasPrefix("\(base) "), name.hasSuffix(".m4a") else { return false }
        let count = name.dropFirst(base.count + 1).dropLast(4)
        return Int(count).map { $0 > 1 && String($0) == count } ?? false
    }

    /// Removes what a put made when the note could not be written to name it. Only what that put
    /// made, and only while it is still that file.
    private func takeBack(_ put: Put, like file: URL) {
        guard put.isNew, let url = put.home.audio, FileManager.default.contentsEqual(atPath: url.path, andPath: file.path) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Copies a file into a folder that may be on another volume, whole and under a name of its
    /// own, its size checked. It gets its real name next, in one step.
    private func stage(_ file: URL, in folder: URL, id: UUID) throws -> URL {
        let files = FileManager.default
        let staged = stagedURL(in: folder, id: id)
        try? files.removeItem(at: staged)
        do {
            try files.copyItem(at: file, to: staged)
            reached(.staged)
            func size(_ url: URL) throws -> NSNumber? { try files.attributesOfItem(atPath: url.path)[.size] as? NSNumber }
            guard try size(staged) == size(file) else { throw CocoaError(.fileWriteUnknown) }
            try flush([staged])
        } catch {
            try? files.removeItem(at: staged)
            throw error
        }
        return staged
    }

    /// Gives `file` the name `url` if nothing has it, in one step; false when something has.
    private func claim(_ url: URL, with file: URL) throws -> Bool {
        if renamex_np(file.path, url.path, UInt32(RENAME_EXCL)) == 0 { return true }
        switch errno {
        case EEXIST: return false
        case ENOTSUP, EINVAL:
            // A file system with no such rename, as ExFAT is and some servers' are: the next best
            // is to look, and a file that takes the name between the two calls is lost.
            if isTaken(url) { return false }
            try replace(url, with: file)
            return true
        default: throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func replace(_ url: URL, with file: URL) throws {
        guard rename(file.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Has the disk hold a file just written or renamed in a call's home: the file, then each
    /// folder from its own up to the home's, since a file's name is in its folder and a new
    /// folder's in the one above it.
    private func flush(_ url: URL, in home: Home) throws {
        var urls = [url]
        let top = (home.waits ? support : home.root).standardizedFileURL.path
        var folder = url.deletingLastPathComponent().standardizedFileURL
        while folder.path.count > top.count {
            urls.append(folder)
            folder.deleteLastPathComponent()
        }
        try flush(urls + [folder])
    }

    /// Returns once the drive holds these files and folders, which are on one volume. fsync(2)
    /// hands each to the drive, which may keep it in its own memory and write it out of order;
    /// F_FULLFSYNC, once at the end, has the drive write out everything fsync'd on that device
    /// before (fcntl(2), which promises it for APFS, HFS, FAT and UDF; ExFAT took it too). A
    /// volume that has no such request says so — ENOTSUP, EINVAL, or ENOTTY, the kernel's own
    /// answer for one that never heard of it — and gets the fsync alone, which promises no more
    /// than the above. Any other error is a disk that did not do it, though its fsync may well
    /// succeed after. Measured on macOS 27.0.1, 2026-12-15: APFS, HFS+, FAT and ExFAT return 0,
    /// devfs ENOTSUP, autofs EINVAL; no server's volume was.
    private func flush(_ urls: [URL]) throws {
        for (index, url) in urls.enumerated() {
            let file = open(url.path, O_RDONLY | O_CLOEXEC)
            guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(file) }
            let isLast = index == urls.count - 1
            if isLast, fcntl(file, F_FULLFSYNC) == 0 { continue }
            if isLast, ![ENOTSUP, EINVAL, ENOTTY].contains(errno) { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if fsync(file) != 0, ![ENOTSUP, EINVAL].contains(errno) { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }
}
