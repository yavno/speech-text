// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// MARK: - What a call session is handed

/// A stretch of one track as its capture hands it over: 16 kHz mono already.
public struct CallAudioBuffer: Sendable {
    /// When the first sample was captured, on the clock `CallClock.hostTime` reads, in seconds;
    /// not a number when the device gave no time (`CallTimeline.place`).
    public var hostTime: TimeInterval
    public var samples: [Int16]

    public init(hostTime: TimeInterval, samples: [Int16]) {
        self.hostTime = hostTime
        self.samples = samples
    }
}

/// One of a call's two captures: the tap on the call's sound, or the microphone.
public protocol CallAudioSource: Sendable {
    /// Starts capturing. Every buffer goes to `deliver`, in the order captured, from any one
    /// thread; it writes to the disk, so never from the device's real-time thread. Throws when
    /// there is nothing to capture from — no permission, no device — and the call is then
    /// recorded without this track. A capture that loses its device later rebuilds itself and
    /// goes on delivering; the stretch between is silence in its track.
    func start(_ deliver: @escaping @Sendable (CallAudioBuffer) -> Void) throws

    /// Stops capturing. Returns only once every buffer captured has been delivered and none
    /// will be after: the recording is ended next, and a buffer handed over then is lost
    /// (`CallTimeline.end(at:now:)`).
    func stop()
}

/// The time, twice: the monotonic clock buffers are stamped with, and the one on the wall.
public struct CallClock: Sendable {
    /// Seconds on the clock of a buffer's host time, which stands still while the Mac sleeps.
    public var hostTime: @Sendable () -> TimeInterval
    public var date: @Sendable () -> Date
    public var timeZone: @Sendable () -> TimeZone

    public init(hostTime: @escaping @Sendable () -> TimeInterval, date: @escaping @Sendable () -> Date,
                timeZone: @escaping @Sendable () -> TimeZone) {
        self.hostTime = hostTime
        self.date = date
        self.timeZone = timeZone
    }

    /// `DispatchTime`'s clock is `mach_absolute_time` (dispatch/time.h, macOS 27 SDK), which is
    /// what a capture has to turn its buffers' `mHostTime` into seconds of.
    public static let system = CallClock(hostTime: { TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 },
                                         date: { Date() }, timeZone: { .current })
}

/// A closed journal's two tracks, as an encoder reads them.
public struct CallTracks: Equatable, Sendable {
    /// Plain files of 16-bit, 16 kHz, mono, little-endian samples (`CallJournal`).
    public var microphone: URL
    public var call: URL
    /// The length of the recording, in samples: the longer track's. After a crash the other
    /// may be shorter, or end in half a sample, and is silence from its last whole sample on.
    public var samples: Int
}

/// What an audio file turned out to hold once it was opened again and read to its end.
public struct CallAudioFile: Equatable, Sendable {
    public var channels: Int
    /// Its length in samples at 16 kHz, whatever rate it was written at.
    public var samples: Int
    /// The channels that decoded to nothing but silence, every sample zero at 16 bits.
    public var silent: Set<CallTrack>

    public init(channels: Int, samples: Int, silent: Set<CallTrack>) {
        self.channels = channels
        self.samples = samples
        self.silent = silent
    }
}

/// Makes the file that is kept of a call. It is the app's, since it needs AVFoundation.
///
/// Two calls and not one that answers for itself: the journal's audio is deleted on the
/// strength of `read`, so what an encoder believes it wrote is no answer. `read` opens the
/// closed file anew and decodes it to the end.
public protocol CallAudioEncoder: Sendable {
    /// Encodes the tracks to one AAC `.m4a` at `url`, over whatever is there: two channels, the
    /// microphone on the left and the call on the right, `tracks.samples` long. Returns once
    /// the file is closed.
    func encode(_ tracks: CallTracks, to url: URL) async throws

    /// What the file at `url` holds, from its decoded samples and not from its header: how many
    /// there are, and which channels hold no sound at all. A file of the right length can still
    /// be silence — an encoder fed the wrong buffer, a channel never filled — and the journal's
    /// audio would be deleted for it, so a channel that is silent where the journal's track was
    /// heard is refused (`CallKeeping.audible`).
    func read(_ url: URL) async throws -> CallAudioFile
}

// MARK: - What goes wrong, as values

/// Why a recording stopped by itself or may not all be on the disk, or why a call is still owed
/// its file. The app words it.
public enum CallTrouble: Equatable, Sendable {
    case diskFull
    /// A write that failed for any other reason.
    case writeFailed
    /// The encoder failed, or its file could not be read back.
    case encoderFailed
    /// The file is not the recording: the encoder's has the wrong length, not two channels or no
    /// sound, or the kept one is not the one that was checked.
    case wrongFile
    /// The folder the kept file is in is not there to look at: a drive unplugged, a cloud folder
    /// not mounted.
    case outOfReach

    init(writing error: Error) {
        self = Self.isDiskFull(error as NSError) ? .diskFull : .writeFailed
    }

    static func isDiskFull(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileWriteOutOfSpace.rawValue { return true }
        if error.domain == NSPOSIXErrorDomain, [ENOSPC, EDQUOT].contains(Int32(error.code)) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isDiskFull) ?? false
    }
}

/// An error as the log may hold it. Its description names the file, and so the folder and the
/// meeting's title.
func logged(_ error: Error) -> String {
    if let refusal = error as? NoteWriteRefusal {
        switch refusal {
        case .anotherCall: return "another call's note"
        case .notACallNote: return "no call's note"
        case .final: return "a final note"
        case .otherSchema: return "another schema"
        case .sectionOff: return "a section switched off"
        case .notAName: return "not a name"
        }
    }
    let error = error as NSError
    return "\(error.domain) \(error.code)"
}
