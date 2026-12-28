// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - The journal a call is recorded to

/// What a recovery needs before it reads a line: the journal's first record.
public struct CallJournalStart: Codable, Equatable, Sendable {
    /// The journal's format. A version that meets one it does not know leaves it alone.
    public static let currentFormat = 1

    public var format: Int
    /// The note's id: the journal and its note are the same call.
    public var id: UUID
    public var started: NoteDate
    public var app: String
    public var title: String?
    /// The *Audio* choice the call began with, so that a recovery does what was chosen then
    /// and not what a setting changed since says.
    public var audio: NoteAudio
    /// The notes folder when the call began, so that a recovery writes where the call did and
    /// not into a folder chosen since; nil when none was chosen yet.
    public var folder: URL?
    /// The note's path in the notes folder when the call began. Its audio's is made from it
    /// (`NotePlaces.init(note:audio:)`), never searched for again: a search would meet the
    /// call's own files and name them " 2".
    public var note: String?
    /// Who transcribes the call (`CallEngine.party`), so that a recovery sends its lines to nobody
    /// the user was not told of as it began. Nil for a call with no transcript, and in a journal
    /// from before this was written down.
    public var engine: String?

    public init(id: UUID, started: NoteDate, app: String, title: String? = nil, audio: NoteAudio, folder: URL? = nil,
                note: String? = nil, engine: String? = nil, format: Int = CallJournalStart.currentFormat) {
        self.format = format
        self.id = id
        self.started = started
        self.app = app
        self.title = title
        self.audio = audio
        self.folder = folder
        self.note = note
        self.engine = engine
    }
}

/// A moment marked in a recording, whatever the user then did about it.
public struct CallMark: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The call seemed to end: the countdown, the backstop, the meeting's scheduled end.
        /// A countdown that runs out ends the recording here; one called off leaves the mark,
        /// and the call can be trimmed at it afterwards.
        case endSuspected
        /// Another meeting began in the same recording.
        case newCall
    }

    public var kind: Kind
    /// Seconds into the recording (`CallTimeline.time(at:now:)`).
    public var at: TimeInterval

    public init(_ kind: Kind, at: TimeInterval) {
        self.kind = kind
        self.at = at
    }
}

/// One record of a journal, in the order things happened.
public enum CallJournalRecord: Equatable, Sendable {
    case start(CallJournalStart)
    /// A line as it is now: a line heard, or the whole of it again once something changed —
    /// a person's correction, a translation arriving.
    case line(CallLine)
    case lineRemoved(UUID)
    /// A name given to a speaker, nil taking it back; it names every line of theirs.
    case speakerNamed(Int, String?)
    case mark(CallMark)
    /// The recording ended: nothing more is added to the tracks.
    case ended(Date)
    /// The stop, the journal's last record: written once the audio file has been read back
    /// and moved to where it is kept — or, for a call that began with *Do not keep*, with no
    /// file — and before the journal's audio is deleted.
    case stop(audio: URL?)
}

/// What a journal held when it was read back.
public struct CallJournalReplay: Equatable, Sendable {
    /// How far a call got. Each case is a different recovery (`CallKeeping`).
    public enum Stop: Equatable, Sendable {
        /// No stop record: the call did not end, or its stop did not get as far as writing
        /// one. Its audio is whole in the journal.
        case none
        /// It ended, and its audio was kept here. The journal's own audio is gone or owed a
        /// delete; its lines are still here until the note is final.
        case kept(URL)
        /// It ended with no file, as a call that began with *Do not keep* does.
        case notKept
    }

