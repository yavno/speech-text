// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

// MARK: - The page of one call

/// What the Notetaker page shows of the call that is open on it.
public struct CallPage: Equatable, Sendable {
    /// Why the note cannot be read.
    public enum Trouble: Equatable, Sendable {
        /// It was moved, renamed or thrown away, or another call's is there.
        case gone
        case silent
        case notDownloaded
        case unreadable
    }

    /// In place of the note.
    public enum Body: Equatable, Sendable {
        case reading
        /// Being recorded or saved: it has its state and its time, and no more yet.
        case atWork
        case trouble(Trouble)
        case note(CallPageNote, CallRecording)
    }

    /// The call as the list had it, and then as its note has it; nil for one only the app knows of.
    public var call: ListedCall?
    /// The same call while the app has it in hand, which knows better than its note how it stands.
    public var inHand: CallInHand?
    var answer: CallPageDisk.Answer?
    /// What went wrong since the note was read.
    var trouble: Trouble?

    public init(call: ListedCall? = nil, inHand: CallInHand? = nil) { (self.call, self.inHand) = (call, inHand) }

    public var id: UUID? { call?.call ?? inHand?.id }
    public var name: String { inHand?.banner.callName ?? call?.name ?? "" }
    public var state: CallState { inHand?.state ?? call?.state ?? .final }
    public var isWaiting: Bool { inHand?.isWaiting ?? call?.isWaiting ?? false }
    public func when(now: Date = Date()) -> String { call?.when(now: now) ?? inHand?.when(now: now) ?? "" }
    public var note: URL? { inHand?.outcome?.note ?? call?.note }

    public var body: Body {
        if let inHand, inHand.outcome == nil { return .atWork }
        if case .note(let note, let recording) = answer { return .note(note, recording) }
        if let trouble { return .trouble(trouble) }
        // Saved, or owed, and no note of it anywhere: the state says which.
        return inHand != nil && note == nil ? .atWork : .reading
    }

    /// Said over a note that is shown as it last was.
    public var notice: Trouble? { if case .note = body { trouble } else { nil } }
}

/// Which call is open on the Notetaker page, what its page shows, and its recording as it is
/// played. The folder is asked as the list asks it: off the main thread, one question at a time,
/// owing nothing to a call (`Notetaker.answer`).
@MainActor @Observable
public final class CallPageModel {
    /// Nil while the list is shown.
    public private(set) var page: CallPage?
    /// Nil until the recording has been read to its end, seconds for a long one.
    public private(set) var waveform: CallWaveform?
    /// The time of the line being said (`CallPageNote.said`); nil before the recording was played
    /// or moved in.
    public private(set) var said: Int?
    /// Whether the line being said is kept in view: until the person scrolls it away, and again once
    /// they play, move in the recording, or scroll back to it.
    public private(set) var isFollowing = true
    /// Files being downloaded, which goes on when the page is closed, and those that were not.
    public private(set) var fetching: Set<URL> = []
    public private(set) var notFetched: Set<URL> = []
    public let player: CallPlayer
    /// Whether nothing is to be played now, since the app listens: set by whoever knows
    /// (`NotetakerController`). It stops what plays, and nothing starts again by itself after it.
    public var isHeldBack = false {
        didSet { if isHeldBack { player.pause() } }
    }

    private let list: NotetakerPageModel
    private let folder: () -> URL?
    private let yourName: () -> String
    private let disk: CallPageDisk
    private let patience: TimeInterval
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var isAskedAgain = false
    /// For a folder that was given up on to answer after all.
    @ObservationIgnored private var waiting: Task<Void, Never>?
    /// Where the note was looked for and was not, so that the next place a list that is out of date
    /// has for it is another one.
    @ObservationIgnored private var lost: Set<URL> = []
    @ObservationIgnored private var drawing: Task<Void, Never>?
    /// The recording the player and the waveform are of.
    @ObservationIgnored private var recording: CallRecording.File?
    /// Whether the recording was played or moved in since it was opened.
    @ObservationIgnored private var isUnderWay = false

