// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - A call's tracks and its lines

/// Where a call's sound came from. The microphone is the user and the call app's sound is
/// everyone else, and they stay two tracks rather than one mix, so in a call of two who said
/// what is exact by construction (docs/specs/2026-11-25-notetaker.md › Capture).
public enum CallTrack: String, CaseIterable, Codable, Sendable {
    case microphone
    case call
}

/// One utterance of a call — what was said on one track between two pauses — with where it
/// sits in the recording and who said it. It is the part of the call transcript that the
/// note and the journal need; the transcript itself, which merges the two tracks and lets
/// a person correct them, is stage 2's and is built around this.
public struct CallLine: Codable, Hashable, Identifiable, Sendable {
    /// The user: the one speaker of the microphone track, whatever their name.
    public static let user = 0

    public var id: UUID
    public var track: CallTrack
    /// Who said it: `CallLine.user`, or 1, 2, … for the people the call track was told apart
    /// into. The name is the speaker's, kept apart from the line, so naming a speaker once
    /// names every line of theirs (`CallJournalRecord.speakerNamed`).
    public var speaker: Int
    /// Where it starts and ends in the recording, in seconds, pauses cut out: `[00:12:41]`
    /// in the note is where to listen in the audio (`CallTimeline`).
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String
    /// The language it was heard in, as a BCP-47 code; nil until something says.
    public var language: String?
    /// The line in the language the user reads, or the phrase in the other language with
    /// its meaning when the line mixes two; nil when none is owed.
    public var translation: String?
    /// A person changed it — its text, or whose it is — so no later pass takes it back.
    public var isEdited: Bool

    public init(id: UUID = UUID(), track: CallTrack, speaker: Int, start: TimeInterval, end: TimeInterval,
                text: String, language: String? = nil, translation: String? = nil, isEdited: Bool = false) {
        self.id = id
        self.track = track
        self.speaker = speaker
        self.start = start
        self.end = end
        self.text = text
        self.language = language
        self.translation = translation
        self.isEdited = isEdited
    }
}
