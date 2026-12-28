// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - A track from a real device

/// What one of a call's captures reads, with everything that has to be made for it: the tap on what
/// the Mac plays, or the microphone (`CallDevices`, app target). Its calls come one after the other
/// from one queue, and each may take as long as Core Audio does.
public protocol CallDevice: AnyObject, Sendable {
    /// Opens the device and starts it. `ring` is asked once, with the device's rate, for the ring
    /// its real-time thread writes every buffer to; `changed` is called, from any thread, when what
    /// the device was opened on may have changed. Returns the device in words for the log: its rate,
    /// its channels and its kind, never its name. Throws a `CallDeviceError` when it cannot, and
    /// `close` then undoes what it got to.
    func open(ring: (_ rate: Double) throws -> CaptureRing, changed: @escaping @Sendable () -> Void) throws -> String
    /// Stops the device and undoes `open`. Nothing writes to the ring once this has returned.
    func close()
    /// Whether what the device was opened on is no longer so.
    func isOutdated() -> Bool
    /// Whether a process other than this app says that it plays.
    func isAnythingPlaying() -> Bool
}

/// Why a device could not be opened, as the log may hold it.
public enum CallDeviceError: Error, Equatable, CustomStringConvertible {
    /// Core Audio answered a step with this status.
    case step(String, status: Int32)
    /// There is no such device, or it gives sound in a form nothing can be made of.
    case noDevice(String)
    /// The user has not allowed it.
    case notAllowed
    case needsNewerMacOS

    public var description: String {
        switch self {
        case .step(let step, let status):
            // Core Audio's statuses are four letters more often than not.
            let letters = withUnsafeBytes(of: UInt32(bitPattern: status).bigEndian) { String(decoding: $0, as: UTF8.self) }
            return "\(step) answered \(status)" + (letters.allSatisfy { $0.isASCII && !$0.isWhitespace && $0 > " " } ? " (\(letters))" : "")
        case .noDevice(let why): return why
        case .notAllowed: return "not allowed"
        case .needsNewerMacOS: return "needs a newer macOS"
        }
    }
}

/// One of a call's two captures: keeps its device open for as long as the call is recorded, opens
/// it again when `CaptureWatch` says so, and hands its sound over as the track's.
///
/// Two queues, so that neither waits for the other's work. `control` is the only one to ask
/// anything of Core Audio, which may take seconds and, the first time a tap is opened, for as long
/// as macOS asks the user for the permission. `audio` takes the sound off the ring and hands it
/// over, which writes to the disk. Both are the capture's own: the microphone is recorded while the
/// tap waits for its answer.
///
/// `@unchecked Sendable`: each `var` belongs to the queue named over it, and `state` to its lock,
/// which is held for no call to anything, so the main thread may ask `isUnheard` at any time.
public final class CallTrackCapture: CallAudioSource, @unchecked Sendable {
    public let track: CallTrack
    private let device: CallDevice
    private let clock: CallClock
    private let control: DispatchQueue
    private let audio: DispatchQueue

    /// How long a start and a stop wait for the device. A start that is not answered by then goes
    /// on without, and its track begins when the device does: the call is being recorded on the
    /// other one, and the strip has to say so. A stop leaves the device to be closed once it
    /// answers; the Mac may be waiting to go to sleep. A first guess, above the second a Bluetooth
    /// headset takes to open its microphone.
    var patience: TimeInterval = 2
    /// How often the sound is handed over: a buffer of the track holds that much.
    var handOverEvery: TimeInterval = 0.1
    /// How often the device is looked at. Changes are announced, but not all of them and not after
    /// `coreaudiod` has restarted, which forgets who listened.
    var lookEvery: TimeInterval = 1

    // On `control`.
    private var looking: DispatchSourceTimer?

    // On `audio`.
    private var deliver: (@Sendable (CallAudioBuffer) -> Void)?
    private var handing: DispatchSourceTimer?
    private var stream: Stream?

