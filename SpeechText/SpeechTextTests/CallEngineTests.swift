// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import os
import XCTest
@testable import SpeechTextCore

/// Settings as a dictation would read them, built by hand.
func settings(_ provider: STTProviderType, languages: [String] = [], keys: [Provider: String] = [.groq: "gk", .elevenLabs: "ek", .openAI: "ok"],
                      models: [Provider: String] = [:], words: [String] = []) -> RecordingConfiguration {
    RecordingConfiguration(provider: provider, locale: languages.first ?? "en-US", languages: languages, localeIsAutomatic: languages.count != 1,
                           apiKeys: keys, models: models, vocabulary: words)
}

// MARK: - What transcribes a call (CallEngine.swift)

final class CallEngineTests: XCTestCase {

    private func engine(_ settings: RecordingConfiguration, installed: Bool = true) -> CallEngine {
        CallEngine(settings, modelInstalled: { _ in installed })
    }

    private func hearing(_ engine: CallEngine, key: @escaping @Sendable (Provider) -> String = { _ in "now" }) throws -> CallHearing {
        try engine.hearing(detector: { nil }, key: key).get()
    }

    /// The engine dictation uses, through the model its recordings are uploaded to: a stream's is
    /// its vendor's, as a dictation's fallback has it.
    func testTheEngineIsDictationsThroughItsUploadModel() throws {
        let cases: [(RecordingConfiguration, vendor: Provider, model: String)] = [
            (settings(.groq), .groq, "whisper-large-v3-turbo"),
            (settings(.groq, models: [.groq: "whisper-large-v3"]), .groq, "whisper-large-v3"),
            (settings(.elevenlabs, models: [.elevenLabs: elevenLabsRealtimeModel]), .elevenLabs, "scribe_v2"),
            (settings(.elevenlabs, models: [.elevenLabs: "scribe_v3"]), .elevenLabs, "scribe_v3"),
            (settings(.openai, models: [.openAI: openAIRealtimeSTTModel]), .openAI, "gpt-transcribe"),
        ]
        for (settings, vendor, model) in cases {
            let engine = engine(settings), hearing = try hearing(engine)
            XCTAssertNil(engine.lack)
            XCTAssertEqual(engine.modelID, model)
            XCTAssertEqual(hearing.meter?.vendor, vendor)
            XCTAssertEqual(hearing.meter?.model, model)
            XCTAssertEqual(hearing.meter, try (hearing.transcriber as? CallUpload)?.current().meter, "billed as the request itself is")
        }
    }

    /// A model on this Mac is the one dictation has, takes its turn behind a dictation, and has its
    /// requests counted though nobody bills them.
    func testAModelOnThisMac() throws {
        let local = engine(settings(.local, models: [.local: "parakeet-ultra"])), hearing = try hearing(local)
        XCTAssertEqual(local.modelID, "parakeet-ultra")
        let transcriber = try XCTUnwrap(hearing.transcriber as? TakingTurns)
        XCTAssertTrue(transcriber.isCall)
        XCTAssertEqual((transcriber.transcriber as? UnavailableLocalTranscriber)?.modelID, "parakeet-ultra")
        XCTAssertEqual(hearing.meter, UsageMeter(vendor: .local, model: "parakeet-ultra"))
        func dictation(_ model: String) throws -> TakingTurns {
            try XCTUnwrap(makeBatchTranscriber(configuration: settings(.local, models: [.local: model])) as? TakingTurns)
        }
        XCTAssertFalse(try dictation("parakeet-ultra").isCall)
        XCTAssertTrue(try dictation(parakeetV3ModelID).turns === transcriber.turns, "every model of an engine waits in one queue")
        let whisper = try XCTUnwrap(localSTTModels.first { $0.engine == .whisperKit })
        XCTAssertFalse(try dictation(whisper.id).turns === transcriber.turns, "and the other engine has its own")
    }