    public var start: CallJournalStart?
    /// The lines in the order they were first heard, each as its last record left it.
    public var lines: [CallLine] = []
    /// How far each track is in lines, in seconds: the end of the last one it ever had, one taken
    /// out since included. What was said after it was never cut.
    public var cut: [CallTrack: TimeInterval] = [:]
    public var speakerNames: [Int: String] = [:]
    public var marks: [CallMark] = []
    public var ended: Date?
    public var stop: Stop = .none
    /// The whole samples each track's file holds: half a sample, cut by a crash, is none.
    public var samples: [CallTrack: Int] = [:]
    /// The lines a note shows: one that still waits for its text has nothing to say.
    var settled: [CallLine] { lines.filter { $0.missing != .waiting } }
    /// The bytes of the whole lines that were read; what follows is the record a crash cut,
    /// or nothing.
    public var recordBytes = 0
    /// The whole lines passed over because this version cannot read them: a later version's
    /// kind of record or kind of value, or a line a disk spoiled.
    public var unread = 0
    /// The format of a journal a later version wrote. This one reads nothing of it and does
    /// not stop it: the journal is left for the version that wrote it.
    public var laterFormat: Int?
}

/// A call's journal: a folder under Application Support, on the local disk and outside any
/// synced folder, that holds the call while it is recorded (decision 31). Each track is a
/// plain file of 16-bit, 16 kHz, mono samples, little-endian as every Mac writes them, and
/// the records are one JSON object a line. Everything is appended, so any prefix of any of
/// its files is the recording up to that moment: a crash costs at most the record or the
/// sample being written (docs/decisions.md › A call is journaled as raw samples and lines).
public enum CallJournal {
    /// Samples a second, the rate every engine and diarizer in the app reads.
    public static let sampleRate = 16_000

    public static func url(of track: CallTrack, in directory: URL) -> URL {
        directory.appendingPathComponent("\(track.rawValue).pcm", isDirectory: false)
    }

    public static func recordsURL(in directory: URL) -> URL {
        directory.appendingPathComponent("journal.jsonl", isDirectory: false)
    }

    /// The journal in `directory` read back. A track's file that is gone holds no samples:
    /// after a stop, that is where its audio went.
    public static func replay(directory: URL) throws -> CallJournalReplay {
        let records = try Data(contentsOf: recordsURL(in: directory))
        var bytes: [CallTrack: Int] = [:]
        for track in CallTrack.allCases {
            let size = try? FileManager.default.attributesOfItem(atPath: url(of: track, in: directory).path)[.size]
            bytes[track] = (size as? NSNumber)?.intValue ?? 0
        }
        return replay(records: records, trackBytes: bytes)
    }

    /// The stop for a journal found at launch with none, written as a stop writes it once the
    /// recovered audio is encoded, read back and moved (`audio`), or with no file for a call
    /// that began with *Do not keep*. A record a crash cut — a last line with no line feed —
    /// is cut away first, since a stop appended to it would be half of one line too, and
    /// never read; every whole line stays, whether this version can read it or not.
    ///
    /// A journal that has its stop keeps it, whatever `audio` is given — where that stop says the
    /// audio is, a replay says — and throws `stopped` once it is flushed: it may be one an
    /// earlier try wrote and could not flush, and the journal's audio is deleted on the strength
    /// of it. Any other error is a stop that could not be flushed, or not be written.
    public static func stop(_ directory: URL, audio: URL?) throws {
        let replay = try replay(directory: directory)
        if let format = replay.laterFormat { throw CallJournalError.laterFormat(format) }
        guard replay.stop == .none else {
            // Opened for reading, so that records that can no longer be written are still flushed
            // and said to be stopped: a flush is of the file, whoever wrote it and however it is
            // open (fsync(2), and the kernel's `fsync_common`; measured on macOS 27.0.1, 2026-12-15).
            let records = try FileHandle(forReadingFrom: recordsURL(in: directory))
            defer { try? records.close() }
            try records.synchronize()
            throw CallJournalError.stopped
        }
        let records = try FileHandle(forWritingTo: recordsURL(in: directory))
        defer { try? records.close() }
        try records.truncate(atOffset: UInt64(replay.recordBytes))
        try records.write(contentsOf: encode(.stop(audio: audio)))
        try records.synchronize()
    }

