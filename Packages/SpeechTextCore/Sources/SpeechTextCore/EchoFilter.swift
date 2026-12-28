// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Accelerate

/// Tells what the microphone heard of the loudspeakers from what its user said, a window at a time,
/// by the call's own track: that is what the loudspeakers played, on the same timeline.
///
/// For each band of frequencies it works out how the room carries the call into the microphone, by
/// least squares over the last few seconds, and takes that away. What the loudspeakers added of their
/// own is left over, and an engine still makes words of it, so a band is also turned down by a share
/// of the echo found in it, and a window that loses nearly everything is the echo's alone. Without an
/// echo, as with headphones, there is nothing to find and next to nothing changes
/// (docs/decisions.md › What the loudspeakers say is not the user's).
struct EchoFilter {
    static let window = VoiceActivity.windowSamples
    /// How far behind `take` its sound is.
    static let delay = size - hop

    struct Window {
        /// How much quieter the window is without the echo, in dB, where speech is.
        var loss: Float = 0
        /// The call was playing, and nothing but it is in the window.
        var isEcho: Bool { loss >= STTTuning.callEchoLoss }
        /// The echo is at least as loud as whatever else is in the window.
        var hasEcho: Bool { loss >= STTTuning.callEchoFound.loss }
        /// What is left of the last `window` samples but `delay`, silence where all was echo.
        var sound: [Float] = []
    }

    private static let size = 512, hop = 128, frames = window / hop
    /// Without the topmost, which holds no speech. The lowest holds none either, and is left silent.
    private static let bands = size / 2
    /// 250 Hz to 6 kHz, by which a window is judged.
    private static let speech = 8..<192
    /// How many frames, 8 ms each, the room carries a sound for.
    private static let taps = 8
    /// What a window counts for in the next. The two tracks drift apart by parts of a millisecond in a
    /// call, so a longer memory finds less: over two calls on one Mac the median loss was 12 and 7 dB
    /// with this and 2 and 4 dB with 0.99 (2026-12-24).
    private static let fade = 0.95
    /// The share of the echo found that is taken to be left over. Of 261 echoed words in the two calls the
    /// engine made 188 at 0.1, 136 at this and 47 at 0.5 with no window skipped; with the echo's own windows
    /// skipped it was 30, 19 and 13, and this kept the most of the user's own words (2026-12-24).
    private static let share: Float = 0.25
    /// The call is silent under this: -66 dB.
    private static let silence: Float = 2.5e-7

