// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - A call with nobody on it

/// One track of a scripted call: an audio file played in real time as its capture would hand it
/// over, and silence once it has ended, as a quiet call is. What *Take Notes* records in place of
/// the real captures while both files are there (`isSetUp`), in a build of any configuration, since
/// the maintainer tries the app on a release build (docs/e2e.md › A scripted call).
///
/// `@unchecked Sendable`: everything that changes is touched on `queue` only.
public final class ScriptedCallSource: CallAudioSource, @unchecked Sendable {
    /// Samples handed over at once: 100 ms.
    private static let length = CallJournal.sampleRate / 10

    private let track: CallTrack
    private let folder: URL
    private let clock: CallClock
    private let queue = DispatchQueue(label: "SpeechText.ScriptedCallSource", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var reader: CallAudioReader?
    private var deliver: (@Sendable (CallAudioBuffer) -> Void)?
    private var began: TimeInterval = 0
    private var delivered = 0

    /// Plays the file in `folder` named for the track, `microphone` or `call`, of any kind the
    /// Mac reads. With no such file its start throws, as a capture's with no device does.
    public init(_ track: CallTrack, in folder: URL, clock: CallClock = .system) {
        (self.track, self.folder, self.clock) = (track, folder, clock)
    }

    /// Whether a call is scripted: both of its files are in `folder`. One alone may be what is left
    /// of an earlier try, and a real call is not to be recorded without its other half for that.
    public static func isSetUp(in folder: URL) -> Bool { CallTrack.allCases.allSatisfy { name(of: $0, in: folder) != nil } }

    private static func name(of track: CallTrack, in folder: URL) -> String? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().first { ($0 as NSString).deletingPathExtension == track.rawValue }
    }

    public func start(_ deliver: @escaping @Sendable (CallAudioBuffer) -> Void) throws {
        guard let name = Self.name(of: track, in: folder) else { throw CocoaError(.fileNoSuchFile) }
        try queue.sync {
            reader = try CallAudioReader(folder.appendingPathComponent(name, isDirectory: false))
            began = clock.hostTime()
            delivered = 0
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.play() }
            (self.timer, self.deliver) = (timer, deliver)
            timer.resume()
        }
    }

    public func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            play(toTheEnd: true)
            (deliver, reader) = (nil, nil)
        }
    }

    /// Hands over what the clock says was captured since, in whole buffers, and at the stop the
    /// part of one that is left. The pace is the clock's and not the timer's, so a late firing
    /// catches up, and each buffer's time is when its first sample was due.
    private func play(toTheEnd: Bool = false) {
        guard let deliver else { return }
        let due = Int(((clock.hostTime() - began) * Double(CallJournal.sampleRate)).rounded())
        while due - delivered >= (toTheEnd ? 1 : Self.length) {
            let count = min(Self.length, due - delivered)
            let hostTime = began + Double(delivered) / Double(CallJournal.sampleRate)
            deliver(CallAudioBuffer(hostTime: hostTime, samples: next(count)))
            delivered += count
        }
    }

    /// The file's next samples, its channels averaged to one, and zeros past its end.
    private func next(_ count: Int) -> [Int16] {
        var samples: [Int16] = []
        while samples.count < count, let reader {
            do {
                guard let heard = try reader.next(count - samples.count) else {
                    self.reader = nil
                    break
                }
                samples += heard[0].indices.map { index in Int16(heard.reduce(0) { $0 + Int($1[index]) } / heard.count) }
            } catch {
                dlog("Notetaker", "the scripted call's file could not be read on: \(logged(error))", level: .error)
                self.reader = nil
            }
        }
        return samples + Array(repeating: 0, count: count - samples.count)
    }
}
