// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// What transcribes a call: the engine dictation uses, or the one picked for calls in Settings ›
/// Notetaker, through the model a recording of it is uploaded to, as a dictation's fallback has it
/// (`RecordingConfiguration.batchModel`). Read from the settings as a call begins, with the
/// Dictionary and the rules a dictation's final text has, and that call's to its end; only the key
/// is asked for anew at each request (`CallUpload`).
///
/// One that cannot be used is never replaced by another: the audio would go to someone the user did
/// not pick. The call is recorded without a transcript, and `lack` says why. A call found at launch
/// is held to what its user was told as it began (`heir`).
public struct CallEngine: Identifiable, Sendable {
    /// Why there is nothing to transcribe a call with.
    public enum Lack: Error, Equatable, Sendable {
        /// Dictation is on Apple's recognizer, which takes no file, and whose uploads go to Groq:
        /// for a call nobody picked that (decision 15).
        case appleRecognizer
        case batch(RecordingConfiguration.BatchLack)
    }

    private let settings: RecordingConfiguration
    public let lack: Lack?

    init(_ settings: RecordingConfiguration, modelInstalled: (String) -> Bool) {
        self.settings = settings
        lack = settings.provider == .apple ? .appleRecognizer : settings.batchLacks(modelInstalled: modelInstalled).map(Lack.batch)
    }

    /// The engine as the settings are now; `picked` is the one picked for calls, nil for dictation's.
    public static func current(_ picked: STTProviderType?) -> CallEngine {
        CallEngine(.current(provider: picked), modelInstalled: { isLocalModelInstalled($0) })
    }

    public var id: STTProviderType { settings.provider }
    private var model: STTModelDescriptor { settings.batchDescriptor }
    public var modelID: String { model.id }

    // MARK: Who may hear a call

    /// Whom the engine's requests go to: a vendor, this Mac, or the user's server at its address.
    /// Written into the call's journal as it begins.
    var party: String { id == .server ? "server \(settings.serverEndpoint?.base.absoluteString ?? "")" : id.rawValue }

    /// A `party` by name, for a call that waits for it; nil for this Mac. One that a later version
    /// wrote is named as it is.
    static func name(of party: String) -> String? {
        if party.hasPrefix("server ") { return localized("your server") }
        return party == STTProviderType.local.rawValue ? nil : STTProviderType(rawValue: party)?.vendor.displayName ?? party
    }

    /// Who may transcribe a call found at launch, which began with `party`: the same one, if it can
    /// be used still and whatever is picked now, or else a model on this Mac, which sends nothing
    /// anywhere. Never anyone else, and nobody for a call that began without a transcript: its user
    /// was told then whom it goes to, and nobody asks them again. `engine` gives each as it is now.
    static func heir(of party: String?, _ engine: (STTProviderType) -> CallEngine) -> CallEngine? {
        guard let party else { return nil }
        return (STTProviderType.allCases.map(engine).filter { $0.party == party } + [engine(.local)]).first { $0.lack == nil }
    }

    /// What hears such a call; nil when nobody may, or can.
    public static func hearing(again party: String?) -> CallHearing? {
        heir(of: party) { .current($0) }.flatMap { try? $0.hearing.get() }
    }

    // MARK: What there is to pick from

    /// What Settings shows: the engine dictation has, the one calls have with `picked`, and those to
    /// pick from. The settings are read once for all three.
    public static func choices(_ picked: STTProviderType?) -> (dictations: CallEngine, calls: CallEngine, offered: [CallEngine]) {
        let settings = RecordingConfiguration.current(), isInstalled = { isLocalModelInstalled($0) }
        var calls = settings
        calls.provider = picked ?? settings.provider
        return (CallEngine(settings, modelInstalled: isInstalled), CallEngine(calls, modelInstalled: isInstalled),
                offered(picked, from: settings, modelInstalled: isInstalled))
    }