    /// A key is asked for at each request: one replaced is used, and with one removed nothing is sent.
    func testTheKeyIsTheOneStoredNow() async throws {
        let key = OSAllocatedUnfairLock(initialState: "first")
        for provider in [STTProviderType.groq, .elevenlabs] {
            key.withLock { $0 = "first" }
            let upload = try XCTUnwrap(hearing(engine(settings(provider)), key: { _ in key.withLock { $0 } }).transcriber as? CallUpload)
            func current() throws -> String? {
                let transcriber = try upload.current()
                return (transcriber as? OpenAICompatibleTranscriber)?.apiKey ?? (transcriber as? ElevenLabsTranscriber)?.apiKey
            }
            XCTAssertEqual(try current(), "first")
            key.withLock { $0 = "second" }
            XCTAssertEqual(try current(), "second")
            key.withLock { $0 = "" }
            do {
                // Nothing is asked of the network: the file is not even there.
                _ = try await upload.transcribe(audioFileURL: URL(fileURLWithPath: "/none"), language: nil)
                XCTFail("sent without a key")
            } catch { XCTAssertEqual(error as? CallEngine.Lack, .batch(.key(provider.vendor))) }
        }
        // A server may ask for none.
        var server = settings(.server, models: [.server: "whisper"])
        server.serverEndpoint = ServerEndpoint(address: "http://localhost:8080")
        XCTAssertNoThrow(try (hearing(engine(server), key: { _ in "" }).transcriber as? CallUpload)?.current())
    }

    /// A key stored for another server is never sent to the one the call began with, which goes on with
    /// its own; a new key for the same server is used.
    func testAnotherServersKeyStaysWithIt() async throws {
        var one = settings(.server, keys: [.server: "first"], models: [.server: "whisper"])
        one.serverEndpoint = ServerEndpoint(address: "http://one:8080/v1")
        let stored = OSAllocatedUnfairLock(initialState: (address: "http://one:8080/v1", key: "first"))
        let hearing = try engine(one).hearing(detector: { nil }, key: { _ in stored.withLock { $0.key } },
                                              server: { ServerEndpoint(address: stored.withLock { $0.address }) }).get()
        let upload = try XCTUnwrap(hearing.transcriber as? CallUpload)
        func current() throws -> ServerTranscriber { try XCTUnwrap(upload.current() as? ServerTranscriber) }
        for (address, key, sent) in [("http://one:8080/v1", "first", "first"), ("http://one:8080/v1", "second", "second"),
                                     ("http://two:8080/v1", "another", "first"), ("", "", "first")] {
            stored.withLock { $0 = (address, key) }
            XCTAssertEqual(try current().apiKey, sent, address)
            XCTAssertEqual(try current().endpoint, one.serverEndpoint, address)
        }

        // For a request both are read where Settings stores them, so never one of them in between.
        let read = OSAllocatedUnfairLock(initialState: [Bool]())
        let watched = try engine(one).hearing(detector: { nil }, key: { _ in read.withLock { $0.append(Thread.isMainThread) }; return "first" },
                                              server: { read.withLock { $0.append(Thread.isMainThread) }; return ServerEndpoint(address: "http://one:8080/v1") }).get()
        await Task.detached { _ = try? await watched.transcriber.transcribe(audioFileURL: URL(fileURLWithPath: "/none"), language: nil) }.value
        XCTAssertEqual(read.withLock { $0 }, [true, true])
    }