    private struct State {
        var watch: CaptureWatch
        var isStopped = false
        /// Why the device could not be opened the last time.
        var failure: Error?
        var openings = 0
    }
    private let lock = NSLock()
    private var state: State

    /// What one opening of the device gives. On `audio`, but for the ring's other end.
    private final class Stream: @unchecked Sendable {
        let ring = CaptureRing()
        let converter: TrackConverter
        var tally: Tally

        init?(rate: Double) {
            guard let converter = TrackConverter(rate: rate) else { return nil }
            (self.converter, tally) = (converter, Tally(rate: rate))
        }
    }

    public init(_ track: CallTrack, device: CallDevice, clock: CallClock = .system) {
        (self.track, self.device, self.clock) = (track, device, clock)
        state = State(watch: CaptureWatch(track, at: clock.hostTime()))
        control = DispatchQueue(label: "SpeechText.CallTrackCapture.control.\(track.rawValue)", qos: .userInitiated)
        audio = DispatchQueue(label: "SpeechText.CallTrackCapture.audio.\(track.rawValue)", qos: .userInitiated)
    }

    /// Whether the user has to be told that this track is not heard.
    public var isUnheard: Bool { lock.withLock { state.watch.isUnheard } }
    private var isStopped: Bool { lock.withLock { state.isStopped } }

    // MARK: From the session

    public func start(_ deliver: @escaping @Sendable (CallAudioBuffer) -> Void) throws {
        audio.sync {
            self.deliver = deliver
            handing = timer(on: audio, every: handOverEvery) { $0.handOver() }
        }
        let opened = DispatchSemaphore(value: 0)
        control.async { [self] in
            open()
            opened.signal()
            guard !isStopped else { return }
            looking = timer(on: control, every: lookEvery) { $0.look() }
        }
        guard opened.wait(timeout: .now() + patience) == .success else {
            dlog("Notetaker", "\(track.rawValue): not open after \(patience) s, the call goes on", level: .notice)
            return
        }
        if let failure = lock.withLock({ state.failure }) {
            stop()
            throw failure
        }
    }

    public func stop() {
        lock.withLock { state.isStopped = true }
        let closed = DispatchSemaphore(value: 0)
        control.async { [self] in
            looking?.cancel()
            looking = nil
            let given = close()
            dlog("Notetaker", "\(track.rawValue): closed, \(given)")
            closed.signal()
        }
        if closed.wait(timeout: .now() + patience) != .success {
            dlog("Notetaker", "\(track.rawValue): not closed after \(patience) s, the stop goes on", level: .error)
        }
        audio.sync {
            handing?.cancel()
            handing = nil
            // Nothing is left, but after a device that does not answer, whose last moment this is.
            handOver()
            (deliver, stream) = (nil, nil)
        }
        dlog("Notetaker", "\(track.rawValue): the capture ends, opened \(lock.withLock { state.openings }) time(s)")
    }

