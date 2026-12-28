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
    /// What the container says of its length, in frames, as its writer recorded it.
    public struct Recorded: Equatable, Sendable {
        /// The frames of the recording itself.
        public var valid: Int
        /// What AAC put before the sound, and after it to fill the last packet. A decoder takes
        /// both off by this very record, or leaves them in.
        public var priming: Int
        public var remainder: Int

        public init(valid: Int, priming: Int, remainder: Int) {
            (self.valid, self.priming, self.remainder) = (valid, priming, remainder)
        }
    }

    public var channels: Int
    /// How many samples it decoded to at 16 kHz, counted as they were read.
    public var samples: Int
    public var recorded: Recorded
    /// The channels that decoded to no sound: nothing louder than what the other channel leaves
    /// in an empty one (`CallKeeping.leak`).
    public var silent: Set<CallTrack>

    public init(channels: Int, samples: Int, recorded: Recorded, silent: Set<CallTrack>) {
        (self.channels, self.samples, self.recorded, self.silent) = (channels, samples, recorded, silent)
    }

    /// Whether every packet of a recording of `length` samples is there: the container says it
    /// holds exactly that many, and it decoded to that many, or to that many with what AAC added
    /// still on it at either end or at both.
    ///
    /// Measured at 64 kbit/s on macOS 27.0.1, 2026-12-15, and on no other: files of every length
    /// from one sample to two hours say their length exactly and decode to exactly that. A packet
    /// that is spoiled decodes, with no error, to none of its 1,024 frames, while the container
    /// goes on saying what it said; the file then reads short by those less the remainder, which
    /// can be a single sample. So no shorter count passes, by however little, nor any other
    /// longer one: from a decoder that takes nothing off, a file with a packet gone is longer
    /// than the recording too.
    ///
    /// Of a macOS nobody measured it assumes that the writer records these three numbers truly,
    /// as `kAudioFilePropertyPacketTableInfo` is there to hold them, and that a decoder takes an
    /// end off whole or leaves it whole. Where that does not hold every call is refused and stays
    /// in its journal. From a decoder that takes nothing off, three packets gone from a file
    /// whose remainder is exactly 960 would pass: 2,112 + 960 is three packets.
    ///
    /// It finds a packet that is gone and not a sound that is wrong: of 60 files with one byte
    /// changed, 49 still read back at the right length. Nothing here compares the sound with the
    /// journal's. What guards the file once it has passed is that the kept copy has to be this
    /// one byte for byte (`CallKeeping`).
    func isWhole(_ length: Int) -> Bool {
        let (priming, remainder) = (recorded.priming, recorded.remainder)
        return recorded.valid == length && [0, priming, remainder, priming + remainder].contains(samples - length)
    }
}

/// Makes the file that is kept of a call (`AACCallEncoder`).
///
/// Two calls and not one that answers for itself: the journal's audio is deleted on the
/// strength of `read`, so what an encoder believes it wrote is no answer. `read` opens the
/// closed file anew and decodes it to the end.
public protocol CallAudioEncoder: Sendable {
    /// Encodes the tracks to one AAC `.m4a` at `url`, over whatever is there: two channels, the
    /// microphone on the left and the call on the right, `tracks.samples` long. Returns once
    /// the file is closed.
    func encode(_ tracks: CallTracks, to url: URL) async throws

    /// What the file at `url` holds: how many samples it says it has, how many it decodes to, and
    /// which channels hold no sound at all, the last two from the samples themselves. A file of the right length can still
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

    /// What a write that failed is to be called.
    public init(writing error: Error) {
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