    /// A record added to a journal whose writer has closed: a line that came once the recording had
    /// ended. A last record cut short, by a crash or a full disk, is cut away first, as `stop`
    /// does it. Never after a stop, which the caller writes only when no line is to come.
    static func append(_ record: CallJournalRecord, to directory: URL) throws {
        let file = try FileHandle(forUpdating: recordsURL(in: directory))
        defer { try? file.close() }
        let end = try file.seekToEnd()
        try file.seek(toOffset: max(end, 1) - 1)
        if try file.read(upToCount: 1) != Data([0x0A]) {
            try file.truncate(atOffset: UInt64(replay(directory: directory).recordBytes))
            try file.seekToEnd()
        }
        try file.write(contentsOf: encode(record))
    }

    /// The journal with its stop taken back, for a call whose stop names a file that is not the
    /// one that was kept: it is stopped again once its audio is kept again. Replaced whole, as
    /// `moved` does it.
    static func reopen(_ directory: URL) throws {
        let url = recordsURL(in: directory)
        let records = try Data(contentsOf: url)
        let read = records.prefix(try replay(directory: directory).recordBytes)
        let last = read.dropLast().lastIndex(of: 0x0A).map { $0 + 1 } ?? read.startIndex
        guard case .record(.stop) = decode(read[last...].dropLast()) else { return }
        try Data(read[..<last]).write(to: url, options: .atomic)
    }

    /// The journal of a call whose note was moved to another folder: its start naming the new
    /// place, and its stop the audio's new one when `audio` is given. Whoever opens the journal
    /// next — a recovery, the note's last write — looks where it says. The one time records are
    /// written over rather than added to, so the file is replaced whole: a crash leaves the old
    /// one or the new one. Every line between the two is kept as it is.
    static func moved(_ directory: URL, folder: URL, note: String, audio: URL?) throws {
        let url = recordsURL(in: directory)
        let records = try Data(contentsOf: url)
        guard let first = records.firstIndex(of: 0x0A), case .record(.start(var start)) = decode(records[..<first]) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        (start.folder, start.note) = (folder, note)
        var rest = records[(first + 1)...].prefix(try replay(directory: directory).recordBytes - first - 1)
        if let audio {
            let last = rest.dropLast().lastIndex(of: 0x0A).map { $0 + 1 } ?? rest.startIndex
            if case .record(.stop(.some)) = decode(rest[last...].dropLast()) {
                rest = rest[..<last] + (try encode(.stop(audio: audio)))
            }
        }
        try (encode(.start(start)) + rest).write(to: url, options: .atomic)
    }

    /// A journal read back from its records and the length of each track's file. A record
    /// is whole once its line feed is written; the piece after the last one is the record a
    /// crash cut, and is not read. A whole line this version cannot read — a later version's
    /// kind of record or of value, a line a disk spoiled — is passed over, and the reading goes
    /// on. The stop is the last record, and nothing after it is read. A journal a later format
    /// began is not read at all.
    public static func replay(records: Data, trackBytes: [CallTrack: Int]) -> CallJournalReplay {
        var replay = CallJournalReplay()
        for track in CallTrack.allCases { replay.samples[track] = (trackBytes[track] ?? 0) / 2 }
        // Lines by id, in the order first heard: a record is found in one step, not by a
        // search through every line before it, which for an hour's call grew with its square.
        var order: [UUID?] = []
        var place: [UUID: Int] = [:]
        var latest: [UUID: CallLine] = [:]
        var offset = records.startIndex
        reading: while let newline = records[offset...].firstIndex(of: 0x0A) {
            let decoded = decode(records[offset..<newline])
            offset = newline + 1
            replay.recordBytes = offset - records.startIndex
            let record: CallJournalRecord
            switch decoded {
            case .record(let read): record = read
            case .unreadable:
                replay.unread += 1
                continue
            case .laterFormat(let format):
                replay = CallJournalReplay(samples: replay.samples, recordBytes: replay.recordBytes, laterFormat: format)
                (order, place, latest) = ([], [:], [:])
                break reading
            }
            switch record {
            case .start(let start):
                if replay.start == nil { replay.start = start }
            case .line(let line):
                if place[line.id] == nil {
                    place[line.id] = order.count
                    order.append(line.id)
                }
                latest[line.id] = line
                replay.cut[line.track] = max(replay.cut[line.track] ?? 0, line.end)
            case .lineRemoved(let id):
                if let index = place.removeValue(forKey: id) { order[index] = nil }
                latest[id] = nil
            case .speakerNamed(let speaker, let name):
                replay.speakerNames[speaker] = name
            case .mark(let mark):
                replay.marks.append(mark)
            case .ended(let date):
                replay.ended = date
            case .stop(let audio):
                replay.stop = audio.map(CallJournalReplay.Stop.kept) ?? .notKept
                break reading
            }
        }
        replay.lines = order.compactMap { $0.flatMap { latest[$0] } }
        return replay
    }

