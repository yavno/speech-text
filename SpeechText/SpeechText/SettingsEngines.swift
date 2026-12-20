// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import SpeechTextCore

// Settings › Models, under the Speech to text and AI Rewrite frames: the same question setup asks —
// on this Mac, or an online service — answered with the same two cards, and under them
// the choices as rows that say what each one is. A row commits a choice only when it can
// work: a service without a key opens for its key instead of being selected, so a tap in
// Settings never leaves the next dictation failing.

/// Where a step runs: on this Mac, or at an online service.
enum EnginePlace: Hashable {
    case thisMac, online, server

    var name: String {
        switch self {
        case .thisMac: String(localized: "On this Mac")
        case .online: String(localized: "Online service")
        case .server: String(localized: "Your server")
        }
    }

    var symbol: String {
        switch self {
        case .thisMac: "laptopcomputer"
        case .online: "cloud"
        case .server: "server.rack"
        }
    }
}

/// The places at the top of both frames' choices: a column each with only its name, and the open
/// one's sentence under the row. Sentences inside the cards wrapped to different heights
/// beside each other, and three abreast left the names too little room (owner, 2026-11-08).
/// Which one is open is the page's own state; the card holding what is in use says so.
struct EnginePlaceCards: View {
    @Binding var place: EnginePlace
    let inUse: EnginePlace
    let places: [(place: EnginePlace, facts: String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                ForEach(places, id: \.place) { item in
                    EnginePlaceCard(place: item.place, note: inUse == item.place ? String(localized: "In use") : nil,
                                    isSelected: place == item.place) {
                        place = item.place
                    }
                }
            }
            Text(verbatim: places.first { $0.place == place }?.facts ?? "")
                .font(.system(size: 11.5))
                .foregroundStyle(SetupColor.label2)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
        }
        .padding(4)
    }
}

/// One place. Settings has the width to set the glyph beside the name; setup's column of
/// three (`SetupPlaceCards`) sets it above.
struct EnginePlaceCard: View {
    let place: EnginePlace
    /// One word in the accent under the name: "In use", "Ready".
    let note: String?
    let isSelected: Bool
    var stacked = false
    let action: () -> Void
    @Environment(\.setupTint) private var tint
    @State private var hovering = false

    private var glyph: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(isSelected
                  ? AnyShapeStyle(LinearGradient(colors: tint.glyph, startPoint: .topLeading, endPoint: .bottomTrailing))
                  : AnyShapeStyle(SetupColor.panel))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isSelected ? .clear : SetupColor.panelBorder, lineWidth: 0.5))
            .frame(width: 34, height: 34)
            .overlay {
                Image(systemName: place.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isSelected ? tint.glyphInk : SetupColor.label2)
            }
    }

    @ViewBuilder private var noteLine: some View {
        if let note {
            Text(verbatim: note).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(tint.accent)
        }
    }

    var body: some View {
        Button(action: action) {
            Group {
                if stacked {
                    VStack(spacing: 5) {
                        glyph
                        // Two lines, centred: a translated name is often longer than the column.
                        Text(verbatim: place.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(SetupColor.label)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        noteLine
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 10)
                } else {
                    HStack(spacing: 10) {
                        glyph
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: place.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(SetupColor.label)
                                .lineLimit(1)
                            noteLine
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                }
            }
            .background(RoundedRectangle(cornerRadius: 16).fill(SetupColor.control))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(isSelected ? tint.accent : hovering ? tint.accent.opacity(0.4) : SetupColor.panelBorder,
                                  lineWidth: isSelected ? 1.5 : 1)
            }
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 20).fill(tint.glow.opacity(0.32)).padding(-4)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A choice under its service's row — a model, or the key — indented to the row's text.
private struct NestedUnderRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) { content }
            .padding(.leading, 30)
            .padding(.trailing, 10)
            .padding(.bottom, 10)
    }
}