    /// Who may transcribe a call found at launch, by whom it began with and who can now. Whoever is
    /// picked by then is no part of it.
    func testWhoMayHearACallAgain() {
        func address(_ address: String?) -> RecordingConfiguration {
            var server = settings(.server, models: [.server: "whisper"])
            server.serverEndpoint = address.flatMap(ServerEndpoint.init)
            return server
        }
        let one = "http://one:8080/v1", two = "http://two:8080/v1"
        let cases: [(began: String?, keys: [Provider], server: String?, local: Bool, heir: String?)] = [
            // A call that began without a transcript, or in a journal that does not say, stays without one.
            (nil, [.groq, .elevenLabs, .openAI], one, true, nil),
            // The same vendor, though a model on this Mac is there too.
            ("groq", [.groq, .elevenLabs], nil, true, "groq"),
            ("elevenlabs", [.elevenLabs], nil, false, "elevenlabs"),
            // Its key is gone: this Mac, and no other vendor.
            ("groq", [.elevenLabs, .openAI], one, true, "local"),
            ("groq", [.elevenLabs, .openAI], one, false, nil),
            // A call that stayed on this Mac goes on staying there.
            ("local", [.groq, .elevenLabs, .openAI], one, true, "local"),
            ("local", [.groq, .elevenLabs, .openAI], one, false, nil),
            // The user's server is the one at the address it had.
            ("server \(one)", [.groq], one, true, "server \(one)"),
            ("server \(one)", [.groq], two, true, "local"),
            ("server \(one)", [.groq], two, false, nil),
            ("server \(one)", [], nil, false, nil),
            // Nothing this version knows, and Apple's recognizer, which no call begins with.
            ("gemini", [.groq], one, false, nil),
            ("apple", [.groq], one, false, nil),
        ]
        for (index, test) in cases.enumerated() {
            let heir = CallEngine.heir(of: test.began) { provider in
                var now = provider == .server ? address(test.server) : settings(provider)
                now.apiKeys = Dictionary(uniqueKeysWithValues: test.keys.map { ($0, "key") })
                return CallEngine(now, modelInstalled: { _ in test.local })
            }
            XCTAssertEqual(heir?.party, test.heir, "case \(index)")
        }
        // What a call's journal is given is what it is found by.
        for engine in [engine(settings(.groq)), engine(settings(.local)), engine(address(one))] {
            XCTAssertEqual(try hearing(engine).party, engine.party)
        }
    }

    /// The Dictionary and the rules a dictation's final text has, and the one language stated.
    func testACallHasADictationsRules() throws {
        var configuration = settings(.elevenlabs, languages: ["uk"], words: ["Kyiv"])
        configuration.dictionary = [VocabularyEntry(term: "Kyiv", misheard: ["Kiev"])]
        configuration.dashStyle = .hyphen
        let call = try hearing(engine(configuration))
        XCTAssertEqual(call.corrected("um, Kiev — yes"), configuration.finished("um, Kiev — yes"))
        XCTAssertTrue(call.corrected("um, Kiev — yes").contains("Kyiv - yes"))
        XCTAssertEqual(call.language, configuration.cloudLanguage)
        XCTAssertEqual(call.language, "uk")
        XCTAssertEqual((try (call.transcriber as? CallUpload)?.current() as? ElevenLabsTranscriber)?.keyterms, ["Kyiv"])
        for languages in [[], ["uk", "es"]] { XCTAssertNil(try hearing(engine(settings(.elevenlabs, languages: languages))).language) }
    }

    /// With nothing to transcribe with there is a reason and no engine: never another one, and
    /// never Groq for Apple's recognizer, where a dictation's retry goes.
    func testWhatACallCanLack() {
        XCTAssertEqual(engine(settings(.apple)).lack, .appleRecognizer)
        XCTAssertEqual(engine(settings(.apple, keys: [:])).lack, .appleRecognizer)
        XCTAssertEqual(engine(settings(.groq, keys: [.elevenLabs: "ek"])).lack, .batch(.key(.groq)))
        XCTAssertEqual(engine(settings(.local), installed: false).lack, .batch(.download("Parakeet v3")))
        XCTAssertEqual(engine(settings(.openai, models: [.openAI: clearedModelChoice])).lack, .batch(.model(.openAI)))
        XCTAssertEqual(engine(settings(.server)).lack, .batch(.address))
        var server = settings(.server, models: [.server: "whisper"])
        server.serverEndpoint = ServerEndpoint(address: "http://localhost:8080")
        XCTAssertNil(engine(server).lack)
        for lacking in [settings(.apple), settings(.groq, keys: [:])] {
            guard case .failure = engine(lacking).hearing(detector: { nil }, key: { _ in "key" }) else { return XCTFail("a call was given \(lacking.batchProvider)") }
        }
    }

