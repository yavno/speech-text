// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import CoreAudio
import Foundation
import Observation
import os

// MARK: - Playing a call's recording

public enum CallSpeed: Double, CaseIterable, Sendable {
    case normal = 1
    case faster = 1.5
    case double = 2

    /// What a press of the one button turns it to.
    public var next: CallSpeed { Self.allCases[(Self.allCases.firstIndex(of: self)! + 1) % Self.allCases.count] }

    /// "1.5×", with the app language's decimal sign.
    public var title: String { rawValue.formatted(.number.locale(numberLocale)) + "×" }
}

/// Plays one recording at a time. There is one for the process, so two calls are never heard at
/// once. The engine is started and stopped on a queue of its own, since a Bluetooth output can take
/// seconds over it, and it says it plays only once it does.
@MainActor @Observable
public final class CallPlayer {
    public enum State: Sendable {
        case paused
        /// Asked to play, and nothing is heard yet.
        case starting
        case playing
    }

    public private(set) var state = State.paused
    public private(set) var time: TimeInterval = 0
    public private(set) var length: TimeInterval = 0
    /// The last try could not be played: there is no sound output, it did not start in time, or the
    /// file is gone.
    public private(set) var failed = false
    public var speed = CallSpeed.normal {
        didSet { sound?.set(speed: speed) }
    }

    /// Told of every change of `time`, so that whoever needs to know only which line is being said
    /// is not drawn anew ten times a second.
    @ObservationIgnored var moved: () -> Void = {}
    @ObservationIgnored private(set) var sound: CallSound?
    @ObservationIgnored private var url: URL?
    /// Counts what was asked of the sound: what it says of itself before the last of that is old.
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private let output: CallSound.Output

    /// How long a sound may say nothing of itself before it is given up, in seconds: an output
    /// device that does not start, one that stops in the middle, a file on a server that is gone. A
    /// first guess: long for Bluetooth headphones that have to connect, and no measurement behind it.
    public nonisolated static let patience: TimeInterval = 10
    @ObservationIgnored private let patience: TimeInterval
    @ObservationIgnored private var lastNews = ContinuousClock.now
    @ObservationIgnored private var watch: Task<Void, Never>?

    public convenience init() { self.init(output: .device) }
    init(output: CallSound.Output, patience: TimeInterval = CallPlayer.patience) { (self.output, self.patience) = (output, patience) }

    func load(_ file: CallRecording.File) {
        unload()
        (url, length) = (file.url, file.length)
    }

    func unload() {
        pause()
        (sound, url) = (nil, nil)
        (time, length, failed) = (0, 0, false)
        moved()
    }

    public func play() {
        guard url != nil, state == .paused else { return }
        // From the end there is nothing more to hear.
        if time >= length { move(to: 0) }
        (state, failed) = (.starting, false)
        ask()
        moved()
    }

    public func pause() {
        guard state != .paused else { return }
        stop()
        moved()
    }

    public func seek(to time: TimeInterval) {
        guard url != nil else { return }
        move(to: min(max(0, time), length))
        if state != .paused { ask() }
    }

    private func ask() {
        guard let url else { return }
        let sound = sound ?? CallSound(url, length: length, output: output) { [weak self] asked, event in
            Task { @MainActor in self?.take(event, asked: asked) }
        }
        self.sound = sound
        asked += 1
        lastNews = .now
        sound.play(from: time, speed: speed, asked: asked)
        watch = watch ?? Task { [weak self, patience] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(patience / 10))
                guard !Task.isCancelled, let self else { return }
                if lastNews.duration(to: .now) > .seconds(patience) { giveUp() }
            }
        }
    }

    private func stop() {
        state = .paused
        asked += 1
        sound?.stop()
        watch?.cancel()
        watch = nil
    }

    /// The sound's queue may be held for good by whatever hangs, so the next play has another one.
    /// This one ends by itself once it is let go.
    private func giveUp() {
        dlog("Notetaker", "the recording was given up: it said nothing for \(Int(patience)) s", level: .error)
        stop()
        sound = nil
        failed = true
    }

    private func move(to time: TimeInterval) {
        self.time = time
        moved()
    }

    private func take(_ event: CallSound.Event, asked: Int) {
        guard asked == self.asked, state != .paused else { return }
        switch event {
        case .at(let time):
            if state == .starting { state = .playing } else if time == self.time { return }
            lastNews = .now
            move(to: time)
        case .ended:
            stop()
            move(to: length)
        // Where it was then, so that the next press goes on from there.
        case .interrupted: stop()
        case .failed:
            stop()
            failed = true
        }
    }

    #if DEBUG
    /// Shows what is made up, for a picture. Nothing is loaded.
    func pose(_ time: TimeInterval, of length: TimeInterval) { (self.time, self.length) = (time, length) }
    #endif
}

