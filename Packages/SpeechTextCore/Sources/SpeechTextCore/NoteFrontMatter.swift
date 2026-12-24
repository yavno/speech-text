// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - A note's front matter

/// A call note's front matter, read and written as the small part of YAML the note uses:
/// flat keys whose values are strings, quoted or not, dates, and lists — inline, or one
/// item a line as Obsidian's Properties write them once the user edits a list there. No
/// YAML package: the note needs this much, and a dependency is not taken for it
/// (docs/decisions.md › Front matter without a YAML package).
///
/// Every key keeps its own lines. A key the app does not write, a comment, a blank line, a
/// value in a form this reader does not take (a nested map, a block of text) is kept as it
/// was, byte for byte; the app replaces only a key it writes, and only when the value
/// changed, so a list the user reflowed keeps its form while it says the same.
public struct FrontMatter: Equatable, Sendable {
    public enum Value: Equatable, Sendable {
        case text(String)
        case list([String])
    }

    /// How a value is written. Names are always quoted, as the note's example has them;
    /// dates and numbers never are, so that a reader takes them for what they are.
    public enum Quoting: Sendable {
        case whenNeeded
        case always
        case never
    }

    /// A key and the lines it runs to (an indented line, a list item), or a line that is no
    /// key — a comment, a blank line, something this reader does not take — kept as it was.
    struct Item: Equatable, Sendable {
        var key: String?
        var raw: String
    }

    var items: [Item]

    /// What lies between the opening `---` and the closing one. Blank lines inside a key's
    /// lines — between two items of a list — are its own, so that the key is replaced whole or
    /// not at all; blank lines after it are not.
    init(raw: Substring) {
        items = []
        var blanks: [Substring] = []
        for line in physicalLines(raw) {
            let content = Self.scalars(lineContent(line))
            if isBlank(line) {
                blanks.append(line)
            } else if let last = items.indices.last, items[last].key != nil, Self.continues(content) {
                items[last].raw += blanks.joined() + line
                blanks = []
            } else {
                items += blanks.map { Item(key: nil, raw: String($0)) }
                blanks = []
                items.append(Item(key: Self.keyAndValue(content)?.key, raw: String(line)))
            }
        }
        items += blanks.map { Item(key: nil, raw: String($0)) }
    }

    public init() { items = [] }

    public var keys: [String] { items.compactMap(\.key) }

    /// Whether this is front matter beyond doubt: every line a key, a line a key runs on to,
    /// or a blank one; no key of `owned` twice, and each that is there readable, so that
    /// writing it loses nothing — but for those in `left`, which a write leaves as they are
    /// when it cannot read them. A heading, a comment, a marker or a sentence is none of these
    /// — which is what a deleted closing `---` leaves between the opening one and a later rule
    /// in the note's body, a rule that would otherwise be taken for the front matter's end.
    /// A key of the user's may be there twice: it is theirs, and only kept.
    func isCertain(owning owned: [String], leaving left: Set<String> = []) -> Bool {
        guard items.allSatisfy({ $0.key != nil || isBlank(Substring($0.raw)) }) else { return false }
        return owned.allSatisfy { key in
            let count = keys.lazy.filter { $0 == key }.count
            return count == 0 || (count == 1 && (left.contains(key) || self[key] != nil))
        }
    }

    /// Whether `key` holds nothing: no value, an empty string, or `null`, `Null`, `NULL` or `~`
    /// unquoted — a quoted `"null"` is the word, and a value that is only a comment is not
    /// nothing, since a person who writes `tags: #work` means a tag.
    func holdsNothing(_ key: String) -> Bool {
        guard let raw = items.first(where: { $0.key == key })?.raw, case .text(let text)? = Self.value(of: raw),
              let line = physicalLines(Substring(raw)).first,
              let (_, after) = Self.keyAndValue(Self.scalars(lineContent(line))) else { return false }
        let written = Self.trimmed(after)
        guard let first = written.first else { return true }
        if first == "#" { return false }
        if first == "\"" || first == "'" { return text.isEmpty }
        return Self.nulls.contains(text)
    }