    // MARK: Records as bytes

    enum Decoded {
        case record(CallJournalRecord)
        /// A line this version cannot read.
        case unreadable
        /// The start of a journal in a later format than this version writes.
        case laterFormat(Int)
    }

    /// One record as its line: compact JSON, whose strings carry their line feeds escaped,
    /// so the only raw line feed is the one that ends the record. A time that is no number
    /// throws, and the record is not written.
    static func encode(_ record: CallJournalRecord) throws -> Data {
        var data = try encoder.encode(Envelope(record))
        data.append(0x0A)
        return data
    }

    static func decode(_ line: Data) -> Decoded {
        if let record = try? decoder.decode(Envelope.self, from: line).record {
            if case .start(let start) = record, start.format > CallJournalStart.currentFormat { return .laterFormat(start.format) }
            return .record(record)
        }
        // A later format's start may not have this one's shape; its format number it has.
        if let start = try? decoder.decode(StartFormat.self, from: line), start.kind == "start",
           let format = start.start?.format, format > CallJournalStart.currentFormat {
            return .laterFormat(format)
        }
        return .unreadable
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder = JSONDecoder()

    /// Only the format of a start, which is all a later format is sure to share with this one.
    private struct StartFormat: Decodable {
        struct Format: Decodable {
            var format: Int
        }

        var kind: String
        var start: Format?
    }

    /// A record with its kind named beside it: `{"kind":"line","line":{…}}`.
    private struct Envelope: Codable {
        var record: CallJournalRecord

        init(_ record: CallJournalRecord) { self.record = record }

        enum Keys: String, CodingKey {
            case kind, start, line, id, speaker, name, mark, at, audio
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            switch try container.decode(String.self, forKey: .kind) {
            case "start": record = .start(try container.decode(CallJournalStart.self, forKey: .start))
            case "line": record = .line(try container.decode(CallLine.self, forKey: .line))
            case "lineRemoved": record = .lineRemoved(try container.decode(UUID.self, forKey: .id))
            case "speakerNamed":
                record = .speakerNamed(try container.decode(Int.self, forKey: .speaker),
                                       try container.decodeIfPresent(String.self, forKey: .name))
            case "mark": record = .mark(try container.decode(CallMark.self, forKey: .mark))
            case "ended": record = .ended(try container.decode(Date.self, forKey: .at))
            case "stop": record = .stop(audio: try container.decodeIfPresent(URL.self, forKey: .audio))
            default: throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "unknown kind")
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: Keys.self)
            switch record {
            case .start(let start):
                try container.encode("start", forKey: .kind)
                try container.encode(start, forKey: .start)
            case .line(let line):
                try container.encode("line", forKey: .kind)
                try container.encode(line, forKey: .line)
            case .lineRemoved(let id):
                try container.encode("lineRemoved", forKey: .kind)
                try container.encode(id, forKey: .id)
            case .speakerNamed(let speaker, let name):
                try container.encode("speakerNamed", forKey: .kind)
                try container.encode(speaker, forKey: .speaker)
                try container.encodeIfPresent(name, forKey: .name)
            case .mark(let mark):
                try container.encode("mark", forKey: .kind)
                try container.encode(mark, forKey: .mark)
            case .ended(let date):
                try container.encode("ended", forKey: .kind)
                try container.encode(date, forKey: .at)
            case .stop(let audio):
                try container.encode("stop", forKey: .kind)
                try container.encodeIfPresent(audio, forKey: .audio)
            }
        }
    }
}