    /// What can be picked is ready to use, and one that was picked stays in the list whatever became
    /// of it. Apple's recognizer is not in it.
    func testWhatIsOffered() {
        func offered(_ picked: STTProviderType?, _ settings: RecordingConfiguration, installed: Bool = true) -> [STTProviderType] {
            CallEngine.offered(picked, from: settings, modelInstalled: { _ in installed }).map(\.id)
        }
        XCTAssertEqual(offered(nil, settings(.apple)), [.local, .groq, .elevenlabs, .openai])
        XCTAssertEqual(offered(nil, settings(.apple, keys: [.groq: "gk"]), installed: false), [.groq])
        XCTAssertEqual(offered(.openai, settings(.apple, keys: [.groq: "gk"]), installed: false), [.groq, .openai])
        XCTAssertEqual(offered(nil, settings(.apple, keys: [:]), installed: false), [])
        // One model on this Mac, and the one a dictation there runs on.
        let local = CallEngine.offered(nil, from: settings(.groq, models: [.local: "parakeet-redux"]), modelInstalled: { $0 == "parakeet-redux" })
        XCTAssertEqual(local.first?.modelID, "parakeet-redux")
    }

    func testThePickedEngineIsRead() {
        func engine(_ stored: String?) -> STTProviderType? { NotetakerSettings { [SettingsKeys.callEngine: stored][$0] ?? nil }.engine }
        XCTAssertEqual([engine(nil), engine(""), engine("apple"), engine("gemini")], [nil, nil, nil, nil])
        XCTAssertEqual([engine("local"), engine("elevenlabs")], [.local, .elevenlabs])
    }

    /// Two tracks at the list price, with the Dictionary's surcharge where the words are sent.
    func testWhatAnHourCosts() {
        func cost(_ settings: RecordingConfiguration) -> Double? { engine(settings).hourCost }
        XCTAssertEqual(cost(settings(.elevenlabs))!, 0.40, accuracy: 0.000_1)
        XCTAssertEqual(cost(settings(.elevenlabs, words: ["Kyiv"]))!, 0.50, accuracy: 0.000_1)
        XCTAssertEqual(cost(settings(.elevenlabs, models: [.elevenLabs: elevenLabsRealtimeModel]))!, 0.40, accuracy: 0.000_1, "the upload model's, not the stream's")
        XCTAssertEqual(cost(settings(.groq, words: ["Kyiv"]))!, 0.08, accuracy: 0.000_1)
        XCTAssertEqual(cost(settings(.openai))!, 0.54, accuracy: 0.000_1)
        XCTAssertNil(cost(settings(.local)))
        XCTAssertNil(cost(settings(.server)))
    }

    // MARK: Words

    func testWhatSettingsSays() {
        let sent = "While you take notes, speech from your microphone and from everything this Mac plays, a video or another tab included, is sent to "
        XCTAssertEqual(engine(settings(.elevenlabs, words: ["Kyiv"])).detail, sent + """
            ElevenLabs, a line at a time, with your Dictionary's words where the model takes them. \
            An hour costs at most about $0.50, with someone speaking on both sides all the time. Silence isn't sent.
            """)
        // No "at most" for a vendor that bills a short line as a longer one.
        XCTAssertEqual(engine(settings(.groq)).detail, sent + """
            Groq, a line at a time. An hour costs about $0.08 with someone speaking on both sides all the time. \
            Silence isn't sent, but Groq bills a line shorter than 10 seconds as 10, so many short ones cost more.
            """)
        XCTAssertEqual(engine(settings(.local)).detail,
                       "Stays on this Mac and costs nothing. Calls use the model picked in Settings › Models, since only one is kept loaded at a time.")
        XCTAssertEqual(engine(settings(.apple)).detail, """
            Calls are recorded without a transcript. Apple's recognizer can't transcribe calls. Pick another engine here, \
            or set one up in Settings › Models.
            """)
        XCTAssertEqual(engine(settings(.groq, keys: [:])).detail,
                       "Calls are recorded without a transcript. Groq needs an API key. Add it in Settings › API Keys.")
        var server = settings(.server, models: [.server: "whisper"])
        server.serverEndpoint = ServerEndpoint(address: "http://localhost:8080")
        XCTAssertEqual(engine(server).detail, sent + "the address you entered and nowhere else, a line at a time.")
    }