/// The engine under `CallPlayer`. The file has the microphone on the left and the call on the
/// right; both are mixed into one channel, so each side is heard in both ears as loud as it is in
/// the file. The speed is changed after that, by a unit that keeps the pitch: at 2× a voice is at its
/// own pitch and within 1 dB of its level. A limiter comes last, since the two sides together may be
/// twice as loud as there is room for, as when the microphone hears the call (docs/decisions.md › A
/// recording is played through an engine made for that play).
///
/// An engine is made at every play and let go at every pause, so that nothing is held of the
/// output device while nothing plays, and a device chosen meanwhile is the one that is played on.
/// Its `inputNode` is never asked for: that would open the microphone.
///
/// `@unchecked Sendable`: everything that varies is touched on `queue` alone. A file on a server that is
/// gone, or an audio device that hangs, holds the queue and nobody else.
final class CallSound: @unchecked Sendable {
    enum Event: Equatable, Sendable {
        case at(TimeInterval)
        case ended
        /// The output device went, or another one was chosen.
        case interrupted
        case failed
    }

    enum Output {
        case device
        /// For a test: the sound goes into memory and no device is opened. It is told which device
        /// there would be.
        case memory(device: @Sendable () -> AudioDeviceID)
    }

    /// How often the time is told, in seconds.
    static let tick = 0.1
    static let memoryFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!

    private struct Playing {
        let engine: AVAudioEngine
        let player: AVAudioPlayerNode
        let pitch: AVAudioUnitTimePitch
        let limiter: AVAudioUnitEffect
        let file: AVAudioFile
        /// Where in the recording the player's own count begins.
        var from: TimeInterval
        /// Where the ear is, as it was last looked at.
        var heard: TimeInterval
        var asked: Int
        let device: AudioDeviceID?
        let observer: NSObjectProtocol
    }

    private let url: URL
    private let length: TimeInterval
    private let output: Output
    private let report: @Sendable (Int, Event) -> Void
    private let queue = DispatchQueue(label: "SpeechText.CallSound", qos: .userInitiated)
    /// The last play that was asked for, and nil once it was called off: the queue may come to one
    /// long after, behind a device that answers late.
    private let wanted = OSAllocatedUnfairLock<Int?>(initialState: nil)
    private var playing: Playing?
    private var timer: DispatchSourceTimer?
    /// How often it was started again by itself since it was last asked to play.
    private var restarts = 0

    /// `report` is called on the queue, with the number its play was asked under.
    init(_ url: URL, length: TimeInterval, output: Output, report: @escaping @Sendable (Int, Event) -> Void) {
        (self.url, self.length, self.output, self.report) = (url, length, output, report)
    }

    private var isInMemory: Bool { if case .memory = output { true } else { false } }

    /// Plays from `time`, whether it plays already or not.
    func play(from time: TimeInterval, speed: CallSpeed, asked: Int) {
        wanted.withLock { $0 = asked }
        queue.async { [self] in
            restarts = 0
            begin(from: time, speed: speed, asked: asked)
        }
    }

    private func begin(from time: TimeInterval, speed: CallSpeed, asked: Int) {
        func isWanted() -> Bool { wanted.withLock { $0 } == asked }
        guard isWanted() else { return }
        do {
            if playing == nil { try open(asked) }
            // Called off meanwhile, its end is next on the queue.
            if isWanted() { start(from: time, speed: speed, asked: asked) }
        } catch {
            dlog("Notetaker", "the recording could not be played: \(logged(error))", level: .error)
            close()
            report(asked, .failed)
        }
    }

    func stop() {
        wanted.withLock { $0 = nil }
        queue.async { [self] in close() }
    }

    func set(speed: CallSpeed) { queue.async { [self] in playing?.pitch.rate = Float(speed.rawValue) } }