    public convenience init(_ list: NotetakerPageModel, folder: @escaping () -> URL?, yourName: @escaping () -> String) {
        self.init(list, folder: folder, yourName: yourName, player: CallPlayer(), disk: CallPageDisk(), patience: Notetaker.listPatience)
    }

    init(_ list: NotetakerPageModel, folder: @escaping () -> URL?, yourName: @escaping () -> String, player: CallPlayer, disk: CallPageDisk,
         patience: TimeInterval) {
        (self.list, self.folder, self.yourName, self.player, self.disk, self.patience) = (list, folder, yourName, player, disk, patience)
        player.moved = { [weak self] in self?.moved() }
        list.changed = { [weak self] in self?.listChanged() }
    }

    /// The note, for the buttons that open and show it, while there is one: a call being recorded
    /// has one already.
    public var note: URL? { page?.trouble == .gone ? nil : page?.note ?? page?.id.flatMap { list.listing?.atWork[$0] } }

    // MARK: Open and closed

    public func open(_ call: ListedCall) { open(CallPage(call: call)) }
    public func open(_ call: CallInHand) { open(CallPage(inHand: call)) }

    private func open(_ page: CallPage) {
        close()
        (self.page, lost) = (page, [])
        read()
    }

    /// Back to the list, or the page is out of sight: nothing is played for a page nobody looks at.
    public func close() {
        reading?.cancel()
        waiting?.cancel()
        (reading, waiting, page) = (nil, nil, nil)
        take(nil)
    }

    // MARK: Reading the note

    /// Reads the note anew: as the list is, whenever the app comes to the front and whenever
    /// something became of a call.
    public func read() {
        guard let page, let url = page.note, page.body != .atWork else { return }
        guard reading == nil else {
            isAskedAgain = true
            return
        }
        reading = Task {
            repeat {
                isAskedAgain = false
                await read(url)
            } while isAskedAgain && !Task.isCancelled && self.page?.note == url
            guard !Task.isCancelled else { return }
            reading = nil
            // Found in another place meanwhile.
            if let next = self.page?.note, next != url { read() }
        }
    }

    /// Returns once the reading under way is done, or was called off.
    public func isRead() async { await reading?.value }

    private func read(_ url: URL) async {
        guard let id = page?.id, let isWaiting = page?.isWaiting else { return }
        let root = root(of: url, isWaiting: isWaiting)
        let answer = await Notetaker.answer(of: root, within: patience, for: .look) { [disk, yourName = yourName()] in
            disk.read(id, at: url, in: root, isWaiting: isWaiting, yourName: yourName)
        }
        guard !Task.isCancelled, var page else { return }
        page.trouble = switch answer {
        case .note?: nil
        case .gone?: .gone
        case .notDownloaded?: .notDownloaded
        case .unreadable?: .unreadable
        case nil: .silent
        }
        if page.trouble == .gone { lost.insert(url) }
        if case .note(let note, let recording)? = answer {
            (page.answer, page.call, lost) = (answer, note.call, [])
            if case .there(let file) = recording { take(file) } else { take(nil) }
        }
        self.page = page
        moved()
        if page.trouble == .gone { listChanged() }
        if page.trouble == .silent {
            waiting?.cancel()
            waiting = Task {
                await Notetaker.listAnswered(by: root, to: .look)
                if !Task.isCancelled, self.page?.trouble == .silent { read() }
            }
        }
    }

    /// The folder a question about the note is counted on: the notes folder where the note is in it,
    /// so that one that hangs is asked nothing more, and the note's own otherwise.
    private func root(of note: URL, isWaiting: Bool) -> URL {
        if !isWaiting, let folder = folder(), note.path.hasPrefix(folder.path + "/") { return folder }
        return note.deletingLastPathComponent()
    }

    /// The list was read, or the app knows more of a call it has in hand.
    private func listChanged() {
        guard var page, let id = page.id else { return }
        if let inHand = list.callsInHand.first(where: { $0.id == id }) {
            page.inHand = inHand
        } else if let call = page.call ?? listed(id) {
            // The list has it now, and its note says how it stands.
            (page.call, page.inHand) = (call, nil)
        }
        // Not where it was: it may have been renamed, or moved from this Mac into the notes folder.
        if page.trouble == .gone, page.inHand == nil, let found = listed(id) { page.call = found }
        guard let before = self.page, page != before else { return }
        self.page = page
        if page.note != before.note { read() }
    }