private func hasKey(_ service: Provider) -> Bool {
    guard let key = service.descriptor.apiKey else { return true }
    return !APIKeyStore.shared.value(for: key.settingsKey).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

private func keyBinding(_ service: Provider) -> Binding<String> {
    let name = service.descriptor.apiKey?.settingsKey ?? ""
    return Binding(get: { APIKeyStore.shared.value(for: name) },
                   set: { APIKeyStore.shared.set($0, for: name) })
}

/// "Recommended for your M1 Pro, 32 GB".
func macDescription(_ caps: SystemCapabilities) -> String {
    let chip = caps.chipName.replacingOccurrences(of: "Apple ", with: "")
    return "\(chip), \(Int(caps.memoryGB.rounded())) GB"
}

// The rows' words — every line, and the language notes they carry — are ModelRowWords.swift.

/// The models a page's two badges go to, worked out once a render and handed to each row.
private struct LocalPicks {
    let recommended: String?
    let bestQuality: String?
}

/// A row's "No Spanish" badge, in the warning kind, while the model lacks one of the user's
/// languages — on every row, not only the selected one, since tapping a local row
/// starts a download. Apple's answer is asked of macOS.
@MainActor
func languageBadge(_ coverage: LanguageCoverage, spoken: [String]) -> SetupBadge? {
    missingLanguageBadgeText(spoken: spoken, coverage: coverage, onDevice: AppleOnDeviceLanguages.supports)
        .map { SetupBadge(text: $0, kind: .warn) }
}

// MARK: - Speech to text

struct SpeechEngineSettings: View {
    @AppStorage(SettingsKeys.sttProvider) private var sttProvider = STTProviderType.apple.rawValue
    @AppStorage(SettingsKeys.localSTTModel) private var localModelID = Provider.local.defaultSpeechModel
    // Each service's stored model, observed so the rows follow a pick.
    @AppStorage(SettingsKeys.groqModel) private var groqModel = Provider.groq.defaultSpeechModel
    @AppStorage(SettingsKeys.elevenLabsModel) private var elevenLabsModel = Provider.elevenLabs.defaultSpeechModel
    @AppStorage(SettingsKeys.openAISTTModel) private var openAIModel = Provider.openAI.defaultSpeechModel

    @State private var place: EnginePlace
    /// A service opened for its key without being selected.
    @State private var opened: Provider?
    @State private var store = LocalModelStore.shared
    @State private var capabilities = SystemCapabilities.current()
    /// A model being downloaded to be used: the engine switches to it once it is usable,
    /// never before — a dictation meanwhile would fail.
    @State private var waitingFor: String?
    /// The model in use, about to be removed — asked first.
    @State private var removing: LocalSTTModel?
    @State private var showHeavyModels = false

    init() {
        let stored = STTProviderType(rawValue: UserDefaults.standard.string(forKey: SettingsKeys.sttProvider) ?? "") ?? .apple
        _place = State(initialValue: Self.place(of: stored))
    }

    private static func place(of engine: STTProviderType) -> EnginePlace {
        switch engine {
        case .apple, .local: .thisMac
        case .server: .server
        case .groq, .elevenlabs, .openai: .online
        }
    }

    private var engine: STTProviderType { STTProviderType(rawValue: sttProvider) ?? .apple }

    var body: some View {
        EnginePlaceCards(
            place: $place, inUse: Self.place(of: engine),
            places: [
                (.thisMac, capabilities.isAppleSilicon
                    ? String(localized: "Private and free. Your voice stays on your Mac, and works offline.")
                    : String(localized: "Private and free, but slow on this Mac.")),
                (.online, String(localized: "Works on any Mac. Needs internet and an account; your recording is sent to the service.")),
                (.server, String(localized: "A model you already run. Your recording goes to the address you enter.")),
            ])

        switch place {
        case .thisMac: thisMac
        case .online: online
        case .server: ServerEngineSettings(role: .speech)
        }
    }

    // MARK: On this Mac

    @AppStorage(SettingsKeys.spokenLanguages) private var spokenLanguages = ""
    private var spoken: [String] { parseSpokenLanguages(spokenLanguages) }
    private var recommended: LocalSTTModel? {
        recommendedLocalSTTModel(for: capabilities, languages: parseSpokenLanguages(spokenLanguages))
    }
    private var bestQuality: LocalSTTModel? {
        bestQualityLocalSTTModel(for: capabilities, languages: parseSpokenLanguages(spokenLanguages))
    }

    private var thisMac: some View {
        SettingsGroup(title: "Models on this Mac", trailing: AnyView(
            Text("For your \(macDescription(capabilities))")
                .font(.system(size: 11.5))
                .foregroundStyle(SetupColor.label2)), inset: 5) {
            // A model this Mac cannot hold waits behind a link, as AI Rewrite's do — unless
            // it is the one in use or on disk, which must stay in sight to be changed or removed.
            let listing = localSTTListing(for: capabilities, languages: spoken) { model in
                (engine == .local && localModelID == model.id) || store.state(for: model.id) != .notInstalled
            }
            let heavy = listing.heavy
            // Once a render, not twice a row: a download renders the page ten times a second.
            let picks = LocalPicks(recommended: recommended?.id, bestQuality: bestQuality?.id)
            Text(localSTTRecommendationReason(for: capabilities, languages: spoken))
                .font(.system(size: 11.5))
                .foregroundStyle(SetupColor.label2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            ForEach(listing.picks) { localRow($0, picks: picks) }
            SetupRow(title: String(localized: "Apple Dictation"), subtitle: String(localized: "Built in"),
                     languageBadge: languageBadge(sttModel(vendor: .apple, id: appleSpeechModelID).languages, spoken: spoken),
                     detail: appleDictationLine,
                     isSelected: engine == .apple) { sttProvider = STTProviderType.apple.rawValue }
            ForEach(listing.others + listing.lackingLanguage) { localRow($0, picks: picks) }
            if !heavy.isEmpty {
                Button(showHeavyModels ? "Hide models too heavy for this Mac"
                                       : "Show \(heavy.count) models too heavy for this Mac") {
                    withAnimation(.easeOut(duration: 0.2)) { showHeavyModels.toggle() }
                }
                .buttonStyle(SetupInlineLinkStyle())
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                if showHeavyModels { ForEach(heavy) { localRow($0, picks: picks) } }
            }
            HStack {
                Text(store.hasAnyModel
                     ? "\(HomeFormat.fileSize(store.installedBytes)) of models on this Mac"
                     : "No models downloaded yet")
                Spacer()
                if store.hasAnyModel {
                    Button("Show in Finder") {
                        let url = LocalModelStore.modelsDirectory
                        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .buttonStyle(SetupInlineLinkStyle())
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(SetupColor.label2)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .onAppear {
            store.refresh()
            capabilities = SystemCapabilities.current()
            AppleOnDeviceLanguages.refresh()
        }
        .onChange(of: waitingIsUsable) { _, usable in
            guard usable, let id = waitingFor else { return }
            waitingFor = nil
            localModelID = id
            sttProvider = STTProviderType.local.rawValue
        }
        // A model picked here is loaded now, not in front of the next dictation's paste.
        .onChange(of: localModelID) { _, id in
            if engine == .local { LocalSTT.prewarm(id) }
        }
        .onChange(of: sttProvider) { _, _ in
            if engine == .local { LocalSTT.prewarm(localModelID) }
        }
        .confirmationDialog("Remove \(removing.map(speechModelName) ?? "")?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) {
                if let model = removing { remove(model) }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("It is the model in use. Dictation switches to \(fallbackName) until you pick another.")
        }
    }

    private var waitingIsUsable: Bool {
        waitingFor.map { store.state(for: $0).isUsable } ?? false
    }

    /// What a removed model in use gives way to: another one on this Mac, else Apple's.
    private var fallback: LocalSTTModel? {
        localSTTModels.first { $0.id != removing?.id && store.state(for: $0.id).isUsable }
    }

    private var fallbackName: String { fallback.map(speechModelName) ?? String(localized: "Apple Dictation") }

    private func remove(_ model: LocalSTTModel) {
        let inUse = engine == .local && localModelID == model.id
        let next = fallback
        store.remove(model)
        guard inUse else { return }
        if let next {
            localModelID = next.id
        } else {
            sttProvider = STTProviderType.apple.rawValue
        }
    }

    private func localRow(_ model: LocalSTTModel, picks: LocalPicks) -> some View {
        let state = store.state(for: model.id)
        let badge: SetupBadge? = if picks.recommended == model.id {
            SetupBadge(text: String(localized: "Recommended"), kind: .recommended)
        } else if picks.bestQuality == model.id {
            SetupBadge(text: String(localized: "Best quality"), kind: .quality)
        } else if !localModelFitsMemory(model.memoryFloorBytes, capabilities) {
            SetupBadge(text: String(localized: "Too heavy for this Mac"), kind: .warn)
        } else {
            nil
        }
        return SetupRow(title: speechModelName(model), badge: badge,
                        languageBadge: languageBadge(model.languages, spoken: spoken), facts: speechModelSubtitle(model),
                        detail: speechModelLine(model, spoken: spoken),
                        isSelected: engine == .local && localModelID == model.id,
                        action: { pickLocal(model) }, extra: {
            HStack(spacing: 8) {
                switch state {
                case .notInstalled:
                    Text("Not downloaded").rowNote()
                case .downloading(let fraction):
                    SetupProgressBar(fraction: fraction).frame(maxWidth: 160)
                    (waitingFor == model.id ? Text("Downloading · \(Int(fraction * 100))% — used once it's ready")
                        : Text("Downloading · \(Int(fraction * 100))%"))
                        .rowNote()
                    Button("Cancel") {
                        store.cancelInstall(model)
                        if waitingFor == model.id { waitingFor = nil }
                    }
                    .buttonStyle(SetupInlineLinkStyle())
                case .optimizing:
                    SetupProgressBar(fraction: nil).frame(maxWidth: 160)
                    Text("Getting ready for your Mac — first time only").rowNote()
                case .installed:
                    Text("✓ Downloaded").rowNote(ok: true)
                    if let next = newerLocalVersion(of: model) {
                        // Never downloaded for the user: a newer version is recommended,
                        // and choosing it downloads it and switches once it is ready.
                        Button("Newer version: \(speechModelName(next))") { pickLocal(next) }
                            .buttonStyle(SetupInlineLinkStyle())
                    }
                    Button("Remove") {
                        if engine == .local && localModelID == model.id { removing = model } else { remove(model) }
                    }
                    .buttonStyle(SetupInlineLinkStyle())
                case .failed(let message):
                    Text(verbatim: message).rowNote(bad: true).lineLimit(2)
                    Button("Retry") { store.install(model) }.buttonStyle(SetupInlineLinkStyle())
                }
            }
            .padding(.top, 4)
        })
    }

    /// The local model that supersedes this one, when it is not on the Mac already — the
    /// row then offers it; once both are, the old one's Remove is what is left to do.
    private func newerLocalVersion(of model: LocalSTTModel) -> LocalSTTModel? {
        guard case .superseded(let id) = model.lifecycle, let next = localSTTModel(id: id),
              !store.state(for: id).isUsable else { return nil }
        return next
    }

    /// Choosing a model that is not on this Mac yet downloads it, and the engine switches
    /// to it once it is usable (`waitingFor`) — not before, since a dictation during the
    /// download would fail. Settings closed first, nothing switches; the row is tapped again.
    private func pickLocal(_ model: LocalSTTModel) {
        let state = store.state(for: model.id)
        guard state.isUsable else {
            if !state.isBusy { store.install(model) }
            waitingFor = model.id
            return
        }
        waitingFor = nil
        localModelID = model.id
        sttProvider = STTProviderType.local.rawValue
    }

    // MARK: Online

    private var online: some View {
        SettingsGroup(title: "Online services", inset: 5) {
            // Every cloud engine, not only the ones setup offers a card for; a card only
            // lends its words.
            ForEach(STTProviderType.allCases.filter { $0.vendor.descriptor.apiKey != nil }) { engine in
                serviceRow(SetupCards.speechCard(reopening: engine)
                    ?? SpeechServiceCard(service: engine.vendor, engine: engine, title: engine.vendor.displayName,
                                         subtitle: "", detail: "", promisesLiveWords: false))
            }
        }
    }

    private func storedModel(_ service: Provider) -> String {
        switch service {
        case .groq: groqModel
        case .elevenLabs: elevenLabsModel
        case .openAI: openAIModel
        default: service.defaultSpeechModel
        }
    }

    private func setStoredModel(_ id: String, for service: Provider) {
        switch service {
        case .groq: groqModel = id
        case .elevenLabs: elevenLabsModel = id
        case .openAI: openAIModel = id
        default: break
        }
    }

    private func speechModelRow(_ model: STTModelDescriptor, card: SpeechServiceCard, keyed: Bool) -> some View {
        let selected = storedModel(card.service) == model.id
        return SetupRow(title: onlineSpeechModelName(model), subtitle: languageCountLabel(model.languages),
                        badge: lifecycleBadge(model.lifecycle, selected: selected)
                            ?? (model.id == card.service.defaultSpeechModel
                                ? SetupBadge(text: String(localized: "Recommended"), kind: .recommended) : nil),
                        languageBadge: languageBadge(model.languages, spoken: spoken),
                        detail: onlineSpeechModelLine(model, spoken: spoken),
                        isSelected: selected, compact: true) {
            setStoredModel(model.id, for: card.service)
            if keyed { sttProvider = card.engine.rawValue }
        }
    }

    @ViewBuilder
    private func serviceRow(_ card: SpeechServiceCard) -> some View {
        let selected = engine == card.engine
        let keyed = hasKey(card.service)
        SetupRow(title: card.title, subtitle: card.subtitle.isEmpty ? nil : card.subtitle,
                 badge: keyed ? nil : SetupBadge(text: String(localized: "No key"), kind: selected ? .warn : .quality),
                 detail: onlineSpeechServiceLine(card.service), isSelected: selected) {
            if keyed { sttProvider = card.engine.rawValue } else { opened = card.service }
        }
        if selected || opened == card.service {
            NestedUnderRow {
                let runs = modelPickerRuns(pickerSTTModels(of: card.service, selected: storedModel(card.service)),
                                           lifecycle: \.lifecycle)
                ForEach(runs.current) { model in speechModelRow(model, card: card, keyed: keyed) }
                if !runs.legacy.isEmpty {
                    LegacyModels(count: runs.legacy.count,
                                 holdsSelection: runs.legacy.contains { $0.id == storedModel(card.service) }) {
                        ForEach(runs.legacy) { model in speechModelRow(model, card: card, keyed: keyed) }
                    }
                }
                ModelChoiceNote(stored: storedModel(card.service),
                                successor: { offeredSuccessor(of: $0, among: offeredSTTModels(of: card.service).map(\.id),
                                                              lifecycle: sttModel(vendor: card.service, id: $0).lifecycle) },
                                name: { onlineSpeechModelName(sttModel(vendor: card.service, id: $0)) },
                                choose: { setStoredModel($0, for: card.service) })
                // The provider's own note (what its server is asked to leave out) and the
                // selected model's (how a realtime stream falls back), from the catalogue.
                let note = [card.service.descriptor.speechModel?.caption,
                            sttModel(vendor: card.service, id: storedModel(card.service)).settingsNote]
                    .compactMap { $0 }.joined(separator: " ")
                if !note.isEmpty {
                    Text(verbatim: note).rowNote()
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10)
                        .padding(.top, 2)
                }
                SettingsKeyField(service: card.service, value: keyBinding(card.service), showsHeader: false)
                    .padding(.top, 6)
                if !selected && keyed {
                    Button("Use \(card.title)") { sttProvider = card.engine.rawValue }
                        .buttonStyle(SetupButtonStyle(kind: .primary, height: 28))
                        .padding(.top, 6)
                } else if !keyed {
                    Text(selected
                         ? "Dictations fail until you add a key."
                         : "Add a key to use \(card.title).")
                        .rowNote(bad: selected)
                }
            }
        }
    }
}

// MARK: - Your server

/// AI Rewrite through a server the user runs: its address, the test, its models and, when
/// it asks for one, its key. A typed address is a draft until a test passes, so one half
/// written never takes over the rewrites (docs/specs/2026-11-07-own-model-server.md).
private struct ServerEngineSettings: View {
    let role: ServerRole
    @AppStorage private var provider: String
    @AppStorage private var storedAddress: String
    @AppStorage private var storedModel: String
    @AppStorage private var otherAddress: String
    @State private var address: String
    @State private var typedModel = ""
    /// The server answered with no models, or has no list at all (whisper.cpp's): the
    /// model is typed, and stays typable through a failed test.
    @State private var listsNoModels = false
    /// A model picked from a draft server's list, which is no choice for the server in use.
    @State private var draftModel: String?
    /// A key typed for a draft server: the stored one is another server's, and neither is
    /// sent to the other's address or replaced until a test passes.
    @State private var draftKey = ""
    @State private var models: [String] = []
    @State private var testing = false
    @State private var result: ServerTestResult?

    init(role: ServerRole) {
        self.role = role
        _provider = AppStorage(wrappedValue: "", role.providerKey)
        _storedAddress = AppStorage(wrappedValue: "", role.addressKey)
        _storedModel = AppStorage(wrappedValue: "", role.modelKey)
        _otherAddress = AppStorage(wrappedValue: "", role.otherAddressKey)
        _address = State(initialValue: UserDefaults.standard.string(forKey: role.addressKey) ?? "")
    }

    private var endpoint: ServerEndpoint? { ServerEndpoint(address: address) }
    private var isDraft: Bool { address != storedAddress }
    private var selectedModel: String { isDraft ? draftModel ?? storedModel : storedModel }
    private var key: String { isDraft ? draftKey : APIKeyStore.shared.value(for: role.apiKeyName) }
    private var keyBinding: Binding<String> {
        let name = role.apiKeyName
        return Binding(get: { APIKeyStore.shared.value(for: name) }, set: { APIKeyStore.shared.set($0, for: name) })
    }
    private var inUse: Bool { provider == LLMProviderType.server.rawValue }
    private var showsKey: Bool { result == .needsKey || !key.isEmpty }

    var body: some View {
        SettingsGroup(title: "Server address", inset: 12) {
            VStack(alignment: .leading, spacing: 6) {
                if address.isEmpty && !otherAddress.isEmpty {
                    ServerOfferRow(role: role, address: otherAddress) { address = otherAddress }
                }
                HStack(spacing: 6) {
                    // The test stores the address it asked: not one typed while it ran.
                    ServerAddressField(text: $address).disabled(testing)
                    Button("Test") { Task { await test() } }
                        .buttonStyle(SetupButtonStyle(kind: .secondary, height: 30))
                        .font(.system(size: 12))
                        .disabled(endpoint == nil || testing)
                }
                if address.isEmpty {
                    ServerPresetRow(role: role) { address = $0 }
                } else {
                    ServerWhereItGoes(endpoint: endpoint)
                }
                ServerTestResultLine(role: role, testing: testing, result: result)
                if showsKey {
                    if isDraft {
                        ServerAddressField(text: $draftKey, prompt: "The server's key").padding(.top, 4).disabled(testing)
                    } else {
                        SettingsKeyField(service: .server, value: keyBinding, showsHeader: false, showsGetKey: false)
                            .padding(.top, 4)
                            .disabled(testing)
                    }
                    if endpoint?.isReadableOnTheWay == true {
                        ServerWarning(text: "This key is sent in plain text.")
                    }
                }
                if listsNoModels {
                    ServerAddressField(text: $typedModel, prompt: "Model ID").padding(.top, 4)
                    Text("The server lists no models. Load one in it, or type its ID.").rowNote()
                }
            }
        }
        .onChange(of: address) {
            result = nil
            draftModel = nil
            models = []
            listsNoModels = false
        }
        // What the server lists now; no chat request until the user asks for a test.
        .task { await refreshModels() }
        if !models.isEmpty || (inUse && !selectedModel.isEmpty) {
            SettingsGroup(title: "Model", inset: 5) {
                ForEach(models.isEmpty ? [selectedModel] : models, id: \.self) { id in
                    SetupRow(title: id, isSelected: id == selectedModel, compact: true) {
                        if isDraft { draftModel = id } else { storedModel = id }
                    } extra: { EmptyView() }
                }
            }
            .padding(.top, 8)
        }
        if role == .speech && !address.isEmpty && storedSpokenLanguages().count > 1 {
            ServerLanguagesNote()
                .padding(.horizontal, 5)
                .padding(.top, 8)
        }
    }

    private func refreshModels() async {
        guard let endpoint, case .success(let ids) = await ServerProbe.models(endpoint: endpoint, apiKey: key) else { return }
        models = ids
    }

    /// Asks what the server lists, then sends one short request to the chosen model. Only
    /// a request that was answered stores the address and puts the server in use.
    private func test() async {
        guard let endpoint else { return }
        let pickWhenAsked = provider
        // What this test asks with is what it stores, whatever is typed while it runs.
        let testedKey = key
        let testedDraft = isDraft
        testing = true
        defer { testing = false }
        let typed = typedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let run = await ServerProbe.test(role: role, endpoint: endpoint, selected: selectedModel,
                                         unlisted: typed.isEmpty && !testedDraft ? selectedModel : typed, apiKey: testedKey)
        result = run.result
        guard let ids = run.listed else {
            models = []
            return
        }
        models = ids
        listsNoModels = ids.isEmpty
        // Another provider chosen while this ran stays chosen.
        guard case .answered = run.result, provider == pickWhenAsked, let model = run.model else { return }
        // The address before its key, which a call under way may read in between (`CallUpload`).
        storedAddress = address
        if testedDraft { APIKeyStore.shared.set(testedKey, for: role.apiKeyName) }
        storedModel = model
        draftModel = nil
        draftKey = ""
        provider = LLMProviderType.server.rawValue
    }
}

// MARK: The form's parts, shared with setup

/// The other role's server, often the same one, offered rather than copied.
struct ServerOfferRow: View {
    let role: ServerRole
    let address: String
    let use: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            (role == .speech ? Text("Use the AI Rewrite server?") : Text("Use the speech server?")).rowNote()
            Text(verbatim: address)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(SetupColor.label)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("Use", action: use).buttonStyle(SetupInlineLinkStyle())
        }
    }
}

struct ServerPresetRow: View {
    let role: ServerRole
    let fill: (String) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text("Fill in:").rowNote()
            ForEach(role.presets, id: \.name) { preset in
                Button { fill(preset.address) } label: { Text(verbatim: preset.name) }.buttonStyle(SetupInlineLinkStyle())
            }
        }
    }
}

/// Where the words go, read off the address.
struct ServerWhereItGoes: View {
    let endpoint: ServerEndpoint?

    var body: some View {
        switch endpoint?.place {
        case nil: Text("Not an address yet. It starts with http:// or https://.").rowNote()
        case .thisMac: Text("This Mac.").rowNote()
        case .network: Text("Your network.").rowNote()
        case .internet: Text("The internet. Your words leave your network.").rowNote()
        }
        if endpoint?.isReadableOnTheWay == true {
            ServerWarning(text: "Plain HTTP: anyone on this network can read what's sent. Use https:// if the server has it.")
        }
    }
}

struct ServerWarning: View {
    let text: LocalizedStringKey

    var body: some View {
        Label { Text(text) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
            .font(.system(size: 11))
            .foregroundStyle(SetupColor.warn)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ServerLanguagesNote: View {
    var body: some View {
        Text("You speak more than one language, so none is sent and the server detects it. Some servers, such as whisper.cpp, assume English instead.")
            .rowNote()
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// System Settings › Privacy & Security, one click short of Local Network, where a server on
/// another device is allowed (#228), so every sentence beside the button names that click
/// (`localNetworkSettingsSentence`). No URL opens Local Network itself. Checked 2026-11-13 on
/// macOS 26.6.2 (25G83): the Privacy & Security extension's anchors (`Privacy_Microphone`
/// and the rest, in its binary) have none for Local Network; `?Privacy_Microphone` lands on
/// Microphone, while `?Privacy_LocalNetwork`, `?privacy-localnetwork`,
/// `?Privacy_LocalNetworkService` and `?LocalNetwork`, on this ID and on
/// `com.apple.settings.PrivacySecurity.extension`, all land on Privacy & Security, as no
/// anchor does. On macOS 27.0.1 `?Privacy_LocalNetwork` did the same (#239); the others
/// were not tried there.
let localNetworkSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security")!

/// What to do with Open Settings, said beside it: the button stops at Privacy & Security
/// (`localNetworkSettingsURL`). History, with no button, keeps the error's own sentence,
/// which names the whole path.
var localNetworkSettingsSentence: String {
    String(localized: "Open Settings, then choose Local Network and turn on SpeechText.")
}

struct ServerTestResultLine: View {
    let role: ServerRole
    let testing: Bool
    let result: ServerTestResult?

    var body: some View {
        if testing {
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Testing…").rowNote() }
        } else {
            switch result {
            case nil: EmptyView()
            case .answered(let seconds):
                let time = String(format: "%.1f", seconds)
                (role == .speech ? Text("✓ Transcribed a test clip in \(time) s.") : Text("✓ Answered in \(time) s.")).rowNote(ok: true)
            case .noAnswer: Text("Nothing answered at this address. Is the server running?").rowNote(bad: true)
            case .wrongPath: Text("The server answered, but not at this path. Most addresses end in /v1.").rowNote(bad: true)
            case .needsKey: Text("The server refused the request without a key.").rowNote(bad: true)
            case .noModels: Text("No model to test with.").rowNote(bad: true)
            case .noTranscription: Text("This server doesn't transcribe audio. Use it for AI Rewrite, or pick another server.").rowNote(bad: true)
            case .audioRefused: Text("The server refused the test recording. It may not take this model, or WAV.").rowNote(bad: true)
            case .refused(let status): Text("The server refused the request (HTTP \(status)).").rowNote(bad: true)
            case .badReply: Text("The server's reply wasn't one SpeechText can read.").rowNote(bad: true)
            case .localNetworkDenied:
                VStack(alignment: .leading, spacing: 4) {
                    Text("Local Network access needed. \(localNetworkSettingsSentence)").rowNote(bad: true)
                    Button("Open Settings") { NSWorkspace.shared.open(localNetworkSettingsURL) }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            case .httpsOnly(let refusal): Text(refusal.errorDescription ?? "").rowNote(bad: true)
            }
        }
    }
}

struct ServerAddressField: View {
    @Binding var text: String
    var prompt: LocalizedStringKey = "The server's address"
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 9) }

    var body: some View {
        TextField(text: $text, prompt: Text(prompt).foregroundStyle(SetupColor.label3)) { EmptyView() }
            .textFieldStyle(.plain)
            .font(.system(size: 12, design: .monospaced))
            .autocorrectionDisabled()
            .accessibilityLabel(prompt)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(shape.fill(SetupColor.control))
            .overlay(shape.strokeBorder(SettingsColor.panelBorder, lineWidth: 1))
    }
}

// MARK: - AI Rewrite

struct AIEngineSettings: View {
    @AppStorage(SettingsKeys.llmProvider) private var llmProvider = LLMProviderType.groq.rawValue
    @AppStorage(SettingsKeys.localLLMModel) private var localModelID = Provider.local.defaultChatModel
    @AppStorage(SettingsKeys.groqLLMModel) private var groqModel = Provider.groq.defaultChatModel
    @AppStorage(SettingsKeys.anthropicModel) private var anthropicModel = Provider.anthropic.defaultChatModel
    @AppStorage(SettingsKeys.openAIModel) private var openAIModel = Provider.openAI.defaultChatModel

    @State private var place: EnginePlace
    @State private var opened: Provider?
    @State private var store = LocalChatStore.shared
    @State private var capabilities = SystemCapabilities.current()
    @State private var showHeavyModels = false
    @AppStorage(SettingsKeys.spokenLanguages) private var spokenLanguages = ""
    /// A model being downloaded to be used: AI Rewrite switches to it once it is on this
    /// Mac, never before — a rewrite meanwhile would fall back to the transcript.
    @State private var waitingFor: String?
    /// The model in use, about to be removed — asked first.
    @State private var removing: LocalChatModel?

    init() {
        let stored = LLMProviderType(rawValue: UserDefaults.standard.string(forKey: SettingsKeys.llmProvider) ?? "") ?? .groq
        _place = State(initialValue: Self.place(of: stored))
    }

    private static func place(of pick: LLMProviderType) -> EnginePlace {
        switch pick {
        case .local: .thisMac
        case .server: .server
        case .groq, .anthropic, .openai: .online
        }
    }

    private var pick: LLMProviderType { LLMProviderType(rawValue: llmProvider) ?? .groq }

    var body: some View {
        EnginePlaceCards(
            place: $place, inUse: Self.place(of: pick),
            places: [
                (.thisMac, capabilities.isAppleSilicon
                    ? String(localized: "Private and free. Your text stays on your Mac, and works offline.")
                    : String(localized: "Private and free, but slow on this Mac.")),
                (.online, String(localized: "Fast on any Mac. Needs internet and an account; your text is sent to the service.")),
                (.server, String(localized: "A model you already run. Your text goes to the address you enter.")),
            ])

        switch place {
        case .thisMac: thisMac
        case .online: online
        case .server: ServerEngineSettings(role: .chat)
        }
    }

    // MARK: On this Mac

    private var recommended: LocalChatModel? { recommendedLocalChatModel(for: capabilities) }
    private var bestQuality: LocalChatModel? { bestQualityLocalChatModel(for: capabilities) }

    private var thisMac: some View {
        SettingsGroup(title: "Models on this Mac", trailing: AnyView(
            Text("For your \(macDescription(capabilities))")
                .font(.system(size: 11.5))
                .foregroundStyle(SetupColor.label2)), inset: 5) {
            if !capabilities.isAppleSilicon {
                Text(verbatim: intelChatWarning).rowNote(bad: true)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
            let fitting = localChatModels.filter { localModelFitsMemory($0.memoryFloorBytes, capabilities) }
            let heavy = localChatModels.filter { !localModelFitsMemory($0.memoryFloorBytes, capabilities) }
            let picks = LocalPicks(recommended: recommended?.id, bestQuality: bestQuality?.id)
            ForEach(fitting) { localRow($0, heavy: false, picks: picks) }
            if !heavy.isEmpty {
                Button(showHeavyModels ? "Hide models too heavy for this Mac"
                                       : "Show \(heavy.count) models too heavy for this Mac") {
                    withAnimation(.easeOut(duration: 0.2)) { showHeavyModels.toggle() }
                }
                .buttonStyle(SetupInlineLinkStyle())
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                if showHeavyModels { ForEach(heavy) { localRow($0, heavy: true, picks: picks) } }
            }
            HStack {
                Text(store.installedModels.isEmpty
                     ? "No models downloaded yet"
                     : "\(HomeFormat.fileSize(store.installedBytes)) of models on this Mac")
                Spacer()
                if !store.installedModels.isEmpty {
                    Button("Show in Finder") {
                        let url = LocalModelStore.modelsDirectory.appendingPathComponent("llm", isDirectory: true)
                        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .buttonStyle(SetupInlineLinkStyle())
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(SetupColor.label2)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .onAppear {
            store.refresh()
            capabilities = SystemCapabilities.current()
        }
        .onChange(of: waitingIsReady) { _, ready in
            guard ready, let id = waitingFor else { return }
            waitingFor = nil
            useLocal(id)
        }
        .confirmationDialog("Remove \(removing?.displayName ?? "")?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) {
                if let model = removing { remove(model) }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            fallback.map { Text("It is the model in use. AI Rewrite switches to \($0.displayName).") }
                ?? Text("It is the model in use. AI Rewrite pastes your words as said until you download another.")
        }
    }

    private var waitingIsReady: Bool {
        waitingFor.flatMap(localChatModel(id:)).map { store.state(for: $0) == .installed } ?? false
    }

    /// What a removed model in use gives way to: another one on this Mac.
    private var fallback: LocalChatModel? {
        store.installedModels.first { $0.id != removing?.id }
    }

    private func useLocal(_ id: String) {
        localModelID = id
        llmProvider = LLMProviderType.local.rawValue
        if let model = localChatModel(id: id) { LocalChat.prewarm(model) }
    }

    private func remove(_ model: LocalChatModel) {
        let inUse = pick == .local && localModelID == model.id
        let next = fallback
        store.remove(model)
        if inUse, let next { useLocal(next.id) }
    }

    /// Choosing a model not on this Mac yet downloads it; AI Rewrite switches to it once it
    /// is ready (`waitingFor`). Settings closed first, nothing switches.
    private func pickLocal(_ model: LocalChatModel) {
        let state = store.state(for: model)
        guard state == .installed else {
            if !state.isBusy { store.install(model) }
            waitingFor = model.id
            return
        }
        waitingFor = nil
        useLocal(model.id)
    }

    private func localRow(_ model: LocalChatModel, heavy: Bool, picks: LocalPicks) -> some View {
        let state = store.state(for: model)
        let badge: SetupBadge? = if picks.recommended == model.id {
            SetupBadge(text: String(localized: "Recommended"), kind: .recommended)
        } else if picks.bestQuality == model.id {
            SetupBadge(text: String(localized: "Best quality"), kind: .quality)
        } else if heavy {
            SetupBadge(text: String(localized: "Too heavy for this Mac"), kind: .warn)
        } else {
            nil
        }
        return SetupRow(title: model.displayName, subtitle: model.downloadSizeDescription, badge: badge,
                        detail: aiModelLine(model, heavy: heavy, spoken: parseSpokenLanguages(spokenLanguages)),
                        isSelected: pick == .local && localModelID == model.id,
                        action: { pickLocal(model) }) {
            HStack(spacing: 8) {
                switch state {
                case .notInstalled:
                    Text("Not downloaded").rowNote()
                case .downloading(let fraction):
                    SetupProgressBar(fraction: fraction).frame(maxWidth: 160)
                    (waitingFor == model.id ? Text("Downloading · \(Int(fraction * 100))% — used once it's ready")
                        : Text("Downloading · \(Int(fraction * 100))%"))
                        .rowNote()
                    Button("Cancel") {
                        store.cancelInstall(model)
                        if waitingFor == model.id { waitingFor = nil }
                    }
                    .buttonStyle(SetupInlineLinkStyle())
                case .optimizing:
                    SetupProgressBar(fraction: nil).frame(maxWidth: 160)
                    Text("Checking the download").rowNote()
                case .installed:
                    Text("✓ Downloaded").rowNote(ok: true)
                    Button("Remove") {
                        if pick == .local && localModelID == model.id { removing = model } else { remove(model) }
                    }
                    .buttonStyle(SetupInlineLinkStyle())
                case .failed(let message):
                    Text(verbatim: message).rowNote(bad: true).lineLimit(2)
                    Button("Retry") { store.install(model) }.buttonStyle(SetupInlineLinkStyle())
                }
            }
            .padding(.top, 4)
        }
    }

    // MARK: Online

    private var online: some View {
        SettingsGroup(title: "Online services", inset: 5) {
            ForEach(LLMProviderType.allCases.filter { $0.needsAPIKey }) { pick in
                serviceRow(SetupCards.ai.first { $0.pick == pick }
                    ?? AIServiceCard(service: pick.vendor, pick: pick, title: pick.vendor.displayName,
                                     subtitle: ""))
            }
        }
    }

    private func storedModel(_ pick: LLMProviderType) -> String {
        switch pick {
        case .groq: groqModel
        case .anthropic: anthropicModel
        case .openai: openAIModel
        case .local: localModelID
        case .server: ""
        }
    }

    private func setStoredModel(_ id: String, for pick: LLMProviderType) {
        switch pick {
        case .groq: groqModel = id
        case .anthropic: anthropicModel = id
        case .openai: openAIModel = id
        case .local: localModelID = id
        case .server: break
        }
    }

    private func chatModelRow(_ model: ChatModelDescriptor, card: AIServiceCard, keyed: Bool) -> some View {
        let selected = storedModel(card.pick) == model.id
        return SetupRow(title: chatModelName(model),
                        badge: lifecycleBadge(model.lifecycle, selected: selected)
                            ?? (model.id == card.service.defaultChatModel
                                ? SetupBadge(text: String(localized: "Recommended"), kind: .recommended) : nil),
                        detail: chatModelLine(model).isEmpty ? nil : chatModelLine(model),
                        isSelected: selected, compact: true) {
            setStoredModel(model.id, for: card.pick)
            if keyed { llmProvider = card.pick.rawValue }
        }
    }

    @ViewBuilder
    private func serviceRow(_ card: AIServiceCard) -> some View {
        let selected = pick == card.pick
        let keyed = hasKey(card.service)
        SetupRow(title: card.title, subtitle: card.subtitle.isEmpty ? nil : card.subtitle,
                 badge: keyed ? nil : SetupBadge(text: String(localized: "No key"), kind: selected ? .warn : .quality),
                 detail: onlineAIServiceLine(card.service), isSelected: selected) {
            if keyed { llmProvider = card.pick.rawValue } else { opened = card.service }
        }
        if selected || opened == card.service {
            NestedUnderRow {
                let runs = modelPickerRuns(pickerChatModels(of: card.pick, selected: storedModel(card.pick)),
                                           lifecycle: \.lifecycle)
                ForEach(runs.current, id: \.id) { model in chatModelRow(model, card: card, keyed: keyed) }
                if !runs.legacy.isEmpty {
                    LegacyModels(count: runs.legacy.count,
                                 holdsSelection: runs.legacy.contains { $0.id == storedModel(card.pick) }) {
                        ForEach(runs.legacy, id: \.id) { model in chatModelRow(model, card: card, keyed: keyed) }
                    }
                }
                ModelChoiceNote(stored: storedModel(card.pick),
                                successor: { offeredSuccessor(of: $0, among: offeredChatModels(of: card.pick).map(\.id),
                                                              lifecycle: chatModel(provider: card.pick, id: $0).lifecycle) },
                                name: { chatModelName(chatModel(provider: card.pick, id: $0)) },
                                choose: { setStoredModel($0, for: card.pick) })
                SettingsKeyField(service: card.service, value: keyBinding(card.service), showsHeader: false)
                    .padding(.top, 6)
                if !selected && keyed {
                    Button("Use \(card.title)") { llmProvider = card.pick.rawValue }
                        .buttonStyle(SetupButtonStyle(kind: .primary, height: 28))
                        .padding(.top, 6)
                } else if !keyed {
                    Text(selected
                         ? "AI Rewrite pastes your words as said until you add a key."
                         : "Add a key to use \(card.title).")
                        .rowNote(bad: selected)
                }
            }
        }
    }
}

/// A model the vendor is retiring says so, with the date, in place of any other badge. It
/// is listed only while it is still the one selected (`pickerSTTModels`). A superseded
/// model sits under Legacy models, which says what it is; only the selected one carries
/// "Newer model available", beside the Switch under the list.
private func lifecycleBadge(_ lifecycle: ModelLifecycle, selected: Bool) -> SetupBadge? {
    if case .superseded = lifecycle {
        return selected ? SetupBadge(text: String(localized: "Newer model available"), kind: .quality) : nil
    }
    return lifecycle.status(on: Date()).map { SetupBadge(text: $0, kind: .warn) }
}

/// Under a service's current models, its legacy ones, folded away behind one row unless
/// the model in use is one of them (`modelPickerRuns`).
private struct LegacyModels<Rows: View>: View {
    let count: Int
    let holdsSelection: Bool
    @ViewBuilder let rows: Rows
    @State private var opened: Bool?

    var body: some View {
        let isOpen = opened ?? holdsSelection
        Button {
            withAnimation(.easeOut(duration: 0.15)) { opened = !isOpen }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                Text("Legacy models")
                    .font(.system(size: 12, weight: .medium))
                Text("\(count)")
                    .font(.system(size: 11))
                    .foregroundStyle(SetupColor.label2)
                Spacer(minLength: 0)
            }
            .foregroundStyle(SetupColor.label)
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Legacy models")
        .accessibilityValue(isOpen ? Text("Shown, \(count)") : Text("Hidden, \(count)"))
        if isOpen {
            Text("Earlier versions. They still work, but the models above replace them.")
                .rowNote()
                .padding(.horizontal, 10)
            rows
        }
    }
}

/// The offered model a superseded one points to, or nil.
private func offeredSuccessor(of id: String, among offered: [String], lifecycle: ModelLifecycle) -> String? {
    guard case .superseded(let next) = lifecycle, offered.contains(next) else { return nil }
    return next
}

/// Under a service's models: what the stored choice needs from the user — a model to be
/// chosen when the launch cleared one that leads nowhere, or the switch to the
/// model a newer one supersedes it with. Nothing otherwise.
private struct ModelChoiceNote: View {
    let stored: String
    let successor: (String) -> String?
    let name: (String) -> String
    let choose: (String) -> Void

    var body: some View {
        if stored == clearedModelChoice {
            Text("Choose a model — the one you had is no longer available, and dictation waits for your pick.")
                .rowNote(bad: true)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.top, 2)
        } else if let next = successor(stored) {
            HStack(spacing: 8) {
                Text("\(name(next)) is newer.").rowNote()
                Button("Switch to it") { choose(next) }
                    .buttonStyle(SetupInlineLinkStyle())
            }
            .padding(.horizontal, 10)
            .padding(.top, 2)
        }
    }
}

private extension Text {
    func rowNote(ok: Bool = false, bad: Bool = false) -> some View {
        font(.system(size: 11, weight: ok ? .medium : .regular))
            .foregroundStyle(ok ? SetupColor.ok : bad ? SetupColor.danger : SetupColor.label2)
    }
}
