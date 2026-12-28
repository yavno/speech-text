// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - A section's text, to be drawn

/// One piece of a note's section as a page draws it: a paragraph, a heading, an item of a list or
/// a task. No more of Markdown than a summary holds; what is not known here is a paragraph that
/// shows its own marks, so nothing the note says is lost.
public struct NoteBlock: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case paragraph
        case heading
        /// What stands before it: "•", or the number as it was typed, "3.".
        case item(String)
        case task(isDone: Bool)
    }

    public var kind: Kind
    /// How deep in its list it is, from 0.
    public var level: Int
    /// With its emphasis. A link is its words and leads nowhere.
    public var text: AttributedString
    /// Whether the note has more of it than is drawn (`drawn`).
    public var isCut: Bool

    /// The blocks `text` holds. A line with no mark of its own goes on with the block above it, as
    /// Markdown has it, unless a blank line is between them.
    public static func blocks(in text: String) -> [NoteBlock] {
        var blocks: [(kind: Kind, level: Int, text: String)] = []
        // How far in each list now open is set: an item set further than the last is in a list of
        // its own.
        var indents: [Int] = []
        var goesOn = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let content = line.trimmingCharacters(in: .whitespaces)
            if content.isEmpty {
                goesOn = false
            } else if let (kind, rest) = marked(content) {
                if kind == .heading { indents = [] } else {
                    while let last = indents.last, last > indent { indents.removeLast() }
                    if indents.last != indent { indents.append(indent) }
                }
                blocks.append((kind, max(0, indents.count - 1), rest))
                goesOn = kind != .heading
            } else if goesOn {
                blocks[blocks.count - 1].text += " " + content
            } else {
                indents = []
                blocks.append((.paragraph, 0, content))
                goesOn = true
            }
        }
        return blocks.map {
            let text = drawn($0.text)
            return NoteBlock(kind: $0.kind, level: $0.level, text: inline(text.0), isCut: text.isCut)
        }
    }

    /// What a line's mark makes of it, and the rest of the line.
    private static func marked(_ line: String) -> (Kind, String)? {
        if let match = line.wholeMatch(of: /#{1,6}\s+(.+)/) { return (.heading, String(match.1)) }
        if let match = line.wholeMatch(of: /[-*+]\s+\[([ xX])\]\s+(.+)/) { return (.task(isDone: match.1 != " "), String(match.2)) }
        if let match = line.wholeMatch(of: /[-*+]\s+(.+)/) { return (.item("•"), String(match.1)) }
        if let match = line.wholeMatch(of: /(\d{1,9})[.)]\s+(.+)/) { return (.item("\(match.1)."), String(match.2)) }
        return nil
    }

    /// Foundation reads the emphasis. It knows no `[[Oksana]]`, which stands for its last part.
    private static func inline(_ text: String) -> AttributedString {
        let plain = text.replacing(/!?\[\[(?:[^\[\]|]*\|)?([^\[\]|]+)\]\]/) { String($0.1) }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        guard var read = try? AttributedString(markdown: plain, options: options) else { return AttributedString(plain) }
        read.link = nil
        read.imageURL = nil
        return read
    }
}