    /// The list under `key` when every item in it is text: quoted, or plain and read by YAML as
    /// text — not null, a number, a map or anything else. Nil otherwise.
    func textList(_ key: String) -> [String]? {
        guard case .list(let list)? = items.first(where: { $0.key == key }).flatMap({ Self.value(of: $0.raw, textOnly: true) })
        else { return nil }
        return list
    }

    /// The list under `key` without its nulls, as a person means a list: an unquoted `null` in it
    /// is nothing, and a quoted one the word.
    func listWithoutNulls(_ key: String) -> [String]? {
        guard case .list(let list)? = items.first(where: { $0.key == key }).flatMap({ Self.value(of: $0.raw, dropsNulls: true) })
        else { return nil }
        return list
    }

    private static let nulls: Set<String> = ["null", "Null", "NULL", "~"]

    var raw: String { items.map(\.raw).joined() }

    /// A key's value, or nil when the key is absent or written in a form this reader does
    /// not take.
    public subscript(key: String) -> Value? {
        items.first { $0.key == key }.flatMap { Self.value(of: $0.raw) }
    }

    public func text(_ key: String) -> String? {
        if case .text(let text)? = self[key] { return text }
        return nil
    }

    public func list(_ key: String) -> [String]? {
        if case .list(let list)? = self[key] { return list }
        return nil
    }

    /// Writes `value` under `key`: in the key's own place if it is there — left exactly as
    /// it was when it already says the same — or else after the last of the keys `order`
    /// puts before it, so a new note's keys come out in that order and a reordered note's
    /// stay where the user put them.
    mutating func set(_ key: String, _ value: Value, quoting: Quoting = .whenNeeded, order: [String], newline: String) {
        let line = Self.line(key, value, quoting: quoting, newline: newline)
        if let index = items.firstIndex(where: { $0.key == key }) {
            if Self.value(of: items[index].raw) != value { items[index].raw = line }
            return
        }
        let rank = order.firstIndex(of: key) ?? order.count
        let before = Set(order.prefix(rank))
        let after = Set(order.dropFirst(rank + 1))
        if let last = items.lastIndex(where: { $0.key.map(before.contains) == true }) {
            items.insert(Item(key: key, raw: line), at: last + 1)
        } else if let first = items.firstIndex(where: { $0.key.map(after.contains) == true }) {
            items.insert(Item(key: key, raw: line), at: first)
        } else {
            if let last = items.indices.last, !items[last].raw.hasLineEnd { items[last].raw += newline }
            items.append(Item(key: key, raw: line))
        }
    }

    // MARK: Reading

    // Read scalar by scalar, never by Character: a value that opens with a combining mark, a
    // joiner, a variation selector or an emoji modifier makes one Character with the space
    // before it, and the colon would no longer be followed by a space.
    private typealias Scalars = ArraySlice<Unicode.Scalar>

    private static func scalars(_ text: Substring) -> Scalars { ArraySlice(text.unicodeScalars) }

