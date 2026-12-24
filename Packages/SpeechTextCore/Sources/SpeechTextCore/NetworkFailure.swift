// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import os

// MARK: - What counts as "no connection"

/// Whether an error means the Mac could not reach the network at all, as opposed to a
/// provider that was reached and answered badly. Pure logic.
///
/// The answer decides what the user is told and what happens next: an offline failure
/// says "No connection — saved to History" and is retried by itself once the network is
/// back, where anything else keeps the provider's own words and waits for the user.
/// So the set is deliberately narrow — the codes URLSession uses when no request left
/// the machine or the link went down under one. A timeout is *not* in it: with the
/// network up it is a slow provider, and retrying it the moment the Wi-Fi comes back
/// would retry something the Wi-Fi never broke.
public enum NetworkFailure {
    /// `URLError` codes that mean there was no usable network.
    static let offlineURLErrorCodes: Set<Int> = [
        URLError.notConnectedToInternet.rawValue,   // -1009: no interface up
        URLError.networkConnectionLost.rawValue,    // -1005: the link went down mid-request
        URLError.cannotFindHost.rawValue,           // -1003: no DNS answer
        URLError.dnsLookupFailed.rawValue,          // -1006
        URLError.cannotConnectToHost.rawValue,      // -1004: nothing answered at all
        URLError.internationalRoamingOff.rawValue,  // -1018
        URLError.dataNotAllowed.rawValue,           // -1020: cellular data off
    ]

    /// POSIX codes a socket reports when the interface under it goes away.
    static let offlinePOSIXCodes: Set<Int> = [
        Int(ENETDOWN),     // 50
        Int(ENETUNREACH),  // 51
        Int(EHOSTUNREACH), // 65
    ]

    /// True when `error`, or any error it wraps (`NSUnderlyingErrorKey`), is one of the
    /// offline codes above.
    public static func isOffline(_ error: Error) -> Bool {
        isOffline(domain: (error as NSError).domain, code: (error as NSError).code)
            || underlying(of: error).map(isOffline) == true
    }

    /// `isOffline`, for a request to the server the user runs: nothing answering there is
    /// that server not running, which no network coming back would fix.
    public static func isOffline(_ error: Error, reachingOwnServer: Bool) -> Bool {
        guard reachingOwnServer else { return isOffline(error) }
        let error = error as NSError
        if error.domain == NSURLErrorDomain && error.code == URLError.cannotConnectToHost.rawValue { return false }
        return isOffline(error)
    }

    static func isOffline(domain: String, code: Int) -> Bool {
        switch domain {
        case NSURLErrorDomain: return offlineURLErrorCodes.contains(code)
        case NSPOSIXErrorDomain: return offlinePOSIXCodes.contains(code)
        default: return false
        }
    }

    private static func underlying(of error: Error) -> Error? {
        (error as NSError).userInfo[NSUnderlyingErrorKey] as? Error
    }
}

// MARK: - Local Network access

extension NetworkFailure {
    /// Whether a request to the user's server failed because macOS has not let SpeechText
    /// reach the local network, rather than because there is no network. Pure logic.
    ///
    /// macOS answers a request to another device with -1009 ("not connected") while the
    /// Local Network prompt is pending or was denied, though the Mac is online (#228). So
    /// it is told apart by the network path: -1009 with `NWPathMonitor` reporting a
    /// satisfied path, to a host that is not loopback — loopback needs no permission.
    /// It is not offline: the network never went away, so nothing retries it by itself,
    /// and the user is pointed at the setting instead.
    public static func isLocalNetworkDenied(_ error: Error, endpoint: ServerEndpoint?, pathSatisfied: Bool) -> Bool {
        guard let endpoint, endpoint.place != .thisMac, pathSatisfied else { return false }
        return isNotConnected(error)
    }

    /// `isLocalNetworkDenied`, with the path as `NetworkPath` last heard it.
    public static func isLocalNetworkDenied(_ error: Error, endpoint: ServerEndpoint?) -> Bool {
        isLocalNetworkDenied(error, endpoint: endpoint, pathSatisfied: NetworkPath.isSatisfied)
    }

    private static func isNotConnected(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == URLError.notConnectedToInternet.rawValue { return true }
        return underlying(of: error).map(isNotConnected) == true
    }
}

/// The Mac's network path as `NWPathMonitor` last reported it, for the requests that need
/// it (`NetworkFailure.isLocalNetworkDenied`). `OfflineRetry` owns the monitor and writes
/// here from its queue. Unknown until the first report, and read as not satisfied then,
/// which keeps a -1009 "No connection".
public enum NetworkPath {
    private struct State {
        var isSatisfied: Bool?
        var waiting: [UUID: AsyncStream<Bool>.Continuation] = [:]
    }
    private static let state = OSAllocatedUnfairLock(initialState: State())

    public static var isSatisfied: Bool { state.withLock { $0.isSatisfied == true } }

    /// How long the network has to stay up before the first retry. The path turns
    /// satisfied as soon as an interface has an address, which is often a moment before
    /// DNS answers — a retry sent at once would find "no network" and wait for the
    /// next outage to end.
    public static let settleDelay: TimeInterval = 2

