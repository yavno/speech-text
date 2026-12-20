// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import CoreAudio
import Foundation
import SpeechTextCore
import os

/// The two devices a call is recorded from, over Core Audio: what is asked of it, and nothing of
/// when or how often, which is `CallTrackCapture`'s in SpeechTextCore.
///
/// Both are read by an IOProc, which hands over each buffer with the host time of its first sample
/// and needs no engine beside the one a dictation may be running. Nothing is set on a real device but
/// what this IOProc itself uses of it, since the call app and a dictation are using it too.
///
/// What a device was opened on is taken down before it is used, so that a change in the middle of an
/// opening is one that comes after it.

// MARK: - What the Mac plays

/// Everything this Mac plays but SpeechText itself: a process tap, read through a device that holds
/// nothing else (docs/specs/2026-11-25-notetaker.md › Capture).
///
/// `@unchecked Sendable`: called from one queue only (`CallDevice`).
final class MacSound: CallDevice, @unchecked Sendable {
    /// How the UID of the device the tap is read through begins. The device is private, which hides
    /// it from every app but this one, so `AudioInputDevices` has to leave it out.
    static let deviceUID = "SpeechText.call."

    private var opening: Opening?
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioDeviceID(kAudioObjectUnknown)
    private var openedOn: Ground?

    /// What the tap stands on.
    private struct Ground: Equatable {
        var output: AudioDeviceID
        var tapRate: Double
        /// The rate the ring is told, the device's that the tap is read through.
        var rate: Double
        var isAlive: Bool
    }

    private static func output() -> AudioDeviceID {
        var output = AudioDeviceID(kAudioObjectUnknown)
        _ = AudioInputDevices.read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, into: &output)
        return output
    }

    private static func rate(ofTap tap: AudioObjectID) -> Double {
        var format = AudioStreamBasicDescription()
        return AudioInputDevices.read(tap, kAudioTapPropertyFormat, into: &format) ? format.mSampleRate : 0
    }

    func open(ring: (Double) throws -> CaptureRing, changed: @escaping @Sendable () -> Void) throws -> String {
        // The one place that asks, until the app's minimum is macOS 15 (#306).
        guard #available(macOS 14.2, *) else { throw CallDeviceError.needsNewerMacOS }
        let opening = Opening(changed)
        self.opening = opening

        let output = Self.output(), own = AudioProcesses.own()
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: own.map { [$0] } ?? [])
        description.name = "SpeechText"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        let made = AudioHardwareCreateProcessTap(description, &tap)
        self.tap = tap
        try opening.step("AudioHardwareCreateProcessTap", made) { [tap, unowned opening] in
            opening.hasCoreAudioRestarted ? noErr : AudioHardwareDestroyProcessTap(tap)
        }
        let tapRate = Self.rate(ofTap: tap)

        // The tap is named as the device is made: added to it afterwards, it has been seen to give
        // only zeros. The output is not in it, so headphones that go take nothing from under it.
        var device = AudioDeviceID(kAudioObjectUnknown)
        let joined = AudioHardwareCreateAggregateDevice([
            kAudioAggregateDeviceNameKey: "SpeechText",
            kAudioAggregateDeviceUIDKey: Self.deviceUID + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            // Started at once, and not once something plays: a tap that gives nothing is to be seen.
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ] as CFDictionary, &device)
        self.device = device
        try opening.step("AudioHardwareCreateAggregateDevice", joined) { [device, unowned opening] in
            // The private device and its tap died with the old `coreaudiod`, and the new one may have given
            // their numbers away: to a device the user made, for all this app knows.
            opening.hasCoreAudioRestarted ? noErr : AudioHardwareDestroyAggregateDevice(device)
        }

        var sign = noErr
        let format = try opening.read(device, ring: ring) {
            // For the log alone. Nothing says whether macOS lets the tap be heard, but Chromium takes
            // it for a no when a tap does not take its own description back, asked at this very step:
            // making the IOProc is what puts the question to the user, its comment says, and waits for
            // the answer. Apple's sample has it that the start does, and then this comes too early. So
            // the sound itself decides (`CaptureWatch`), until a real call has shown what this is worth.
            var reference = Unmanaged.passUnretained(description).toOpaque()
            var address = AudioInputDevices.address(kAudioTapPropertyDescription)
            sign = AudioObjectSetPropertyData(tap, &address, 0, nil, UInt32(MemoryLayout.size(ofValue: reference)), &reference)
        }
        openedOn = Ground(output: output, tapRate: tapRate, rate: format.mSampleRate, isAlive: AudioInputDevices.isAlive(device))
        opening.listen(to: kAudioHardwarePropertyDefaultOutputDevice, of: AudioObjectID(kAudioObjectSystemObject))
        opening.listen(to: kAudioTapPropertyFormat, of: tap)
        return """
            \(Int(format.mSampleRate)) Hz, \(format.mChannelsPerFrame) channel(s), of a tap at \(Int(tapRate)) Hz, \
            its description set back: \(sign), without this app: \(own != nil)
            """
    }

    func close() {
        opening?.undo()
        (opening, openedOn) = (nil, nil)
    }

    func isOutdated() -> Bool {
        guard let opening, let openedOn else { return false }
        let now = Ground(output: Self.output(), tapRate: Self.rate(ofTap: tap), rate: Opening.format(of: device)?.mSampleRate ?? 0,
                         isAlive: AudioInputDevices.isAlive(device))
        return opening.hasCoreAudioRestarted || now != openedOn
    }

    func isAnythingPlaying() -> Bool { AudioProcesses.isAnythingPlaying() }
}