    /// The line in Privacy & Data: whom a call goes to, and that nothing does where nothing can.
    func testWhatPrivacySays() {
        XCTAssertEqual(engine(settings(.local)).sent, "Stays on this Mac.")
        XCTAssertTrue(engine(settings(.openai)).sent.contains("sent to OpenAI"))
        for lacking in [settings(.apple), settings(.groq, keys: [:]), settings(.server)] {
            XCTAssertTrue(engine(lacking).sent.hasPrefix("Calls are recorded without a transcript, so nothing is sent. "))
        }
    }

    /// Before a call and as it begins: whichever engine it is, by name, and nobody else's.
    func testWhatIsSaidAsACallBegins() throws {
        XCTAssertEqual(engine(settings(.local)).line, "Speech engine: Parakeet v3 · this Mac. Stays on this Mac.")
        XCTAssertEqual(engine(settings(.groq)).line, "Speech engine: \(engine(settings(.groq)).name). \(engine(settings(.groq)).sent)")
        XCTAssertTrue(engine(settings(.apple)).line.hasPrefix("Speech engine: Apple on-device. Calls are recorded without a transcript, so nothing is sent. "))
        var server = settings(.server, models: [.server: "whisper"])
        server.serverEndpoint = ServerEndpoint(address: "http://localhost:8080")
        let sent = "Speech from your microphone and from everything this Mac plays is sent to "
        for (settings, whom) in [(settings(.groq), "Groq."), (settings(.elevenlabs), "ElevenLabs."), (settings(.openai), "OpenAI."), (server, "your server."), (settings(.local), nil)] {
            XCTAssertEqual(try engine(settings).hearing(detector: { nil }, key: { _ in "key" }).get().sent, whom.map { sent + $0 })
        }
        XCTAssertEqual(["groq", "elevenlabs", "local", "server http://one:8080", "gemini"].map(CallEngine.name), ["Groq", "ElevenLabs", nil, "your server", "gemini"])
        // Nobody reads that a call waits for this Mac "or a model on this Mac".
        XCTAssertFalse(CallWait.engine(nil).detail.contains(", or a model on this Mac"))
        XCTAssertTrue(CallWait.engine("Groq").detail.contains("Groq"))
    }

    func testEveryReasonSaysWhereToChangeIt() {
        let lacks: [CallEngine.Lack] = [.appleRecognizer, .batch(.address), .batch(.model(.local)), .batch(.model(.groq)),
                                        .batch(.download("Parakeet v3")), .batch(.key(.elevenLabs))]
        for lack in lacks { XCTAssertTrue(lack.reason.contains("Settings › "), lack.reason) }
        XCTAssertEqual(Set(lacks.map(\.reason)).count, lacks.count)
        XCTAssertEqual(CallEngine.Lack.batch(.key(.elevenLabs)).reason, "ElevenLabs needs an API key. Add it in Settings › API Keys.")
    }

    func testNames() {
        XCTAssertEqual(engine(settings(.elevenlabs, models: [.elevenLabs: elevenLabsRealtimeModel])).name, "Scribe v2 · ElevenLabs")
        XCTAssertEqual(engine(settings(.local)).name, "Parakeet v3 · this Mac")
        XCTAssertEqual(engine(settings(.apple)).name, "Apple on-device")
    }
}

// MARK: - The calls' ledger (CallLedger.swift)

final class CallLedgerTests: XCTestCase {

