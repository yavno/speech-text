// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

/// What the Notetaker page has to show and when it is read: the list of calls, and the calls in
/// hand above it. A call is in one of the two from its first second on, whatever the folder does:
/// it leaves the calls in hand only when a list read since it was saved answers for it
/// (`CallListing.answers`), in the same step as that list is shown.
@MainActor @Observable
public final class NotetakerPageModel {
    public private(set) var callsInHand: [CallInHand] = []
    /// As it was last read; nil until it was. It may be of the folder chosen before
    /// (`CallListing.of`).
    public private(set) var listing: CallListing?

    private struct InHand {
        var call: CallSession
        /// Nil until the call is saved, or could not be.
        var outcome: CallOutcome?
    }

    /// A reading under way, of one folder.
    private final class Reading {
        let folder: URL?
        var isAskedAgain = false
        var task: Task<Void, Never>?
        init(_ folder: URL?) { self.folder = folder }
    }

    /// Told whenever either may have changed, for the page of the one call that is open
    /// (`CallPageModel`).
    @ObservationIgnored var changed: () -> Void = {}

    private let notetaker: Notetaker
    private let folder: () -> URL?
    @ObservationIgnored private var inHand: [InHand] = []
    @ObservationIgnored private var stopping: CallSession?
    @ObservationIgnored private var reading: Reading?
    /// Folders given up on, whose answer is waited for.
    @ObservationIgnored private var awaited: Set<String> = []

    /// `folder` is the notes folder chosen now.
    public init(_ notetaker: Notetaker, folder: @escaping () -> URL?) {
        (self.notetaker, self.folder) = (notetaker, folder)
    }

    // MARK: The calls in hand

    /// A call that began, or one that is being saved once more.
    public func took(_ call: CallSession) {
        let id = call.start.id
        inHand.removeAll { $0.call === call }
        inHand.append(InHand(call: call))
        // Saved once more, it may be in the list already, as it was.
        listing?.calls.removeAll { $0.call == id }
        refresh(stopping: stopping)
    }

    /// What became of a call, and again when its note was moved since.
    public func saved(_ outcome: CallOutcome) {
        guard let index = inHand.firstIndex(where: { $0.call.start.id == outcome.id }) else { return }
        inHand[index].outcome = outcome
        refresh(stopping: stopping)
    }

    /// Looks at the sessions again, which are not observable: every second while one is recorded.
    /// `stopping` is one whose stop was asked for and is not made yet.
    public func refresh(stopping: CallSession?) {
        self.stopping = stopping
        // The newest first, as the days under them are.
        let shown = inHand.reversed().map { entry in
            let call = entry.call, start = call.start
            return CallInHand(id: start.id, app: start.app, started: start.started.date,
                              banner: CallBanner(callName: call.name, phase: call.phase, recorded: call.recorded,
                                                 isStopping: call === stopping, ending: call.ending),
                              outcome: entry.outcome, lasted: entry.outcome == nil ? nil : call.recorded)
        }
        if callsInHand != shown { callsInHand = shown }
        changed()
    }

    // MARK: The list

    /// Whether the page is in sight. Nothing is read for a page nobody looks at; what it last
    /// showed, and the calls saved since, are there when it opens again, until it has been read.
    @ObservationIgnored public var isOpen = false {
        didSet {
            guard !isOpen else { return read() }
            reading?.task?.cancel()
            reading = nil
        }
    }

    /// Whether the folder chosen now is being read.
    public var isReading: Bool { reading.map { $0.folder?.path == folder()?.path } ?? false }

    /// Reads the list, if the page is in sight. One reading of a folder at a time: asked for during
    /// one it is made once more after it, not instead of it, or a folder that takes longer than the
    /// user stays away would never be read to its end. Another folder's waits for nothing.
    public func read() {
        guard isOpen else { return }
        let folder = folder()
        if let reading, reading.folder?.path == folder?.path {
            reading.isAskedAgain = true
            return
        }
        reading?.task?.cancel()
        let reading = Reading(folder)
        self.reading = reading
        reading.task = Task {
            repeat {
                reading.isAskedAgain = false
                let saved = Set(inHand.filter { $0.outcome != nil }.map(\.call.start.id))
                let found = await notetaker.calls(in: folder, early: { early in
                    if listing?.of(folder) == nil { show(early, savedBefore: saved) }
                })
                guard let found, !Task.isCancelled else { return }
                show(found, savedBefore: saved)
                if let folder, found.answer == .silent { readOnceAnswered(folder) }
            } while reading.isAskedAgain
            if self.reading === reading { self.reading = nil }
        }
    }

    private func show(_ found: CallListing, savedBefore saved: Set<UUID>) {
        listing = found.following(listing)
        inHand.removeAll { saved.contains($0.call.start.id) && found.answers(for: $0.call.start.id) }
        refresh(stopping: stopping)
    }

    /// A folder that was given up on is read again by itself once it has answered.
    private func readOnceAnswered(_ folder: URL) {
        guard awaited.insert(folder.path).inserted else { return }
        Task {
            await Notetaker.listAnswered(by: folder)
            awaited.remove(folder.path)
            if self.folder()?.path == folder.path { read() }
        }
    }

    #if DEBUG
    /// Shows what is made up, for a picture. The page is not to be open.
    public func pose(_ listing: CallListing?, _ callsInHand: [CallInHand]) {
        (self.listing, self.callsInHand) = (listing, callsInHand)
    }
    #endif
}