    private static func string(_ scalars: Scalars) -> String { String(String.UnicodeScalarView(scalars)) }

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || scalar == "\t" }

    /// Spaces and tabs off both ends, the only whitespace YAML takes off a value.
    private static func trimmed(_ scalars: Scalars) -> Scalars {
        guard let first = scalars.firstIndex(where: { !isSpace($0) }) else { return scalars[scalars.endIndex...] }
        return scalars[first...scalars.lastIndex(where: { !isSpace($0) })!]
    }

    /// A line that belongs to the key above it: indented, or a list item, which YAML also
    /// allows at the key's own column.
    private static func continues(_ content: Scalars) -> Bool {
        guard let first = content.first else { return false }
        return isSpace(first) || (first == "-" && (content.count == 1 || isSpace(content[content.startIndex + 1])))
    }

    /// The key a line opens and what follows its colon, or nil for a comment, a blank line or a
    /// line that opens none. The colon is the first one followed by a space or the end of the
    /// line, as in YAML, so a key may hold a colon of its own; a quoted key ends at its quote.
    private static func keyAndValue(_ content: Scalars) -> (key: String, value: Scalars)? {
        guard let first = content.first, first != "#", !isSpace(first), first != "-" else { return nil }
        if first == "\"" || first == "'" {
            guard let (key, rest) = quoted(content), rest.first == ":",
                  rest.count == 1 || isSpace(rest[rest.startIndex + 1]) else { return nil }
            return (key, rest.dropFirst())
        }
        var index = content.startIndex
        while index < content.endIndex {
            if content[index] == ":", index + 1 == content.endIndex || isSpace(content[index + 1]) {
                let key = trimmed(content[..<index])
                return key.isEmpty ? nil : (string(key), content[(index + 1)...])
            }
            index += 1
        }
        return nil
    }

    private static func value(of raw: String, textOnly: Bool = false, dropsNulls: Bool = false) -> Value? {
        let lines = physicalLines(Substring(raw)).map { scalars(lineContent($0)) }
        guard let first = lines.first, let (_, after) = keyAndValue(first) else { return nil }
        var rest = trimmed(after)
        // A comment where the value would be leaves no value, as YAML reads it.
        if rest.first == "#" { rest = rest[rest.endIndex...] }
        let more = lines.dropFirst().filter { !trimmed($0).isEmpty }
        if rest.isEmpty {
            if more.isEmpty { return .text("") }
            var list: [String] = []
            // The items of one list stand at one indentation: YAML takes one set deeper for more
            // of the text above it, and refuses one set shallower.
            let indentation = more[more.startIndex].prefix(while: isSpace)
            for line in more {
                let item = line.drop(while: isSpace)
                guard line.prefix(while: isSpace) == indentation, item.first == "-",
                      item.count == 1 || isSpace(item[item.startIndex + 1]) else { return nil }
                guard let value = scalar(item.dropFirst()) else { return nil }
                if textOnly, !isQuoted(item.dropFirst()), needsQuotes(value, inList: false) { return nil }
                if dropsNulls, !isQuoted(item.dropFirst()), nulls.contains(value) { continue }
                list.append(value)
            }
            return .list(list)
        }
        guard more.isEmpty else { return nil }
        if rest.first == "[" { return flowList(rest, textOnly: textOnly, dropsNulls: dropsNulls).map(Value.list) }
        return scalar(rest).map(Value.text)
    }

    private static func isQuoted(_ text: Scalars) -> Bool {
        let first = trimmed(text).first
        return first == "\"" || first == "'"
    }

    /// A scalar as YAML reads it: double-quoted with its escapes, single-quoted with `''`,
    /// or plain up to a comment. Nil for what this reader does not take — an anchor, a tag,
    /// a block of text, a map.
    static func scalar(_ text: Substring) -> String? { scalar(scalars(text)) }

    private static func scalar(_ text: Scalars) -> String? {
        let text = trimmed(text)
        guard let first = text.first else { return "" }
        if first == "\"" || first == "'" {
            guard let (value, rest) = quoted(text) else { return nil }
            let tail = trimmed(rest)
            return tail.isEmpty || tail.first == "#" ? value : nil
        }
        if "[]{}|>&*!%@`".unicodeScalars.contains(first) { return nil }
        var end = text.endIndex
        if let comment = text.indices.first(where: { $0 > text.startIndex && text[$0] == "#" && isSpace(text[$0 - 1]) }) {
            end = comment
        }
        return string(trimmed(text[..<end]))
    }

    /// The quoted string at the start of `text`, and what follows its closing quote. In double
    /// quotes a backslash opens one of the escapes YAML defines (YAML 1.2, 5.7), and any other
    /// makes it no string a reader takes.
    private static func quoted(_ text: Scalars) -> (String, Scalars)? {
        let quote = text.first!
        var value = String.UnicodeScalarView()
        var index = text.startIndex + 1
        while index < text.endIndex {
            let scalar = text[index]
            index += 1
            if scalar == quote {
                if quote == "'", index < text.endIndex, text[index] == "'" {
                    value.append("'")
                    index += 1
                    continue
                }
                return (String(value), text[index...])
            }
            guard quote == "\"", scalar == "\\" else {
                value.append(scalar)
                continue
            }
            guard index < text.endIndex else { return nil }
            let escape = text[index]
            index += 1
            switch escape {
            case " ", "\"", "/", "\\", "\t": value.append(escape)
            case "0": value.append("\0")
            case "a": value.append("\u{07}")
            case "b": value.append("\u{08}")
            case "t": value.append("\t")
            case "n": value.append("\n")
            case "v": value.append("\u{0B}")
            case "f": value.append("\u{0C}")
            case "r": value.append("\r")
            case "e": value.append("\u{1B}")
            case "N": value.append("\u{85}")
            case "_": value.append("\u{A0}")
            case "L": value.append("\u{2028}")
            case "P": value.append("\u{2029}")
            case "x", "u", "U":
                let digits = escape == "x" ? 2 : escape == "u" ? 4 : 8
                guard index + digits <= text.endIndex, text[index..<index + digits].allSatisfy(\.properties.isASCIIHexDigit),
                      let code = UInt32(string(text[index..<index + digits]), radix: 16), let scalar = Unicode.Scalar(code) else {
                    return nil
                }
                value.append(scalar)
                index += digits
            default: return nil
            }
        }
        return nil
    }

    /// `[a, "b, c", 'd']`, or nil for a list with a list or a map inside it.
    private static func flowList(_ text: Scalars, textOnly: Bool = false, dropsNulls: Bool = false) -> [String]? {
        var body = text.dropFirst()
        var items: [String] = []
        while true {
            body = body.drop(while: isSpace)
            guard let first = body.first else { return nil }
            if first == "]" {
                let tail = trimmed(body.dropFirst())
                return tail.isEmpty || tail.first == "#" ? items : nil
            }
            if first == "\"" || first == "'" {
                guard let (value, rest) = quoted(body) else { return nil }
                items.append(value)
                body = rest.drop(while: isSpace)
            } else {
                guard first != "[", first != "{" else { return nil }
                let end = body.firstIndex { $0 == "," || $0 == "]" } ?? body.endIndex
                guard let value = scalar(body[..<end]) else { return nil }
                if textOnly, needsQuotes(value, inList: true) { return nil }
                if !dropsNulls || !nulls.contains(value) { items.append(value) }
                body = body[end...]
            }
            if body.first == "," { body = body.dropFirst() } else if body.first != "]" { return nil }
        }
    }

    // MARK: Writing

    static func line(_ key: String, _ value: Value, quoting: Quoting, newline: String) -> String {
        switch value {
        case .text(let text):
            return "\(key): \(scalarText(text, quoting: quoting, inList: false))\(newline)"
        case .list(let list):
            let items = list.map { scalarText($0, quoting: quoting, inList: true) }
            return "\(key): [\(items.joined(separator: ", "))]\(newline)"
        }
    }

    static func scalarText(_ text: String, quoting: Quoting, inList: Bool) -> String {
        switch quoting {
        case .never: text
        case .always: doubleQuoted(text)
        case .whenNeeded: needsQuotes(text, inList: inList) ? doubleQuoted(text) : text
        }
    }

    /// Whether a plain scalar would be read as something else — a number, a date, true or
    /// null, a list, a comment — or not read as it was written: one that opens with a scalar
    /// that joins the one before it, a space of any kind at either end, an invisible one.
    static func needsQuotes(_ text: String, inList: Bool) -> Bool {
        let scalars = Array(text.unicodeScalars)
        guard let first = scalars.first, let last = scalars.last else { return true }
        if first.properties.isWhitespace || last.properties.isWhitespace || last == ":" || joins(first) { return true }
        if "-?:,[]{}#&*!|>'\"%@`".unicodeScalars.contains(first) { return true }
        for (a, b) in zip(scalars, scalars.dropFirst()) where (a == ":" && isSpace(b)) || (isSpace(a) && b == "#") { return true }
        // In a list in brackets a YAML 1.1 reader also ends a word at `:` and `?`.
        if inList, scalars.contains(where: { ",[]{}:?".unicodeScalars.contains($0) }) { return true }
        if scalars.contains(where: { !isPrintable($0) || $0.properties.generalCategory == .control
            || $0.properties.generalCategory == .format || $0 == "\u{2028}" || $0 == "\u{2029}" }) {
            return true
        }
        let lower = text.lowercased()
        let words = ["true", "false", "yes", "no", "on", "off", "y", "n", "null", "~", ".nan", ".inf", "-.inf", "+.inf", "=", "<<"]
        if words.contains(lower) || Double(text) != nil { return true }
        // What YAML 1.1 reads as a number, a date or a time: "1_000", "0b101", "0x1F", "017",
        // "1:20", "2026-11-25", "14:02". A value that only looks like one is quoted as well,
        // which changes nothing it says.
        let unsigned = "+-".unicodeScalars.contains(first) ? scalars.dropFirst() : scalars[...]
        let numberLike = "0123456789abcdefABCDEFxXoO_:.+-TtZz ".unicodeScalars
        if let lead = unsigned.first, ("0"..."9").contains(lead) || lead == ".",
           unsigned.allSatisfy({ numberLike.contains($0) }) {
            return true
        }
        return false
    }

    /// Whether YAML lets a scalar stand in a file at all (YAML 1.2, 5.1, `c-printable`): a
    /// strict reader refuses the whole front matter over one that is not, such as a C1 control
    /// or U+FFFE, so each is written escaped inside double quotes.
    static func isPrintable(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09, 0x0A, 0x0D, 0x20...0x7E, 0x85, 0xA0...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: true
        default: false
        }
    }

    /// A scalar that joins the one before it into one character.
    private static func joins(_ scalar: Unicode.Scalar) -> Bool {
        let properties = scalar.properties
        return properties.isGraphemeExtend || properties.isEmojiModifier || properties.generalCategory == .spacingMark
            || properties.generalCategory == .format
    }

    static func doubleQuoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            case "\u{85}", "\u{2028}", "\u{2029}", "\u{FEFF}": out += String(format: "\\u%04X", scalar.value)
            default:
                if isPrintable(scalar) {
                    out.unicodeScalars.append(scalar)
                } else if scalar.value <= 0xFF {
                    out += String(format: "\\x%02X", scalar.value)
                } else {
                    out += String(format: "\\u%04X", scalar.value)
                }
            }
        }
        return out + "\""
    }
}