    private struct Split {
        var re: [Float], im: [Float]
        init(_ count: Int) { (re, im) = (Array(repeating: 0, count: count), Array(repeating: 0, count: count)) }
        mutating func with(_ body: (inout DSPSplitComplex) -> Void) {
            re.withUnsafeMutableBufferPointer { re in im.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                body(&split)
            } }
        }
        /// Only to be read.
        func read(_ body: (DSPSplitComplex) -> Void) {
            re.withUnsafeBufferPointer { re in im.withUnsafeBufferPointer { im in
                body(DSPSplitComplex(realp: UnsafeMutablePointer(mutating: re.baseAddress!), imagp: UnsafeMutablePointer(mutating: im.baseAddress!)))
            } }
        }
    }

    private let fft = vDSP.FFT(log2n: 9, radix: .radix2, ofType: DSPSplitComplex.self)!
    private let shape = (0..<size).map { (0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(size))).squareRoot() }
    /// The end of each track, which the next window's first frames begin in.
    private var microphone = [Float](repeating: 0, count: delay)
    private var call = [Float](repeating: 0, count: delay)
    /// The call's last `taps - 1` frames and the window's own, a band at a time.
    private var played = Split(bands * (taps - 1 + frames))
    /// The sums of the least squares of each band, and what they came to.
    private var squares = [Double](repeating: 0, count: bands * taps * taps * 2)
    private var products = [Double](repeating: 0, count: bands * taps * 2)
    private var room = [Double](repeating: 0, count: bands * taps * 2)
    /// How loud the microphone has lately been in each band.
    private var loud = [Float](repeating: 0, count: bands)
    /// Nothing is in `played`.
    private var isEmpty = true
    private var tail = [Float](repeating: 0, count: size)

    /// Whether there is anything of the call in a stretch of its track that could be heard.
    static func isPlaying(_ sound: [Float]) -> Bool { vDSP.meanSquare(sound) >= silence }

    /// The next window of both tracks. `sounding` is for who wants what is left and not the judgement alone.
    mutating func take(_ heard: [Float], call sound: [Float], sounding: Bool = false) -> Window {
        let plays = Self.isPlaying(sound)
        if !plays, !sounding {
            // Nothing to know and nobody to make a sound for: only where the next window begins is kept.
            microphone = Array(heard.suffix(Self.delay))
            call = Array(sound.suffix(Self.delay))
            if !isEmpty { played = Split(played.re.count) }
            isEmpty = true
            return Window()
        }
        isEmpty = false
        let mine = spectra(heard, after: &microphone), theirs = spectra(sound, after: &call)
        let span = Self.taps - 1 + Self.frames
        for band in 0..<Self.bands {
            for tap in 0..<Self.taps - 1 {
                played.re[band * span + tap] = played.re[band * span + Self.frames + tap]
                played.im[band * span + tap] = played.im[band * span + Self.frames + tap]
            }
            for frame in 0..<Self.frames {
                played.re[band * span + Self.taps - 1 + frame] = theirs.re[band * Self.frames + frame]
                played.im[band * span + Self.taps - 1 + frame] = theirs.im[band * Self.frames + frame]
            }
        }
        var left = mine, window = Window()
        if plays {
            for band in 1..<Self.bands { subtract(band, mine, &left) }
            func power(_ split: Split) -> Float {
                let bands = Self.speech.lowerBound * Self.frames..<Self.speech.upperBound * Self.frames
                return vDSP.sumOfSquares(split.re[bands]) + vDSP.sumOfSquares(split.im[bands])
            }
            turnDown(&left, by: mine)
            window.loss = 10 * log10((power(mine) + 1e-9) / (power(left) + 1e-9))
            if window.isEcho { left = Split(left.re.count) }
        }
        if sounding { window.sound = sounds(left) }
        return window
    }

    /// A window's frames, a band at a time: those that end in it.
    private func spectra(_ samples: [Float], after before: inout [Float]) -> Split {
        let all = before + samples
        before = Array(all.suffix(Self.delay))
        var split = Split(Self.bands * Self.frames), re = [Float](repeating: 0, count: Self.bands), im = re
        for frame in 0..<Self.frames {
            let shaped = vDSP.multiply(all[frame * Self.hop..<frame * Self.hop + Self.size], shape)
            re.withUnsafeMutableBufferPointer { re in im.withUnsafeMutableBufferPointer { im in
                var packed = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                shaped.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &packed, 1, vDSP_Length(Self.bands)) }
                fft.forward(input: packed, output: &packed)
            } }
            for band in 1..<Self.bands { (split.re[band * Self.frames + frame], split.im[band * Self.frames + frame]) = (re[band], im[band]) }
        }
        return split
    }

    /// Takes the call as the room carries it out of one band of `left`, once the room is known better by
    /// this window too. A frame in which much is left over, as while the user speaks, teaches it little.
    private mutating func subtract(_ band: Int, _ mine: Split, _ left: inout Split) {
        let taps = Self.taps, frames = Self.frames, count = vDSP_Length(frames)
        let first = band * frames, last = band * (taps - 1 + frames) + taps - 1, matrix = band * taps * taps * 2, vector = band * taps * 2
        let mean = (vDSP.sumOfSquares(mine.re[first..<first + frames]) + vDSP.sumOfSquares(mine.im[first..<first + frames])) / Float(frames)
        loud[band] = max(mean, 0.95 * loud[band])
        let least = 0.3 * loud[band] + 1e-8
        let before = squares[matrix..<matrix + taps * taps * 2].map { $0 * Self.fade }, others = products[vector..<vector + taps * 2].map { $0 * Self.fade }
        var weight = [Float](repeating: 0, count: frames), weighed = Split(frames)
        for round in 0...2 {
            // What is left without the echo, as the room is known so far.
            var rest = Split(frames)
            rest.with { rest in
                mine.read { mine in
                    vDSP_mmov(mine.realp + first, rest.realp, count, 1, count, 1)
                    vDSP_mmov(mine.imagp + first, rest.imagp, count, 1, count, 1)
                }
                played.read { played in
                    for tap in 0..<taps {
                        var re = -Float(room[vector + tap * 2]), im = -Float(room[vector + tap * 2 + 1])
                        var one = DSPSplitComplex(realp: played.realp + last - tap, imagp: played.imagp + last - tap)
                        withUnsafeMutablePointer(to: &re) { re in withUnsafeMutablePointer(to: &im) { im in
                            var by = DSPSplitComplex(realp: re, imagp: im)
                            vDSP_zvsma(&one, 1, &by, &rest, 1, &rest, 1, count)
                        } }
                    }
                }
            }
            guard round < 2 else {
                left.re.replaceSubrange(first..<first + frames, with: rest.re)
                left.im.replaceSubrange(first..<first + frames, with: rest.im)
                return
            }
            for frame in 0..<frames { weight[frame] = 1 / max(rest.re[frame] * rest.re[frame] + rest.im[frame] * rest.im[frame], least) }
            var sums = before, ends = others
            played.read { played in mine.read { mine in weighed.with { weighed in
                for row in 0..<taps {
                    vDSP_vmul(played.realp + last - row, 1, weight, 1, weighed.realp, 1, count)
                    vDSP_vmul(played.imagp + last - row, 1, weight, 1, weighed.imagp, 1, count)
                    // The sum of one conjugate times the other.
                    func product(_ other: DSPSplitComplex, at: Int) -> (Double, Double) {
                        var other = DSPSplitComplex(realp: other.realp + at, imagp: other.imagp + at), re: Float = 0, im: Float = 0
                        withUnsafeMutablePointer(to: &re) { re in withUnsafeMutablePointer(to: &im) { im in
                            var sum = DSPSplitComplex(realp: re, imagp: im)
                            vDSP_zidotpr(&weighed, 1, &other, 1, &sum, count)
                        } }
                        return (Double(re), Double(im))
                    }
                    let end = product(mine, at: first)
                    ends[row * 2] += end.0
                    ends[row * 2 + 1] += end.1
                    for column in 0...row {
                        let sum = product(played, at: last - column)
                        sums[(row * taps + column) * 2] += sum.0
                        sums[(row * taps + column) * 2 + 1] += sum.1
                    }
                }
            } } }
            room.replaceSubrange(vector..<vector + taps * 2, with: Self.solve(sums, ends))
            squares.replaceSubrange(matrix..<matrix + taps * taps * 2, with: sums)
            products.replaceSubrange(vector..<vector + taps * 2, with: ends)
        }
    }

    /// `x` of `matrix · x = vector`, by Cholesky: the matrix is Hermitian, its lower half given, and held
    /// off the singular one that a call with a single tone in it makes.
    private static func solve(_ matrix: [Double], _ vector: [Double]) -> [Double] {
        var l = matrix, x = vector, trace = 0.0
        for row in 0..<taps { trace += l[(row * taps + row) * 2] }
        let hold = 1e-3 * trace / Double(taps) + 1e-9
        for column in 0..<taps {
            for row in column..<taps {
                var (re, im) = (l[(row * taps + column) * 2] + (row == column ? hold : 0), row == column ? 0 : l[(row * taps + column) * 2 + 1])
                for k in 0..<column {
                    let (a, b, c, d) = (l[(row * taps + k) * 2], l[(row * taps + k) * 2 + 1], l[(column * taps + k) * 2], l[(column * taps + k) * 2 + 1])
                    re -= a * c + b * d
                    im -= b * c - a * d
                }
                if row == column { (re, im) = (max(re, 1e-300).squareRoot(), 0) } else {
                    let over = l[(column * taps + column) * 2]
                    (re, im) = (re / over, im / over)
                }
                (l[(row * taps + column) * 2], l[(row * taps + column) * 2 + 1]) = (re, im)
            }
        }
        for row in 0..<taps {
            for k in 0..<row {
                let (a, b) = (l[(row * taps + k) * 2], l[(row * taps + k) * 2 + 1]), (c, d) = (x[k * 2], x[k * 2 + 1])
                x[row * 2] -= a * c - b * d
                x[row * 2 + 1] -= a * d + b * c
            }
            x[row * 2] /= l[(row * taps + row) * 2]
            x[row * 2 + 1] /= l[(row * taps + row) * 2]
        }
        for row in (0..<taps).reversed() {
            for k in row + 1..<taps {
                let (a, b) = (l[(k * taps + row) * 2], -l[(k * taps + row) * 2 + 1]), (c, d) = (x[k * 2], x[k * 2 + 1])
                x[row * 2] -= a * c - b * d
                x[row * 2 + 1] -= a * d + b * c
            }
            x[row * 2] /= l[(row * taps + row) * 2]
            x[row * 2 + 1] /= l[(row * taps + row) * 2]
        }
        return x
    }

    /// Turns each band of each frame down by `share` of the echo that was found in it, both looked at a
    /// little around, so that no single moment flickers.
    private func turnDown(_ left: inout Split, by mine: Split) {
        let count = left.re.count, frames = Self.frames
        var rest = [Float](repeating: 0, count: count), echo = rest
        for at in 0..<count {
            let (a, b) = (left.re[at], left.im[at]), (c, d) = (mine.re[at] - a, mine.im[at] - b)
            (rest[at], echo[at]) = (a * a + b * b, c * c + d * d)
        }
        func around(_ power: [Float]) -> [Float] {
            var wide = power, result = power
            for band in 1..<Self.bands - 1 {
                for frame in 0..<frames {
                    let at = band * frames + frame
                    wide[at] = 0.25 * power[at - frames] + 0.5 * power[at] + 0.25 * power[at + frames]
                }
            }
            for band in 0..<Self.bands {
                for frame in 0..<frames {
                    let near = max(0, frame - 2)...min(frames - 1, frame + 2)
                    result[band * frames + frame] = near.reduce(0) { $0 + wide[band * frames + $1] } / Float(near.count)
                }
            }
            return result
        }
        rest = around(rest)
        echo = around(echo)
        for at in 0..<count {
            let gain = max(1 - Self.share * echo[at] / (rest[at] + 1e-12), 0.001).squareRoot()
            left.re[at] *= gain
            left.im[at] *= gain
        }
    }

    /// The frames laid over each other again.
    private mutating func sounds(_ split: Split) -> [Float] {
        var sound: [Float] = [], re = [Float](repeating: 0, count: Self.bands), im = re, back = [Float](repeating: 0, count: Self.size)
        sound.reserveCapacity(Self.window)
        for frame in 0..<Self.frames {
            for band in 1..<Self.bands { (re[band], im[band]) = (split.re[band * Self.frames + frame], split.im[band * Self.frames + frame]) }
            (re[0], im[0]) = (0, 0)
            re.withUnsafeMutableBufferPointer { re in im.withUnsafeMutableBufferPointer { im in
                var packed = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                fft.inverse(input: packed, output: &packed)
                back.withUnsafeMutableBytes { vDSP_ztoc(&packed, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(Self.bands)) }
            } }
            // The transform and back is twice the size over, and the two shapes lie four deep, which is twice.
            for at in 0..<Self.size { tail[at] += back[at] * shape[at] / Float(4 * Self.size) }
            sound += tail[..<Self.hop]
            tail = Array(tail[Self.hop...]) + [Float](repeating: 0, count: Self.hop)
        }
        return sound
    }
}
