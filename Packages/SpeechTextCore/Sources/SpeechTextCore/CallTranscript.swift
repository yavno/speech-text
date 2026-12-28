// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// What was said in a call: the lines of both tracks in the order they were said, the ones not
/// transcribed yet and the ones that could not be among them. A change is returned as the record
/// the journal takes of it, and nil when there was nothing to change: a line a person edited is
/// left alone by anything that comes later, and so is one that has its text.
///
/// Speakers inside the call track and a line's language join here, each as one more change to a line;
/// until then the call track is one speaker.
public struct CallTranscript: Equatable, Sendable {
    public private(set) var lines: [CallLine] = []

    init(_ lines: [CallLine] = []) {
        for line in lines { add(line) }
    }

    subscript(_ id: UUID) -> CallLine? { lines.first { $0.id == id } }

    /// A line heard, put where it was said: lines come as they are cut, and a long one on one
    /// track after several of the other's.
    @discardableResult
    mutating func add(_ line: CallLine) -> CallJournalRecord {
        lines.insert(line, at: (lines.lastIndex { !Self.isBefore(line, $0) }).map { $0 + 1 } ?? 0)
        return .line(line)
    }

    /// What the line turned out to be. One with nothing in it is no line.
    mutating func answer(_ id: UUID, text: String, language: String?) -> CallJournalRecord? {
        guard let index = owed(id) else { return nil }
        guard !text.isEmpty else {
            lines.remove(at: index)
            return .lineRemoved(id)
        }
        (lines[index].text, lines[index].language, lines[index].missing) = (text, language, nil)
        return .line(lines[index])
    }

    /// Takes out the user's lines that only say again what the others said at that moment: echo that the
    /// filter let through. Asked of `echoed` alone, the lines whose sound was mostly echo: whoever
    /// repeats a phrase after a teacher says the same words, and says them.
    mutating func dropEcho(among echoed: Set<UUID>) -> [CallJournalRecord] {
        guard !echoed.isEmpty else { return [] }
        let theirs = lines.filter { $0.track == .call && $0.missing == nil }
        let dropped = lines.filter { line in
            guard echoed.contains(line.id), line.missing == nil, !line.isEdited else { return false }
            let words = Self.words(line.text), near = theirs.filter { $0.start < line.end + 1 && line.start - 1 < $0.end }
            let said = Set(near.flatMap { Self.words($0.text) })
            return words.count >= STTTuning.callEchoWords.fewest
                && Double(words.count { said.contains($0) }) >= STTTuning.callEchoWords.share * Double(words.count)
        }.map(\.id)
        lines.removeAll { dropped.contains($0.id) }
        return dropped.map { .lineRemoved($0) }
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Takes out a line that is no part of the call, unless a person has written it.
    mutating func remove(_ id: UUID) -> CallJournalRecord? {
        guard let index = lines.firstIndex(where: { $0.id == id }), !lines[index].isEdited else { return nil }
        lines.remove(at: index)
        return .lineRemoved(id)
    }

    mutating func fail(_ id: UUID) -> CallJournalRecord? {
        guard let index = owed(id), lines[index].missing != .failed else { return nil }
        lines[index].missing = .failed
        return .line(lines[index])
    }

    /// A person's own words for a line, whatever it was before.
    mutating func edit(_ id: UUID, text: String) -> CallJournalRecord? {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return nil }
        (lines[index].text, lines[index].missing, lines[index].isEdited) = (text, nil, true)
        return .line(lines[index])
    }

    /// What is wrong with the lines, `recorded` seconds into the call: the last two that were sent
    /// could not be transcribed, since one may be a clip that no vendor takes; or the oldest without
    /// its text has waited too long. Nil again as soon as they come.
    func trouble(at recorded: TimeInterval) -> CallLinesTrouble? {
        let sent = lines.filter { $0.missing != .waiting }.suffix(2)
        if sent.count == 2, sent.allSatisfy({ $0.missing == .failed }) { return .failing }
        guard let oldest = lines.first(where: { $0.missing == .waiting }) else { return nil }
        return recorded - oldest.end > STTTuning.callLateSeconds ? .late : nil
    }

    /// A line an answer is for: one that has its text, a person's included, is owed nothing.
    private func owed(_ id: UUID) -> Int? {
        lines.firstIndex { $0.id == id && $0.missing != nil }
    }

    /// By when they began, the user's first of two that began at once.
    private static func isBefore(_ a: CallLine, _ b: CallLine) -> Bool {
        a.start != b.start ? a.start < b.start : a.track == .microphone && b.track == .call
    }
}