    private func listed(_ id: UUID) -> ListedCall? { list.listing?.calls.first { $0.call == id && !lost.contains($0.note) } }

    // MARK: Files in a cloud

    /// Downloads the note or the recording, which a person asked for: it may be a hundred megabytes
    /// over a connection they pay for. On a thread of its own, for as long as it takes.
    public func fetch(_ url: URL) {
        guard fetching.insert(url).inserted else { return }
        notFetched.remove(url)
        DispatchQueue(label: "SpeechText.CallPageModel.fetch", qos: .userInitiated).async { [disk] in
            var isHere = true
            do { try disk.fetch(url) } catch {
                isHere = false
                dlog("Notetaker", "a file was not downloaded: \(logged(error))", level: .error)
            }
            Task { @MainActor [isHere] in
                self.fetching.remove(url)
                if !isHere { self.notFetched.insert(url) }
                self.read()
            }
        }
    }

    // MARK: The recording

    /// The recording is read once, however often the note is.
    private func take(_ file: CallRecording.File?) {
        guard file != recording || file == nil else { return }
        drawing?.cancel()
        (recording, waveform, isUnderWay, isFollowing) = (file, nil, false, true)
        guard let file else { return player.unload() }
        player.load(file)
        drawing = Task {
            let began = DispatchTime.now()
            let drawn = try? await CallWaveform.read(file.url)
            guard !Task.isCancelled else { return }
            waveform = drawn
            dlog("Notetaker", """
                read the recording of \(Int(file.length)) s in \
                \((DispatchTime.now().uptimeNanoseconds - began.uptimeNanoseconds) / 1_000_000) ms, drawn: \(drawn != nil)
                """)
        }
    }

    /// What plays can always be stopped.
    public var canPress: Bool { player.length > 0 && (!isHeldBack || player.state != .paused) }

    public func press() {
        guard player.state == .paused else { return player.pause() }
        guard !isHeldBack else { return }
        (isUnderWay, isFollowing) = (true, true)
        player.play()
    }

    public func move(to time: TimeInterval) {
        (isUnderWay, isFollowing) = (true, true)
        player.seek(to: time)
    }

    /// A click on a line's time plays from there.
    public func play(from line: CallPageNote.Line) {
        move(to: TimeInterval(line.said.time))
        if !isHeldBack { player.play() }
    }

    public func scrolled(isSaidInView: Bool) { isFollowing = isSaidInView }

    private func moved() {
        guard case .note(let note, _)? = page?.body, isUnderWay else {
            said = nil
            return
        }
        let said = note.said(at: player.time)
        if self.said != said { self.said = said }
    }

    #if DEBUG
    /// Shows what is made up, for a picture: nothing is read and nothing can be played. `note` is a
    /// note's text, and `length` its recording's, drawn as two people who take turns and stopped at
    /// `time`.
    public func pose(_ posed: CallPage, note: String? = nil, length: TimeInterval? = nil, at time: TimeInterval = 0) {
        close()
        page = posed
        guard let note, let url = posed.note, let read = CallPageNote(note, at: url, isWaiting: false, yourName: "") else { return }
        page?.answer = .note(read, length.map { .there(CallRecording.File(url: url, length: $0, size: 0, changed: 0)) } ?? .notKept)
        guard let length else { return }
        func track(_ turn: Int) -> [UInt16] {
            (0..<Int(length * 10)).map { step in
                step / 130 % 2 == turn ? UInt16(1_500 + 12_000 * abs(sin(Double(step) * 0.11) * sin(Double(step) * 0.023 + Double(turn)))) : 40
            }
        }
        (waveform, isUnderWay) = (CallWaveform(microphone: track(1), call: track(0)), time > 0)
        player.pose(time, of: length)
        moved()
    }
    #endif
}