// MARK: - The microphone

/// The microphone the call app records from, or dictation's choice when none does
/// (`CallApps.microphone`), opened beside whatever dictation has open and with no voice processing.
///
/// `@unchecked Sendable`: called from one queue only (`CallDevice`).
final class CallMicrophone: CallDevice, @unchecked Sendable {
    /// Dictation's, as it was when the call began.
    private let choice: MicrophoneChoice
    private var opening: Opening?
    private var device = AudioDeviceID(kAudioObjectUnknown)
    private var openedOn: Ground?
    /// The microphone that is open, or was until it was closed to be opened again.
    private var open: String?

    /// What the capture stands on. Not the number of channels, which the ring counts anew in every
    /// buffer.
    private struct Ground: Equatable {
        var microphone: String?
        var rate: Double
        var isAlive: Bool
    }

    init(_ choice: MicrophoneChoice) { self.choice = choice }

    private func chosen() -> (microphone: String?, isNamed: Bool) {
        let devices = AudioInputDevices.all()
        if let named = CallApps.microphone(AudioProcesses.all(), connected: Set(devices.map(\.uid)), open: open) { return (named, true) }
        let system = AudioInputDevices.defaultInputUID()
        return (MicrophoneResolution.resolve(choice, devices: devices, defaultUID: system).device?.uid ?? system, false)
    }

    func open(ring: (Double) throws -> CaptureRing, changed: @escaping @Sendable () -> Void) throws -> String {
        // Refused, a microphone gives silence and no error.
        guard ![.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio)) else { throw CallDeviceError.notAllowed }
        let before = open, (microphone, isNamed) = chosen()
        // One that cannot be opened is not held on to.
        open = nil
        guard let microphone, let device = AudioInputDevices.deviceID(forUID: microphone) else { throw CallDeviceError.noDevice("no microphone") }
        let opening = Opening(changed)
        (self.opening, self.device) = (opening, device)
        let format = try opening.read(device, ring: ring)
        open = microphone
        openedOn = Ground(microphone: microphone, rate: format.mSampleRate, isAlive: AudioInputDevices.isAlive(device))
        opening.listen(to: kAudioDevicePropertyDeviceIsAlive, of: device)
        opening.listen(to: kAudioDevicePropertyNominalSampleRate, of: device)
        return """
            \(Int(format.mSampleRate)) Hz, \(format.mChannelsPerFrame) channel(s), \(AudioInputDevices.transport(of: device)), \
            \(microphone == before ? "the same as before" : isNamed ? "an app's that records" : "dictation's choice")
            """
    }

    func close() {
        opening?.undo()
        (opening, openedOn) = (nil, nil)
    }

    func isOutdated() -> Bool {
        guard let opening, let openedOn else { return false }
        let now = Ground(microphone: chosen().microphone, rate: Opening.format(of: device)?.mSampleRate ?? 0, isAlive: AudioInputDevices.isAlive(device))
        return opening.hasCoreAudioRestarted || now != openedOn
    }

    /// Not asked of a microphone, which has something to give whether or not anything plays.
    func isAnythingPlaying() -> Bool { false }
}