// MARK: - A date with its offset

/// A moment as a note writes it: `2026-11-25T14:02:17+02:00`, the time on the user's clock
/// with the offset it had, so the note says when the call was where it was held and still
/// names one instant. Whole seconds; the offset is the one at that instant, so a call that
/// crosses a change of clocks keeps the offset it started with.
public struct NoteDate: Hashable, Codable, Sendable {
    public var date: Date
    /// Never past `furthest` either way, whatever it was made from, so that the date always has a
    /// clock to be written on and reads back.
    public let secondsFromGMT: Int

    /// The furthest offset a time zone can have, and the furthest `init(text:)` reads: 18 hours.
    private static let furthest = 18 * 60 * 60

    /// An offset past `furthest` is brought to it: the date names the same instant, on a clock
    /// that exists.
    public init(date: Date, secondsFromGMT: Int) {
        self.date = date
        self.secondsFromGMT = min(max(secondsFromGMT, -Self.furthest), Self.furthest)
    }

    /// A journal's offset is held to the same, rather than refused: a start whose offset a disk
    /// spoiled still says which call it is.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(date: try container.decode(Date.self, forKey: .date),
                  secondsFromGMT: try container.decode(Int.self, forKey: .secondsFromGMT))
    }

    public init(_ date: Date, in timeZone: TimeZone) {
        self.init(date: date, secondsFromGMT: timeZone.secondsFromGMT(for: date))
    }

    /// The calendar fields on the clock it was read from.
    var local: DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: secondsFromGMT) ?? TimeZone(identifier: "UTC")!
        return calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    }

    public var text: String {
        let local = local
        let offset = abs(secondsFromGMT) / 60
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d%@%02d:%02d", local.year ?? 0, local.month ?? 0, local.day ?? 0,
                      local.hour ?? 0, local.minute ?? 0, local.second ?? 0, secondsFromGMT < 0 ? "-" : "+",
                      offset / 60, offset % 60)
    }

    /// Reads `2026-11-25T14:02:17+02:00`, with `Z` for no offset, a fraction of a second
    /// and the offset without its colon also taken. Nil without an offset: a time with no
    /// zone names no instant.
    public init?(text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        let scalars = Array(text.unicodeScalars)
        var index = 0
        func number(_ digits: Int) -> Int? {
            guard index + digits <= scalars.count else { return nil }
            var value = 0
            for scalar in scalars[index..<index + digits] {
                guard let digit = Int(String(scalar)), ("0"..."9").contains(scalar) else { return nil }
                value = value * 10 + digit
            }
            index += digits
            return value
        }
        func skip(_ allowed: String) -> Bool {
            guard index < scalars.count, allowed.unicodeScalars.contains(scalars[index]) else { return false }
            index += 1
            return true
        }
        guard let year = number(4), skip("-"), let month = number(2), skip("-"), let day = number(2), skip("Tt "),
              let hour = number(2), skip(":"), let minute = number(2), skip(":"), let second = number(2) else { return nil }
        if skip(".") { while index < scalars.count, ("0"..."9").contains(scalars[index]) { index += 1 } }
        var offset = 0
        if skip("Zz") {
            offset = 0
        } else {
            guard index < scalars.count, scalars[index] == "+" || scalars[index] == "-" else { return nil }
            let sign = scalars[index] == "-" ? -1 : 1
            index += 1
            guard let hours = number(2) else { return nil }
            _ = skip(":")
            guard let minutes = number(2), hours <= 18, minutes < 60 else { return nil }
            offset = sign * (hours * 3600 + minutes * 60)
        }
        guard index == scalars.count, let zone = TimeZone(secondsFromGMT: offset) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let fields = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard let date = calendar.date(from: fields) else { return nil }
        self.init(date: date, secondsFromGMT: offset)
        let read = local
        guard read.year == year, read.month == month, read.day == day, read.hour == hour, read.minute == minute,
              read.second == second else { return nil }
    }
}