// MARK: - Writing a journal

public enum CallJournalError: Error, Equatable {
    /// The folder already holds a journal, which is another call's and is never written over.
    case exists
    /// The journal has its stop, and nothing is written after it.
    case stopped
    /// A writer's stop tried again named another place for the audio than the one it had written,
    /// which is this one, or none. The writer does not change a stop it wrote: the caller tries
    /// again with this one, once the audio is there.
    case otherAudio(URL?)
    /// The start names a format that is not this version's: a journal a later version wrote,
    /// which this one leaves alone, or one a writer was asked to begin and could not read back.
    case laterFormat(Int)
}

/// Appends a call to its journal: each track's samples to its own file, and the records to
/// theirs, every write going straight to the file so that a crash of the app loses nothing
/// written. One writer for one call; the two tracks may write from their own queues.
public final class CallJournalWriter: @unchecked Sendable {
    public let directory: URL
    private let lock = NSLock()
    private let records: FileHandle
    private let tracks: [CallTrack: FileHandle]
    /// Each file's length in whole records or samples, what a write cut short is cut back to.
    private var lengths: [ObjectIdentifier: UInt64] = [:]
    /// The files a write cut short left longer than that, the cut having failed too.
    private var torn: Set<ObjectIdentifier> = []

    private enum State: Equatable {
        case recording
        /// The stop is written, naming this file or none, and not flushed: the last record all
        /// the same.
        case stopping(audio: URL?)
        case stopped
    }

    private var state = State.recording

    /// Opens a journal in `directory`, made if it is not there, and writes its start. Each file
    /// is made only where there is none, so of two writers on one folder the second gets
    /// `exists`, whether they come one after the other or at once. One that fails takes away the
    /// files it made and no others, so that the folder can be tried again; and a start that no
    /// replay could read back — another version's format, a time that is no number — is refused
    /// before any is made.
    public convenience init(directory: URL, start: CallJournalStart) throws {
        try self.init(directory: directory, start: start) { try $0.write(contentsOf: $1) }
    }

    /// How bytes reach a file: a test's way to a disk that fills up.
    typealias Write = @Sendable (FileHandle, Data) throws -> Void

    private let write: Write

    init(directory: URL, start: CallJournalStart, write: @escaping Write) throws {
        guard start.format == CallJournalStart.currentFormat else { throw CallJournalError.laterFormat(start.format) }
        let first = try CallJournal.encode(.start(start))
        self.directory = directory
        self.write = write
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        var made: [URL] = []
        func open(_ url: URL) throws -> FileHandle {
            do {
                try Data().write(to: url, options: .withoutOverwriting)
            } catch CocoaError.fileWriteFileExists {
                throw CallJournalError.exists
            }
            made.append(url)
            return try FileHandle(forWritingTo: url)
        }
        do {
            records = try open(CallJournal.recordsURL(in: directory))
            var tracks: [CallTrack: FileHandle] = [:]
            for track in CallTrack.allCases { tracks[track] = try open(CallJournal.url(of: track, in: directory)) }
            self.tracks = tracks
            try append(first, to: records)
        } catch {
            for url in made { try? files.removeItem(at: url) }
            throw error
        }
    }

    deinit { close() }