    private func open(_ asked: Int) throws {
        let file = try AVAudioFile(forReading: url)
        let engine = AVAudioEngine(), player = AVAudioPlayerNode(), both = AVAudioMixerNode(), pitch = AVAudioUnitTimePitch()
        let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        if isInMemory {
            try engine.enableManualRenderingMode(.offline, format: Self.memoryFormat, maximumFrameCount: 4096)
        } else {
            // With no output device its format is empty, and to connect to that stops the app.
            let format = engine.outputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw POSIXError(.ENODEV) }
        }
        for node in [player, both, pitch, limiter] { engine.attach(node) }
        let one = AVAudioFormat(standardFormatWithSampleRate: file.processingFormat.sampleRate, channels: 1)
        engine.connect(player, to: both, format: file.processingFormat)
        engine.connect(both, to: pitch, format: one)
        engine.connect(pitch, to: limiter, format: one)
        engine.connect(limiter, to: engine.mainMixerNode, format: one)
        // What the mixer took off each side for there being two, in dB; and 0.45 dB off the whole,
        // since the limiter lets single samples through 0.2 dB too loud.
        AudioUnitSetParameter(limiter.audioUnit, kLimiterParam_PreGain, kAudioUnitScope_Global, 0, 3, 0)
        engine.mainMixerNode.outputVolume = 0.95
        // It comes on a queue of the engine's own, on which the engine must not be let go of.
        let observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self, id = ObjectIdentifier(engine)] _ in
            guard let self else { return }
            queue.async { self.changed(id) }
        }
        playing = Playing(engine: engine, player: player, pitch: pitch, limiter: limiter, file: file, from: 0, heard: 0, asked: asked, device: device, observer: observer)
        try engine.start()
        guard !isInMemory else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.tick, repeating: Self.tick)
        timer.setEventHandler { [weak self] in self?.look() }
        timer.resume()
        self.timer = timer
    }

    private func start(from time: TimeInterval, speed: CallSpeed, asked: Int) {
        guard let playing else { return }
        (self.playing!.from, self.playing!.heard, self.playing!.asked) = (time, time, asked)
        let first = AVAudioFramePosition(time * playing.file.processingFormat.sampleRate)
        playing.player.stop()
        // What it still holds of the place before.
        playing.pitch.reset()
        playing.pitch.rate = Float(speed.rawValue)
        if first < playing.file.length {
            playing.player.scheduleSegment(playing.file, startingFrame: first, frameCount: AVAudioFrameCount(playing.file.length - first), at: nil)
        }
        // It may have stopped itself a moment ago, its notice still on its way (`changed`). To play on
        // one that does not run does nothing on macOS 27.0.1; on an older one, whose `play` has no
        // form that returns an error, nobody tried, so it is not asked.
        if playing.engine.isRunning { playing.player.play() }
    }

    /// Tells the time, or that the end was reached. The player counts on past the end of the file,
    /// so the end is known once the last of it has been heard and not when it was handed on.
    func look() {
        guard let playing, let now = playing.player.lastRenderTime, let played = playing.player.playerTime(forNodeTime: now) else { return }
        // What was read and is still on its way to the ear, at the speed it is read with. At 1× the
        // speed unit hands every sample on at once, whatever it says.
        let late = (playing.pitch.rate == 1 ? 0 : playing.pitch.latency) + playing.limiter.latency
            + (isInMemory ? 0 : playing.engine.outputNode.presentationLatency)
        let heard = playing.from + max(0, Double(played.sampleTime) / played.sampleRate - late * Double(playing.pitch.rate))
        self.playing!.heard = heard
        guard heard >= length else { return report(playing.asked, .at(heard)) }
        close()
        report(playing.asked, .ended)
    }

    /// The engine has stopped itself. With another device now, or none, the recording stays
    /// stopped: what was in a person's headphones is not to go on from the loudspeakers. The same
    /// device has only changed its format, as Bluetooth headphones do when they are first played
    /// on, and it is gone on from where it was; three times, in case they do nothing else.
    private func changed(_ engine: ObjectIdentifier) {
        // It may be about one that was let go of since.
        guard let was = playing, ObjectIdentifier(was.engine) == engine else { return }
        close()
        guard device == was.device, restarts < 3 else { return report(was.asked, .interrupted) }
        restarts += 1
        begin(from: was.heard, speed: CallSpeed(rawValue: Double(was.pitch.rate)) ?? .normal, asked: was.asked)
    }

    /// The Mac's output device; nil when it has none.
    private var device: AudioDeviceID? {
        if case .memory(let device) = output { return device() }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        return device
    }

    /// An engine's release waits for its output unit, which a device the system no longer knows can
    /// hold for good (`EngineCapture`): it is made where nobody waits.
    private static let releases = DispatchQueue(label: "SpeechText.CallSound.release", qos: .utility)

    private func close() {
        timer?.cancel()
        timer = nil
        guard let observer = playing?.observer else { return }
        NotificationCenter.default.removeObserver(observer)
        playing?.player.stop()
        playing?.engine.stop()
        let engine = Unmanaged.passRetained(playing!.engine)
        playing = nil
        Self.releases.async { engine.release() }
    }

    /// For a test, which renders the sound (`Output.memory`) and makes the engine say what a device
    /// would: on the queue, and nil while nothing plays.
    func withEngine<T>(_ work: (AVAudioEngine) throws -> T) rethrows -> T? {
        try queue.sync { try playing.map { try work($0.engine) } }
    }
}