    /// All that take a file and are ready, this Mac's first, and the one `picked` whatever it lacks,
    /// so that the picker is never blank. On this Mac that is the one model picked in Settings ›
    /// Models, since a second would be loaded anew at every turn.
    static func offered(_ picked: STTProviderType?, from settings: RecordingConfiguration, modelInstalled: (String) -> Bool) -> [CallEngine] {
        ([.local] + STTProviderType.allCases.filter { $0 != .local }).map { engine in
            var settings = settings
            settings.provider = engine
            return CallEngine(settings, modelInstalled: modelInstalled)
        }.filter { $0.lack == nil || $0.id == picked }
    }

    // MARK: Hearing with it

    /// What hears a call with it. `detector` is waited for, so a call may begin before it has loaded,
    /// and `key` gives a provider's key as it is stored at that moment, as `server` does the address
    /// of the user's server.
    func hearing(detector: @escaping @Sendable () async -> (any VoiceActivityDetector)?,
                 key: @escaping @Sendable (Provider) -> String,
                 server: (@Sendable () -> ServerEndpoint?)? = nil) -> Result<CallHearing, Lack> {
        if let lack { return .failure(lack) }
        let transcriber: any BatchTranscriber = id == .local ? makeBatchTranscriber(configuration: settings, forCall: true)
            : CallUpload(settings: settings, key: key, server: server ?? { [settings] in settings.serverEndpoint })
        return .success(CallHearing(
            detector: detector, party: party, sent: sentShort, transcriber: transcriber,
            // One stated language is the engine's to hear, as a dictation's is; with several, or none, it detects.
            language: settings.cloudLanguage,
            // A model on this Mac is billed by nobody, and Usage says how long it worked all the same.
            meter: transcriber.meter ?? UsageMeter(vendor: model.vendor, model: model.id),
            corrected: { [settings] in settings.finished($0) }))
    }

    /// The same with the app's own detector and keys.
    public var hearing: Result<CallHearing, Lack> {
        hearing(detector: VoiceActivity.loaded, key: { provider in
            (provider == .server ? SettingsKeys.serverSpeechAPIKey : provider.descriptor.apiKey?.settingsKey).map(APIKeyStore.shared.value) ?? ""
        }, server: { ServerEndpoint(address: UserDefaults.standard.string(forKey: SettingsKeys.serverSpeechAddress) ?? "") })
    }

    // MARK: Words

    /// "Scribe v2 · ElevenLabs", "Parakeet v3 · this Mac".
    public var name: String {
        let name = plainModelName(model.displayName)
        return switch id {
        // Its own, and not that of the model its uploads go to.
        case .apple: settings.model.displayName
        case .local: localized("\(name) · this Mac")
        default: "\(name) · \(model.vendor.displayName)"
        }
    }

    /// What an hour of a call costs at the list price with someone speaking on each of its two
    /// tracks all the time; nil where no price is known. Only speech is sent, so this is the most,
    /// but for a vendor that bills a short request as a longer one (`minimumBilledSeconds`).
    var hourCost: Double? {
        model.price.listed.map { $0.cost(seconds: Double(CallTrack.allCases.count) * 3_600, keyterms: settings.batchVocabulary.count) }
    }

    /// The same two things in one line, for where a call is about to begin: which engine, and what it
    /// is sent.
    public var line: String { localized("Speech engine: \(name).") + " " + sent }

    /// What the strip says as a call begins, whoever started it and from where; nil for a model on
    /// this Mac, which sends nothing.
    public var sentShort: String? {
        switch id {
        case .local: nil
        case .server: localized("Speech from your microphone and from everything this Mac plays is sent to your server.")
        default: localized("Speech from your microphone and from everything this Mac plays is sent to \(model.vendor.displayName).")
        }
    }

    /// What of a call leaves this Mac, and to whom; without a transcript nothing does.
    public var sent: String {
        guard let lack else {
            let sendsWords = !settings.vocabulary.isEmpty, vendor = model.vendor.displayName
            return switch id {
            case .local: localized("Stays on this Mac.")
            case .server where sendsWords:
                localized("While you take notes, speech from your microphone and from everything this Mac plays, a video or another tab included, is sent to the address you entered and nowhere else, a line at a time, with your Dictionary's words.")
            case .server:
                localized("While you take notes, speech from your microphone and from everything this Mac plays, a video or another tab included, is sent to the address you entered and nowhere else, a line at a time.")
            case _ where sendsWords:
                localized("While you take notes, speech from your microphone and from everything this Mac plays, a video or another tab included, is sent to \(vendor), a line at a time, with your Dictionary's words where the model takes them.")
            default:
                localized("While you take notes, speech from your microphone and from everything this Mac plays, a video or another tab included, is sent to \(vendor), a line at a time.")
            }
        }
        return localized("Calls are recorded without a transcript, so nothing is sent.") + " " + lack.reason
    }

