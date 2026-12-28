// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Cuts one track of a call into utterances, from what the voice detector says of it a window at
/// a time: where each begins and ends, in samples of the track's file, which is recorded time.
///
/// A window over `STTTuning.voiceProbabilityThreshold` holds a voice, as a dictation's does, and an
/// utterance ends once the voice has been gone for `callPauseWindows`. One that a dictation of its
/// length would not send (`VoiceActivityReading.holdsSpeech`: past 2.5 s, one such window in it is
/// noise) is none; every sample of a voice in any other is in exactly one. One window is kept on either side of
/// the voice, since an onset or a word trailing off often scores under the threshold
/// (`VoiceActivityReading.voicedSpanSeconds` widens by the same), and never into the utterance
/// before. Speech that goes on past `callUtteranceSeconds` is cut at the quietest moment of the
/// second half of what it may hold, and goes on from that very sample.
///
/// The detector's own streaming mode says where a voice begins and ends but has no longest
/// utterance: in the pinned package (0.18.7) only the mode for whole recordings has.
struct UtteranceCutter {
    /// Samples the detector judges at once: 256 ms, the model's own window.
    static let window = VoiceActivity.windowSamples
    /// The longest an utterance is, what is kept on either side of the voice included.
    static let longest = Int(STTTuning.callUtteranceSeconds * Double(CallJournal.sampleRate))
    private static let pause = STTTuning.callPauseWindows * window
    /// The loudness is kept by steps of 16 ms, and the quietest moment is six of them: 96 ms, about
    /// the shortest pause between two words. A first guess.
    private static let step = 256
    private static let moment = 6

    private struct Open {
        var from: Int
        /// Where the speech last was, so far: the end of the last window that was not quiet.
        var goesTo: Int
        /// What was said of each window that is in no utterance yet, or not to its end.
        var windows: [(frames: Range<Int>, probability: Float)]
        /// The energy of each step from `energyFrom` on.
        var energyFrom: Int
        var energy: [Float] = []
    }

    /// Where the next window begins.
    private(set) var position: Int
    /// What lies before this is another utterance's.
    private var free: Int
    private var open: Open?

    /// From a place in the track nothing before which is to be heard again.
    init(from start: Int) { (position, free) = (start, start) }

    /// The next window of the track, with the probability that it holds a voice; the utterance
    /// that is over with it, if one is. A window is whole but for the last before `end`.
    mutating func take(_ samples: [Float], probability: Float) -> Range<Int>? {
        let frames = position..<position + samples.count
        position = frames.upperBound
        guard var open else {
            if probability > STTTuning.voiceProbabilityThreshold {
                open = Open(from: max(free, frames.lowerBound - Self.window), goesTo: position, windows: [(frames, probability)],
                            energyFrom: frames.lowerBound, energy: Self.energy(samples))
            }
            return nil
        }
        open.energy += Self.energy(samples)
        guard probability >= STTTuning.callQuietProbability else {
            self.open = open
            return position - open.goesTo >= Self.pause ? end() : nil
        }
        var piece: Range<Int>?
        if position + Self.window - open.from > Self.longest {
            let cut = Self.quietest(in: open, before: frames.lowerBound)
            piece = close(open.from..<cut, open)
            open.windows.removeAll { $0.frames.upperBound <= cut }
            open.energy.removeFirst((cut - open.energyFrom) / Self.step)
            (open.from, open.energyFrom) = (cut, cut)
        }
        open.goesTo = position
        open.windows.append((frames, probability))
        self.open = open
        return piece
    }

    /// Nothing follows what was taken: the utterance still open, if there is one, as it is.
    mutating func end() -> Range<Int>? {
        guard let open else { return nil }
        self.open = nil
        return close(open.from..<min(open.goesTo + Self.window, position), open)
    }

    /// An utterance that is over, if it passes the voice check. The windows between its voices that
    /// were quiet are left out of the reading, which counts the others and nothing else.
    private mutating func close(_ frames: Range<Int>, _ open: Open) -> Range<Int>? {
        let heard = open.windows.filter { $0.frames.overlaps(frames) }.map(\.probability)
        guard VoiceActivityReading(probabilities: heard, segmentSeconds: CallTimeline.time(ofFrame: frames.count)).holdsSpeech else { return nil }
        free = frames.upperBound
        return frames
    }

    /// The middle of the quietest moment between half of `longest` and the window that is too much.
    private static func quietest(in open: Open, before last: Int) -> Int {
        let first = (open.from + longest / 2 - open.energyFrom + step - 1) / step
        let end = (min(last, open.from + longest) - open.energyFrom) / step
        let quietest = (first...max(first, end - moment)).min { a, b in
            open.energy[a..<a + moment].reduce(0, +) < open.energy[b..<b + moment].reduce(0, +)
        }
        return open.energyFrom + (quietest! + moment / 2) * step
    }

    private static func energy(_ samples: [Float]) -> [Float] {
        stride(from: 0, to: samples.count, by: step).map { from in
            samples[from..<min(from + step, samples.count)].reduce(0) { $0 + $1 * $1 }
        }
    }
}