    private var root: URL!
    override func setUp() { root = FileManager.default.temporaryDirectory.appendingPathComponent("CallLedgerTests-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private let began = Date(timeIntervalSince1970: 1_797_500_000)
    private let groq = UsageMeter(vendor: .groq, model: "whisper-large-v3-turbo", minimumBilledSeconds: 10)
    private let scribe = UsageMeter(vendor: .elevenLabs, model: "scribe_v2", keyterms: 3)

    private func event(_ meter: UsageMeter, _ seconds: Double, billed: Double? = nil, succeeded: Bool = true) -> UsageEvent {
        meter.event(.upload, audioSeconds: seconds, billing: billed.map { SpeechBilling(seconds: $0) }, succeeded: succeeded, latency: 1, date: began)
    }

    /// Requests summed by model, with what their vendors bill, priced as the same requests of a dictation are.
    func testSums() throws {
        let ledger = CallLedger(root), one = UUID(), two = UUID()
        let groqs = [event(groq, 4), event(groq, 12), event(groq, 5, succeeded: false)], scribes = [event(scribe, 6, billed: 6.5), event(scribe, 8)]
        for event in groqs + scribes { ledger.add(event, to: one) }
        ledger.recorded(one, began: began.addingTimeInterval(-60), seconds: 3_600)
        ledger.recorded(two, began: began, seconds: 120)
        let calls = ledger.calls(kept: .forever)
        XCTAssertEqual(calls.map(\.id), [one, two], "in the order they began")
        XCTAssertEqual(calls.map(\.seconds), [3_600, 120])
        XCTAssertEqual(calls[0].date, began.addingTimeInterval(-60), "the call's start, not its first request's")
        let sums = calls[0].requests
        XCTAssertEqual(sums.map(\.count), [3, 2])
        XCTAssertEqual(sums.map(\.failed), [1, 0])
        XCTAssertEqual(sums.map(\.sent), [21, 14])
        XCTAssertEqual(sums.map(\.billed), [22, 6.5])
        XCTAssertEqual(sums.map(\.billedCount), [2, 1])
        for (sum, events) in zip(sums, [groqs, scribes]) {
            let record = TranscriptionRecord.ledger(events)
            XCTAssertEqual(try XCTUnwrap(sum.cost), RecordCost(record).speech, accuracy: 0.000_000_1)
        }
        XCTAssertTrue(calls[1].requests.isEmpty)
    }

    /// Another ledger over the same files goes on where the first left off, and a file that cannot
    /// be read costs its own call only.
    func testTheFiles() throws {
        let id = UUID(), other = UUID()
        CallLedger(root).add(event(groq, 4), to: id)
        CallLedger(root).add(event(groq, 4), to: id)
        CallLedger(root).recorded(other, began: began, seconds: 5)
        var counts = CallLedger(root).calls(kept: .forever).map(\.seconds)
        XCTAssertEqual(counts.sorted(), [0, 5])
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        XCTAssertEqual(files, [id, other].map { "\($0.uuidString.lowercased()).json" }.sorted())
        try Data("{".utf8).write(to: root.appendingPathComponent("\(other.uuidString.lowercased()).json"))
        let left = CallLedger(root).calls(kept: .forever)
        XCTAssertEqual(left.map(\.id), [id])
        XCTAssertEqual(left[0].requests.map(\.count), [2])
        counts = CallLedger(root.appendingPathComponent("none")).calls(kept: .forever).map(\.seconds)
        XCTAssertEqual(counts, [])
    }

    /// The calls' amounts are kept as long as History keeps its dictations: what its setting lets go of
    /// is deleted as the ledger is read, *This session only* at the quit too, and *Clear History* takes
    /// everything, with what cannot be read.
    func testTheyAreKeptAsLongAsHistory() throws {
        let now = began.addingTimeInterval(40 * 86_400), started = now.addingTimeInterval(-3_600)
        func files() throws -> Int { try FileManager.default.contentsOfDirectory(atPath: root.path).count }
        func ledger() -> CallLedger {
            try? FileManager.default.removeItem(at: root)
            let ledger = CallLedger(root, sessionStart: started)
            for daysAgo in [0, 3, 20, 40] { ledger.recorded(UUID(), began: now.addingTimeInterval(-Double(daysAgo) * 86_400 - 60), seconds: 60) }
            return ledger
        }
        for (retention, left) in [(HistoryRetention.forever, 4), (.days30, 3), (.days7, 2), (.session, 1)] {
            let ledger = ledger()
            XCTAssertEqual(ledger.calls(kept: retention, now: now).count, left, "\(retention)")
            XCTAssertEqual(try files(), left, "\(retention): what is not kept is not left behind")
        }
        // A request that was on its way as they were cleared brings nothing back; a later one counts.
        let emptied = ledger(), sent = Date(timeIntervalSinceNow: -1)
        emptied.clear()
        for date in [sent, Date()] {
            emptied.add(groq.event(.upload, audioSeconds: 5, billing: nil, succeeded: true, latency: 1, date: date), to: UUID())
        }
        XCTAssertEqual(try files(), 1)

        // A line that comes for a call that has gone brings it back, until it is read again.
        let late = ledger()
        _ = late.calls(kept: .session, now: now)
        late.recorded(UUID(), began: began, seconds: 60)
        XCTAssertEqual(late.calls(kept: .session, now: now).count, 1)
        XCTAssertEqual(try files(), 1)

        // Counted from its own beginning and not from the line's, where that is known.
        late.add(groq.event(.upload, audioSeconds: 5, billing: nil, succeeded: true, latency: 1, date: now), to: UUID(), began: began)
        XCTAssertEqual(try files(), 2)
        XCTAssertEqual(late.calls(kept: .days30, now: now).count, 1)

        late.quit(kept: .days30)
        XCTAssertEqual(try files(), 1)
        late.quit(kept: .session)
        XCTAssertEqual(try files(), 0)

        // One that cannot be read goes by when it was last written.
        let unread = ledger(), file = root.appendingPathComponent("unread.json")
        try Data("{".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-10 * 86_400)], ofItemAtPath: file.path)
        for (retention, isThere) in [(HistoryRetention.forever, true), (.days30, true), (.days7, false)] {
            _ = unread.calls(kept: retention, now: now)
            XCTAssertEqual(FileManager.default.fileExists(atPath: file.path), isThere, "\(retention)")
        }

        let cleared = ledger()
        try Data("{".utf8).write(to: root.appendingPathComponent("unread.json"))
        cleared.clear()
        XCTAssertEqual(try files(), 0)
    }