// MARK: - One opening

/// What one opening of a device made in Core Audio, undone in the opposite order.
///
/// `@unchecked Sendable`: its steps are the device's queue's, and the restart has a lock.
private final class Opening: @unchecked Sendable {
    private var steps: [() -> Void] = []
    private let changed: @Sendable () -> Void
    private let restarted = OSAllocatedUnfairLock(initialState: false)

    /// Where listeners are called: a queue that only passes it on, since a listener taken away on the
    /// queue it is called on may wait for itself.
    private static let listening = DispatchQueue(label: "SpeechText.CallDevices.listening", qos: .userInitiated)

    /// `mach_absolute_time`'s tick in seconds, the clock of `mHostTime` and of `CallClock`.
    private static let tick: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1_000_000_000
    }()

    init(_ changed: @escaping @Sendable () -> Void) {
        self.changed = changed
        listen(to: kAudioHardwarePropertyServiceRestarted, of: AudioObjectID(kAudioObjectSystemObject)) { [restarted] in
            restarted.withLock { $0 = true }
        }
    }

    /// Throws unless the step that has been made went well, and keeps how it is undone.
    func step(_ name: String, _ status: OSStatus, undo: @escaping () -> OSStatus) throws {
        guard status == noErr else { throw CallDeviceError.step(name, status: status) }
        steps.append {
            let undone = undo()
            if undone != noErr { dlog("Notetaker", "\(CallDeviceError.step("undoing \(name)", status: undone))", level: .notice) }
        }
    }

    func undo() {
        while let step = steps.popLast() { step() }
    }

    /// Whether `coreaudiod` was started again since. Nothing made before is there any more.
    var hasCoreAudioRestarted: Bool { restarted.withLock { $0 } }

    /// The form a device's sound comes in: that of its first stream, whose rate is the device's.
    static func format(of device: AudioDeviceID) -> AudioStreamBasicDescription? {
        var format = AudioStreamBasicDescription()
        guard let stream = AudioInputDevices.objects(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).first,
              AudioInputDevices.read(stream, kAudioStreamPropertyVirtualFormat, into: &format) else { return nil }
        return format
    }

    /// Has the device's sound written to a ring from here on, from its real-time thread.
    /// `beforeStart` is run with everything in place but the device still at rest.
    func read(_ device: AudioDeviceID, ring: (Double) throws -> CaptureRing, beforeStart: () -> Void = {}) throws -> AudioStreamBasicDescription {
        guard let format = Self.format(of: device) else { throw CallDeviceError.noDevice("no input stream") }
        guard format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32
        else { throw CallDeviceError.noDevice("no 32-bit float sound") }

        let ring = try ring(format.mSampleRate), tick = Self.tick
        var made: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&made, device, nil) { @Sendable _, sound, time, _, _ in
            let time = time.pointee
            ring.write(sound, hostTime: time.mFlags.contains(.hostTimeValid) ? Double(time.mHostTime) * tick : .nan)
        }
        try step("AudioDeviceCreateIOProcID", status) { [made] in made.map { AudioDeviceDestroyIOProcID(device, $0) } ?? noErr }
        guard let made else { throw CallDeviceError.noDevice("no IOProc") }
        useNoOutput(of: device, made)
        beforeStart()
        // A stop that answers has waited for the buffer under way.
        try step("AudioDeviceStart", AudioDeviceStart(device, made)) { AudioDeviceStop(device, made) }
        return format
    }

    /// A headset may be one device with a microphone and an output, and an IOProc runs every stream
    /// of its device unless it says otherwise: the output would be kept open for silence.
    private func useNoOutput(of device: AudioDeviceID, _ proc: AudioDeviceIOProcID) {
        let streams = AudioInputDevices.objects(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).count
        guard streams > 0 else { return }
        // The header's struct ends in an array of one flag, with room for the others after it.
        let size = MemoryLayout<AudioHardwareIOProcStreamUsage>.size + (streams - 1) * MemoryLayout<UInt32>.size
        let usage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { usage.deallocate() }
        memset(usage, 0, size)
        let header = usage.bindMemory(to: AudioHardwareIOProcStreamUsage.self, capacity: 1)
        header.pointee.mIOProc = unsafeBitCast(proc, to: UnsafeMutableRawPointer.self)
        header.pointee.mNumberStreams = UInt32(streams)
        var address = AudioInputDevices.address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeOutput)
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(size), usage)
    }

    /// Has `changed` called when a property changes. One that cannot be listened to is seen at the
    /// next look all the same.
    func listen(to selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                of object: AudioObjectID, _ note: @escaping @Sendable () -> Void = {}) {
        let address = AudioInputDevices.address(selector, scope)
        let listener: AudioObjectPropertyListenerBlock = { @Sendable [changed] _, _ in
            note()
            changed()
        }
        var added = address
        guard AudioObjectAddPropertyListenerBlock(object, &added, Self.listening, listener) == noErr else { return }
        steps.append {
            var address = address
            AudioObjectRemovePropertyListenerBlock(object, &address, Self.listening, listener)
        }
    }
}