// MARK: - Lines, whatever ends them

/// The text cut after every line feed, each piece keeping what ended it: "\n", "\r\n", or
/// nothing for a last line with no newline. Cut on bytes, because in Swift "\r\n" is one
/// `Character`: a split on "\n" would find no line at all in a note saved on Windows.
func physicalLines(_ text: Substring) -> [Substring] {
    var lines: [Substring] = []
    var start = text.startIndex
    var index = text.utf8.startIndex
    while index < text.utf8.endIndex {
        let byte = text.utf8[index]
        text.utf8.formIndex(after: &index)
        if byte == 0x0A {
            lines.append(text[start..<index])
            start = index
        }
    }
    if start < text.endIndex { lines.append(text[start...]) }
    return lines
}

/// A line without what ended it.
func lineContent(_ line: Substring) -> Substring {
    let bytes = line.utf8
    guard let last = bytes.indices.last, bytes[last] == 0x0A else { return line }
    var end = last
    if end > bytes.startIndex, bytes[bytes.index(before: end)] == 0x0D { end = bytes.index(before: end) }
    return line[line.startIndex..<end]
}

/// The line ending a text uses: Windows' when its first line ends that way, else "\n".
func newlineOf(_ text: Substring) -> String {
    guard let first = physicalLines(text).first, first.utf8.last == 0x0A else { return "\n" }
    return lineContent(first).utf8.count + 2 == first.utf8.count ? "\r\n" : "\n"
}

func isBlank(_ line: Substring) -> Bool {
    lineContent(line).allSatisfy { $0 == " " || $0 == "\t" }
}

extension String {
    /// Ends with a line feed. `hasSuffix("\n")` does not see the one in "\r\n".
    var hasLineEnd: Bool { utf8.last == 0x0A }
}

extension Substring {
    var hasLineEnd: Bool { utf8.last == 0x0A }
}