    private func timer(on queue: DispatchQueue, every seconds: TimeInterval,
                       _ work: @escaping @Sendable (CallTrackCapture) -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + seconds, repeating: seconds, leeway: .milliseconds(10))
        timer.setEventHandler { @Sendable [weak self] in self.map(work) }
        timer.resume()
        return timer
    }

    // MARK: On `control`

    private func open() {
        guard !isStopped else { return }
        let began = clock.hostTime()
        var opened: String?, failure: Error?
        do {
            opened = try device.open(ring: { rate in
                guard let stream = Stream(rate: rate) else { throw CallDeviceError.noDevice("no sound at \(rate) Hz") }
                audio.sync { self.stream = stream }
                return stream.ring
            }, changed: { [weak self] in
                // Off the thread it was announced on: closing the device takes the listener away,
                // which must not be done from inside it.
                guard let self else { return }
                control.async { self.look() }
            })
        } catch {
            failure = error
            _ = close()
        }
        let now = clock.hostTime()
        lock.withLock {
            (state.failure, state.openings) = (failure, state.openings + 1)
            if failure == nil { state.watch.opened(at: now) } else { state.watch.failed(at: now) }
        }
        let time = "in \(Int((now - began) * 1000)) ms"
        if let opened {
            dlog("Notetaker", "\(track.rawValue): opened \(time), \(opened)")
        } else if let failure {
            dlog("Notetaker", "\(track.rawValue): not opened \(time): \((failure as? CallDeviceError)?.description ?? logged(failure))", level: .error)
        }
    }

    /// Closes the device and hands over the rest of what it gave. Returns what that came to.
    private func close() -> String {
        device.close()
        return audio.sync {
            guard let stream else { return "nothing" }
            let (chunks, lost) = stream.ring.rest()
            handOver(chunks, of: stream)
            for buffer in stream.converter.finish() { deliver?(buffer) }
            self.stream = nil
            return stream.tally.words(lost: lost)
        }
    }

    /// Opens the device again if that is due.
    private func look() {
        guard !isStopped else { return }
        if device.isOutdated() { lock.withLock { state.watch.changed() } }
        let isPlaying = lock.withLock { state.watch.asksWhoPlays } && device.isAnythingPlaying()
        let now = clock.hostTime()
        let (cause, isNews) = lock.withLock {
            let wasUnheard = state.watch.isUnheard
            let cause = state.watch.due(at: now, isPlaying: isPlaying)
            return (cause, state.watch.isUnheard && !wasUnheard)
        }
        if isNews { dlog("Notetaker", "\(track.rawValue): not heard, the strip says so", level: .error) }
        guard let cause else { return }
        let given = close()
        dlog("Notetaker", "\(track.rawValue): opened again, \(cause), after \(given)", level: .notice)
        open()
    }

    // MARK: On `audio`

    /// Hands over what the device gave since the last time.
    private func handOver() {
        if let stream { handOver(stream.ring.take(), of: stream) }
    }

    private func handOver(_ chunks: [CaptureChunk], of stream: Stream) {
        guard !chunks.isEmpty else { return }
        stream.tally.add(chunks, now: clock.hostTime())
        let hasSound = chunks.contains { $0.samples.contains { $0 != 0 } }
        let isNews = lock.withLock {
            let wasHeard = state.watch.hasBeenHeard && !state.watch.isUnheard
            state.watch.took(hasSound: hasSound)
            return !wasHeard && state.watch.hasBeenHeard && !state.watch.isUnheard
        }
        if isNews { dlog("Notetaker", "\(track.rawValue): heard") }
        for buffer in stream.converter.convert(chunks) { deliver?(buffer) }
    }
}

/// What one opening of a device came to, for the log: numbers that nobody has measured on a real
/// call yet, and that the timeline's lead and tolerance are guesses at (`CallTimeline`).
private struct Tally {
    private let rate: Double
    private var frames = 0
    private var peak: Float = 0
    private var first: TimeInterval?
    private var end: TimeInterval = 0
    /// How long after its stamp a chunk was read, the least and the most: negative for one that is
    /// stamped with a time still to come, as an output's may be.
    private var late = (least: TimeInterval.infinity, most: -TimeInterval.infinity)

    init(rate: Double) { self.rate = rate }

    mutating func add(_ chunks: [CaptureChunk], now: TimeInterval) {
        for chunk in chunks {
            frames += chunk.samples.count
            peak = chunk.samples.reduce(peak) { max($0, abs($1)) }
            guard chunk.hostTime.isFinite else { continue }
            first = first ?? chunk.hostTime
            end = chunk.hostTime + Double(chunk.samples.count) / rate
            late = (min(late.least, now - chunk.hostTime), max(late.most, now - chunk.hostTime))
        }
    }

    func words(lost: Int) -> String {
        guard frames > 0 else { return "nothing" }
        // The two lengths differ by what the device's clock drifted and by its gaps.
        return String(format: "%.3f s by its samples, %.3f s by its stamps, read %.0f to %.0f ms after them, peak %.1f dB, %d frame(s) lost",
                      Double(frames) / rate, first.map { end - $0 } ?? 0, late.least * 1000, late.most * 1000, 20 * log10(max(peak, 1e-9)), lost)
    }
}