// MARK: - The processes

/// The processes that have to do with sound, as Core Audio lists them. Which of them is the call is
/// `CallApps`' to say.
enum AudioProcesses {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    /// This app's own, which the tap leaves out.
    static func own() -> AudioObjectID? {
        var address = AudioInputDevices.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid(), object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    /// Those that record or play now, but for this app. Asked once a second while a call is recorded:
    /// the two questions put to each of 28 processes, none of which did either, took 9 ms and 7 ms of
    /// `coreaudiod`'s time, under 1% of a core (an Apple silicon Mac, macOS 27.0.1, 2026-12-17). The
    /// few that do cost some questions more, which is not in that.
    static func all() -> [AudioProcess] {
        AudioInputDevices.objects(system, kAudioHardwarePropertyProcessObjectList).compactMap { process in
            let isRecording = runs(process, kAudioProcessPropertyIsRunningInput), isPlaying = runs(process, kAudioProcessPropertyIsRunningOutput)
            guard isRecording || isPlaying, let pid = pid(of: process), pid != getpid() else { return nil }
            let devices = isRecording ? AudioInputDevices.objects(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput) : []
            return AudioProcess(pid: pid, app: program(of: pid).flatMap(CallApps.app(ofProgram:)), isRecording: isRecording, isPlaying: isPlaying,
                                microphones: devices.compactMap { AudioInputDevices.string($0, kAudioDevicePropertyDeviceUID) })
        }
    }

    static func isAnythingPlaying() -> Bool {
        AudioInputDevices.objects(system, kAudioHardwarePropertyProcessObjectList).contains {
            runs($0, kAudioProcessPropertyIsRunningOutput) && pid(of: $0) != getpid()
        }
    }

    private static func runs(_ process: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var runs = UInt32(0)
        return AudioInputDevices.read(process, selector, into: &runs) && runs != 0
    }

    private static func pid(of process: AudioObjectID) -> pid_t? {
        var pid = pid_t(0)
        return AudioInputDevices.read(process, kAudioProcessPropertyPID, into: &pid) ? pid : nil
    }

    private static func program(of pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}