    public static func update(isSatisfied: Bool) {
        let waiting = state.withLock { state in
            defer { state.isSatisfied = isSatisfied }
            return state.isSatisfied == !isSatisfied ? Array(state.waiting.values) : []
        }
        for waiter in waiting { waiter.yield(isSatisfied) }
    }

    /// Returns once the network has come back and stayed for `settle`, or after `limit` of time awake: for a
    /// call's line, which is not History's to retry (`OfflineRetry`) and has its queue waiting.
    static func back(within limit: TimeInterval, settle: TimeInterval = settleDelay) async {
        let id = UUID(), returned = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingNewest(1))
        state.withLock { $0.waiting[id] = returned.continuation }
        let ends = Task {
            try await Task.sleep(for: .seconds(limit), clock: .suspending)
            returned.continuation.finish()
        }
        var settles: Task<Void, any Error>?
        for await isUp in returned.stream {
            settles?.cancel()
            settles = !isUp ? nil : Task {
                try await Task.sleep(for: .seconds(settle))
                returned.continuation.finish()
            }
        }
        settles?.cancel()
        ends.cancel()
        state.withLock { $0.waiting[id] = nil }
    }
}

// MARK: - Reconnecting a stream

/// When a realtime stream that broke mid-recording is opened again, and how hard to try.
/// Pure logic; `StreamingRecognitionSession` asks it.
///
/// A reconnect exists for the overlay: after a short outage the user keeps seeing their
/// words instead of a transcript frozen where the link dropped. It is never what the
/// dictation's text rests on — the new socket did not hear the outage, so the stop takes
/// the upload, which has the whole segment on disk. That is why the policy can afford to
/// give up early: giving up costs only the live text.
public struct StreamReconnectPolicy: Sendable {
    /// The wait before each attempt within one outage — about 26 s of trying, which is
    /// what "a short outage" means here. Longer than the outage itself: once the Wi-Fi is
    /// back, macOS still needs a few seconds to join, take an address and answer DNS. An
    /// attempt made with no network fails at once and costs nothing, so the waits are
    /// what pace them.
    var delays: [TimeInterval]
    /// Outages one segment rides out. A link that keeps dropping is not a short outage,
    /// and every reconnect is a new realtime session that is paid for.
    var maxOutages: Int

    public init(delays: [TimeInterval] = [0.5, 1, 2, 3, 5, 5, 5, 5], maxOutages: Int = 3) {
        self.delays = delays
        self.maxOutages = maxOutages
    }

    /// POSIX codes a WebSocket reports when the connection under it went away — the
    /// peer or a middlebox reset it, or the interface vanished and took it along.
    static let droppedConnectionPOSIXCodes: Set<Int> = [
        Int(ECONNABORTED), // 53
        Int(ECONNRESET),   // 54
        Int(ENOTCONN),     // 57
        Int(ETIMEDOUT),    // 60
        Int(EPIPE),        // 32
    ]

    /// Whether a stream that failed with `error` is worth opening again: the network
    /// went away (`NetworkFailure.isOffline`), the connection dropped or stalled, or the
    /// server never started a session. Never a refusal — a rejected key, a quota, a
    /// rate limit, a request the server could not use — which a new socket would only
    /// hear again, nor our own failure to convert the audio.
    static func isReconnectable(_ error: Error) -> Bool {
        if NetworkFailure.isOffline(error) { return true }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == URLError.timedOut.rawValue { return true }
        if ns.domain == NSPOSIXErrorDomain, droppedConnectionPOSIXCodes.contains(ns.code) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error, isReconnectable(underlying) {
            return true
        }
        // Held audio filled up with no session to send it to: the server never answered.
        switch error {
        case TranscriptionError.realtime(_, let code, _): return code == "no_session"
        default: return false
        }
    }

    /// How long to wait before attempt `attempt` (0 for the first) of outage `outage`
    /// (1 for the first), or nil to give up and leave the segment to the upload.
    func delay(attempt: Int, outage: Int) -> TimeInterval? {
        guard outage <= maxOutages, delays.indices.contains(attempt) else { return nil }
        return delays[attempt]
    }
}

// MARK: - The user's server, out of reach

extension NetworkFailure {
    /// Whether a request to the user's server failed before the server could answer it:
    /// macOS kept SpeechText off the local network, allowed only https:// to the address,
    /// or nothing listened there. Edit selection then says "Couldn't reach your server"
    /// rather than blaming the instruction or the rewrite (#239). Pure logic.
    ///
    /// The typed errors come only from the server's own clients. The chat client has none
    /// for nothing listening — Settings' test reads any `LLMError` as a bad reply — so a
    /// bare `cannotConnectToHost` counts only when `reachingOwnServer`.
    public static func isServerUnreachable(_ error: Error, reachingOwnServer: Bool) -> Bool {
        switch error {
        case TranscriptionError.serverNoAnswer, TranscriptionError.localNetworkDenied, LLMError.localNetworkDenied:
            return true
        case is ServerHTTPSOnly:
            return true
        default:
            let ns = error as NSError
            return reachingOwnServer && ns.domain == NSURLErrorDomain && ns.code == URLError.cannotConnectToHost.rawValue
        }
    }
}