    /// What Settings › Notetaker says under the engine: what leaves the Mac, and what it costs.
    public var detail: String {
        if let lack {
            // This is the page the reason sends to.
            let reason = lack == .appleRecognizer
                ? localized("Apple's recognizer can't transcribe calls. Pick another engine here, or set one up in Settings › Models.") : lack.reason
            return localized("Calls are recorded without a transcript.") + " " + reason
        }
        if id == .local {
            return localized("Stays on this Mac and costs nothing. Calls use the model picked in Settings › Models, since only one is kept loaded at a time.")
        }
        return [sent, cost].compactMap { $0 }.joined(separator: " ")
    }

    private var cost: String? {
        guard let hour = hourCost.map(HomeFormat.money) else { return nil }
        guard let least = model.vendor.descriptor.speechUpload?.minimumBilledSeconds else {
            return localized("An hour costs at most about \(hour), with someone speaking on both sides all the time. Silence isn't sent.")
        }
        return localized("An hour costs about \(hour) with someone speaking on both sides all the time. Silence isn't sent, but \(model.vendor.displayName) bills a line shorter than \(Int(least)) seconds as \(Int(least)), so many short ones cost more.")
    }
}

/// An engine's requests for one call, each with the key as it is stored at that moment: one that was
/// removed in the middle of the call is not used again, and one that was replaced is. The key of the
/// user's server is stored with its address: once that is another, the key is another server's, and
/// the call goes on with the one it began with.
struct CallUpload: BatchTranscriber {
    let settings: RecordingConfiguration
    let key: @Sendable (Provider) -> String
    let server: @Sendable () -> ServerEndpoint?

    var meter: UsageMeter? { makeBatchTranscriber(configuration: settings, forCall: true).meter }

    /// Who makes the next request; throws when there is no key for it any more.
    func current() throws -> any BatchTranscriber {
        var settings = settings
        let vendor = settings.batchDescriptor.vendor
        if vendor != .server || server() == settings.serverEndpoint { settings.apiKeys[vendor] = key(vendor) }
        if let lack = settings.batchLacks(modelInstalled: { _ in true }) { throw CallEngine.Lack.batch(lack) }
        return makeBatchTranscriber(configuration: settings, forCall: true)
    }

    func transcribe(audioFileURL: URL, language: String?) async throws -> String {
        try await transcribeMetered(audioFileURL: audioFileURL, language: language).text
    }

    func transcribeMetered(audioFileURL: URL, language: String?) async throws -> Transcription {
        // On the main actor, where Settings and setup store a server's address and its key in one go: read
        // anywhere else, the two could be of two servers.
        let transcriber = try await MainActor.run { try current() }
        return try await transcriber.transcribeMetered(audioFileURL: audioFileURL, language: language)
    }
}

extension CallEngine.Lack {
    /// Why, and where to change it.
    public var reason: String {
        switch self {
        case .appleRecognizer: localized("Apple's recognizer can't transcribe calls. Pick another engine in Settings › Notetaker, or set one up in Settings › Models.")
        case .batch(.address): localized("Your server has no address yet. Set it in Settings › Models.")
        case .batch(.model(.local)): localized("No model is chosen for this Mac. Choose one in Settings › Models.")
        case .batch(.model(let vendor)): localized("No model is chosen for \(vendor.displayName). Choose one in Settings › Models.")
        case .batch(.download(let model)): localized("\(model) isn't on this Mac. Download it in Settings › Models.")
        case .batch(.key(let vendor)): localized("\(vendor.displayName) needs an API key. Add it in Settings › API Keys.")
        }
    }
}
