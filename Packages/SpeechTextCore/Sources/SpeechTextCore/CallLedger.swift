// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// What one call came to: how long it was, and what was sent to be transcribed. Amounts and
/// durations, and nothing of what was said, of who said it or of the app it was in.
public struct CallUse: Codable, Equatable, Sendable {
    /// One model's requests, summed: an hour of a call makes hundreds. A price is not kept, as
    /// History's ledger keeps none (`UsagePrices`).
    struct Requests: Codable, Equatable, Sendable {
        var vendor: Provider
        var model: String
        var count = 0
        var failed = 0
        /// The audio sent, in seconds.
        var sent: Double = 0
        /// What the vendor said it billed, or its documented minimum, and how many requests that is known of.
        var billed: Double = 0
        var billedCount = 0
        /// What the list price is of: what was billed, and the length of an answered request
        /// where that is not known. Of it, what carried the Dictionary's words.
        var priced: Double = 0
        var pricedWithWords: Double = 0
        var inputTokens = 0
        var outputTokens = 0
    }

    public let id: UUID
    /// When it began.
    public var date: Date
    /// How long was recorded, in seconds; 0 until its recording has ended.
    public var seconds: Double = 0
    var requests: [Requests] = []

    init(id: UUID, date: Date) { (self.id, self.date) = (id, date) }

    mutating func add(_ event: UsageEvent) {
        let index = requests.firstIndex { $0.vendor == event.vendor && $0.model == event.model } ?? requests.count
        if index == requests.count { requests.append(Requests(vendor: event.vendor, model: event.model)) }
        let sent = event.audioSeconds ?? 0
        requests[index].count += 1
        requests[index].sent += sent
        guard event.succeeded else {
            // Unbilled, as far as any vendor here says (`UsageMeter.event`).
            requests[index].failed += 1
            return
        }
        if let billed = event.billedSeconds {
            requests[index].billed += billed
            requests[index].billedCount += 1
        }
        requests[index].priced += event.billedSeconds ?? sent
        if event.keyterms ?? 0 > 0 { requests[index].pricedWithWords += event.billedSeconds ?? sent }
        requests[index].inputTokens += event.tokens?.inputTokens ?? 0
        requests[index].outputTokens += event.tokens?.outputTokens ?? 0
    }
}

extension CallUse.Requests {
    /// At today's list price; nil for a model with none.
    var cost: Double? {
        switch UsagePrices.speech(vendor: vendor, model: model) {
        case .free: 0
        case .listed(let rates): rates.cost(seconds: priced - pricedWithWords, keyterms: nil) + rates.cost(seconds: pricedWithWords, keyterms: 1)
        case .notPriced: nil
        }
    }
}

/// The calls' ledger, apart from History's, which is dictations', and kept as long: a small file for
/// each call, written anew at every request. So a crash loses the count of one at the most, a file
/// that cannot be read costs its call and no other, and two calls with lines to send at once write
/// two files.
///
/// Under a lock and no actor, so that a quit can let go of a session's calls before it returns.
public final class CallLedger: Sendable {
    private let folder: URL
    private let sessionStart: Date
    private let lock = NSLock()
    /// When the user last cleared it, under `lock`.
    private nonisolated(unsafe) var cleared = Date.distantPast

    /// `sessionStart` is when this run of the app began, which *Don't keep* keeps from.
    init(_ folder: URL, sessionStart: Date = Date()) { (self.folder, self.sessionStart) = (folder, sessionStart) }

    /// A request was made for a call. `began` is the call's, for one whose file is gone by then: its line
    /// may have waited past the time History keeps, and is not to count as a call of today.
    /// One that was on its way when the user cleared them is not counted: it would bring its call back.
    func add(_ event: UsageEvent, to id: UUID, began: Date? = nil) {
        change(id, began: began ?? event.date, asked: event.date) { $0.add(event) }
    }

    /// A call's recording has ended.
    func recorded(_ id: UUID, began: Date, seconds: Double) { change(id, began: began) { ($0.date, $0.seconds) = (began, seconds) } }

    private var files: [URL] { (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] }

    /// The calls History's setting keeps. What it does not is deleted here, whoever asks, so that
    /// nothing else has to remember to: a line may come for a call that has had its time.
    public func calls(kept retention: HistoryRetention, now: Date = Date()) -> [CallUse] {
        lock.withLock { keep(retention, now: now, from: sessionStart) }
    }

    /// At quit: what *Don't keep* kept for this session goes now, as History's does.
    public func quit(kept retention: HistoryRetention) {
        lock.withLock { _ = keep(retention, now: Date(), from: .distantFuture) }
    }

    private func keep(_ retention: HistoryRetention, now: Date, from sessionStart: Date) -> [CallUse] {
        let oldest = retention.cutoff(now: now, sessionStart: sessionStart) ?? .distantPast
        return files.compactMap { url -> CallUse? in
            let call = Self.read(url)
            // One that cannot be read goes by when it was last written.
            let date = call?.date ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let date, date < oldest else { return call }
            try? FileManager.default.removeItem(at: url)
            return nil
        }.sorted { $0.date < $1.date }
    }

    /// *Clear History*: every call goes, the files that cannot be read too.
    public func clear() {
        lock.withLock {
            cleared = Date()
            for url in files { try? FileManager.default.removeItem(at: url) }
        }
    }

    private static func read(_ url: URL) -> CallUse? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(CallUse.self, from: $0) } }

    private func change(_ id: UUID, began: Date, asked: Date = .distantFuture, _ change: (inout CallUse) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard asked >= cleared else { return }
        let url = folder.appendingPathComponent("\(id.uuidString.lowercased()).json", isDirectory: false)
        let before = Self.read(url)
        var after = before ?? CallUse(id: id, date: began)
        change(&after)
        guard after != before else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(after).write(to: url, options: .atomic)
        } catch {
            dlog("Notetaker", "the calls' ledger could not be written: \(logged(error))", level: .error)
        }
    }
}