    /// Samples at the end of a track, on the recording's timeline (`CallTimeline`).
    ///
    /// A write that throws leaves the writer open, and its file is cut back to its last whole
    /// sample before it takes another. Whether another is made is the caller's to say, and a
    /// call's recording makes none (`CallTimeline.place`).
    public func append(_ samples: UnsafeBufferPointer<Int16>, to track: CallTrack) throws {
        guard !samples.isEmpty else { return }
        try locked { try append(Data(buffer: samples), to: tracks[track]!) }
    }

    /// Silence at the end of a track: a stretch with no buffers.
    public func appendSilence(_ count: Int, to track: CallTrack) throws {
        guard count > 0 else { return }
        try locked {
            let second = Data(count: CallJournal.sampleRate * 2)
            var left = count * 2
            while left > 0 {
                try append(second.prefix(left), to: tracks[track]!)
                left -= min(left, second.count)
            }
        }
    }

    /// Takes back what a track has past `samples`: what was recorded after the call was over.
    public func cut(_ track: CallTrack, to samples: Int) throws {
        try locked {
            let handle = tracks[track]!, length = UInt64(max(0, samples) * 2)
            guard length < lengths[ObjectIdentifier(handle)] ?? 0 else { return }
            try handle.truncate(atOffset: length)
            try handle.seekToEnd()
            lengths[ObjectIdentifier(handle)] = length
        }
    }

    /// A line, a change to one, a name, a mark or the end. The start and the stop have their
    /// own places: the start is written when the journal opens, the stop by `stop(audio:)`.
    public func record(_ record: CallJournalRecord) throws {
        switch record {
        case .start, .stop: preconditionFailure("The journal writes its own start and stop")
        default: try locked { try append(CallJournal.encode(record), to: records) }
        }
    }

    /// The stop, the last record: written once the audio file is read back and where it is
    /// kept (`audio`), or with none for *Do not keep*, and before the journal's audio is
    /// deleted, so that the journal always holds the call's audio in one place or the other.
    ///
    /// A stop that throws can be tried again. One that was written and could not be flushed is
    /// the last record from then on: nothing is written after it, and trying again flushes it
    /// and writes no second one. Tried again with another `audio` it throws `otherAudio` with the
    /// one that is written, since the journal's audio would be deleted while the journal named a
    /// place it is not.
    public func stop(audio: URL?) throws {
        lock.lock()
        defer { lock.unlock() }
        switch state {
        case .recording:
            try append(CallJournal.encode(.stop(audio: audio)), to: records)
            state = .stopping(audio: audio)
        case .stopping(let written):
            // Compared as the record holds it.
            guard written?.absoluteString == audio?.absoluteString else { throw CallJournalError.otherAudio(written) }
        case .stopped:
            throw CallJournalError.stopped
        }
        try records.synchronize()
        state = .stopped
    }

    /// Asks the disk to hold what was written, before the Mac sleeps or a stop. Every write
    /// already survives a crash of the app; this is for a crash of the Mac.
    public func synchronize() throws {
        try locked {
            try records.synchronize()
            for handle in tracks.values { try handle.synchronize() }
        }
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        try? records.close()
        for handle in tracks.values { try? handle.close() }
        state = .stopped
    }

    /// A write cut short — by a full disk — leaves half a record, after which every record
    /// would be part of one line that is none, or half a sample, after which every sample
    /// would be read a byte off. So the file is cut back to its last whole one; and where that
    /// fails too, nothing more is written to it until it is, each write trying the cut first and
    /// throwing what stopped it.
    private func append(_ data: Data, to handle: FileHandle) throws {
        let file = ObjectIdentifier(handle)
        let length = lengths[file] ?? 0
        if torn.contains(file) {
            try handle.truncate(atOffset: length)
            torn.remove(file)
        }
        do {
            try write(handle, data)
            lengths[file] = length + UInt64(data.count)
        } catch {
            do { try handle.truncate(atOffset: length) } catch { torn.insert(file) }
            throw error
        }
    }

    private func locked(_ body: () throws -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard state == .recording else { throw CallJournalError.stopped }
        try body()
    }
}