    /// Amounts and durations and no words: every key there is in a file, so that a new one is looked at.
    func testWhatAFileHolds() throws {
        let id = UUID()
        CallLedger(root).add(event(scribe, 4), to: id)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("\(id.uuidString.lowercased()).json"))) as? [String: Any]
        XCTAssertEqual(Set(try XCTUnwrap(object).keys), ["id", "date", "seconds", "requests"])
        let requests = try XCTUnwrap(object?["requests"] as? [[String: Any]])
        XCTAssertEqual(Set(requests[0].keys), ["vendor", "model", "count", "failed", "sent", "billed", "billedCount", "priced", "pricedWithWords",
                                               "inputTokens", "outputTokens"])
    }

    /// Usage has calls beside dictations: in the cost, the engines and the requests, and in none of
    /// the numbers about words.
    func testUsageHasBoth() {
        let calendar = Calendar(identifier: .gregorian), now = began.addingTimeInterval(3_600)
        let record = TranscriptionRecord.ledger([event(groq, 30)], text: "one two three", duration: 30, date: began)
        func call(_ events: [UsageEvent], daysAgo: Double, seconds: Double) -> CallUse {
            var use = CallUse(id: UUID(), date: began.addingTimeInterval(-daysAgo * 86_400))
            use.seconds = seconds
            for event in events { use.add(event) }
            return use
        }
        let server = UsageMeter(vendor: .server, model: "mine"), local = UsageMeter(vendor: .local, model: parakeetV3ModelID)
        let calls = [call([event(groq, 600), event(groq, 5, succeeded: false)], daysAgo: 0, seconds: 1_800),
                     call([event(local, 300), event(server, 60)], daysAgo: 2, seconds: 600),
                     call([event(groq, 600)], daysAgo: 20, seconds: 9_000)]
        func usage(_ calls: [CallUse], _ period: UsagePeriod = .week) -> UsageSummary { UsageSummary(records: [record], calls: calls, period: period, now: now, calendar: calendar) }
        let with = usage(calls), without = usage([])

        XCTAssertEqual(with.calls.count, 2, "the third is older than the week")
        XCTAssertEqual(with.calls.seconds, 2_400)
        XCTAssertEqual(with.calls.cost, 600.0 / 3_600 * 0.04, accuracy: 0.000_001)
        XCTAssertEqual(with.spent, without.spent + with.calls.cost, accuracy: 0.000_001)
        XCTAssertEqual(with.buckets.map(\.cost).reduce(0, +), with.spent, accuracy: 0.000_001)
        XCTAssertEqual([with.words, with.dictations], [without.words, without.dictations])
        XCTAssertEqual(with.savedMinutes, without.savedMinutes)
        XCTAssertEqual(with.kinds, without.kinds)
        XCTAssertEqual(with.apps, without.apps)
        XCTAssertEqual(with.buckets.map(\.words), without.buckets.map(\.words))
        XCTAssertEqual(with.unpricedModels, ["mine"])

        let engines = Dictionary(uniqueKeysWithValues: with.engines.map { ($0.provider ?? "", $0) })
        XCTAssertEqual(engines["whisper-large-v3-turbo"]?.minutes ?? 0, (30 + 605) / 60, accuracy: 0.001, "one row for both")
        XCTAssertEqual(engines["whisper-large-v3-turbo"]?.cost ?? 0, with.spent, accuracy: 0.000_001)
        XCTAssertEqual(engines[parakeetV3ModelID]?.isLocal, true)
        XCTAssertEqual(engines[parakeetV3ModelID]?.minutes, 5)
        XCTAssertNil(engines["mine"]?.cost)
        XCTAssertEqual(with.requests.map(\.model).sorted(), ["mine", "whisper-large-v3-turbo"], "a model on this Mac is asked nothing over the network")
        XCTAssertEqual(with.requests.first { $0.vendor == .groq }?.requests, 3)
        XCTAssertEqual(with.requests.first { $0.vendor == .groq }?.failed, 1)
        XCTAssertEqual(with.overhead.failedRequests, 1)

        // A call from before History's first dictation is in *All*, and in the chart.
        let all = usage(calls, .all)
        XCTAssertEqual(all.calls.count, 3)
        XCTAssertEqual(all.buckets.map(\.cost).reduce(0, +), all.spent, accuracy: 0.000_001)
        XCTAssertNil(all.chartSince)
        XCTAssertEqual(usage([]).chartSince, without.chartSince)

        // The page's kept answers follow the calls too.
        let cache = UsageSummaryCache()
        _ = cache.summary(records: [record], period: .week, typingWordsPerMinute: 40, now: now, calendar: calendar)
        XCTAssertEqual(cache.summary(records: [record], calls: calls, period: .week, typingWordsPerMinute: 40, now: now, calendar: calendar).calls.count, 2)
    }
}

private extension TranscriptionRecord {
    /// A dictation that made these requests.
    static func ledger(_ events: [UsageEvent], text: String = "said", duration: Double = 10, date: Date = Date()) -> TranscriptionRecord {
        TranscriptionRecord(id: UUID(), date: date, text: text, status: .success, errorMessage: nil, provider: "groq", locale: "en",
                            duration: duration, audioFileName: nil, refinement: nil, sttModel: "whisper-large-v3-turbo", usageEvents: events)
    }
}
