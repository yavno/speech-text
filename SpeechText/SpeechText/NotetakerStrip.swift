// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import SpeechTextCore

// MARK: - The notetaker's strip

/// What the strip shows: there is one, and it says one thing at a time.
enum NotetakerStrip: Equatable {
    /// The question before a recording (decision 35), with where what is said will go
    /// (`CallEngine.line`): for whoever starts from the menu it is the first that says so.
    case consent(String)
    case banner(CallBanner)
}

/// The notetaker's strip in both skins: a sliver of glass, or the device — a display with the
/// buttons that work the recording in a rail beside it, as the overlay's ✕ is. It draws a
/// `NotetakerStrip` and decides nothing.
///
/// Every state is as wide as the others, so that *Stop* is where it was when *Pause* becomes
/// *Resume*.
struct NotetakerStripView: View {
    let strip: NotetakerStrip
    let press: (CallBanner.Button) -> Void
    let answer: (Bool) -> Void

    @AppStorage(SettingsKeys.appSkin) private var skinRaw = AppSkin.default.rawValue
    @AppStorage(SettingsKeys.technoPhosphor) private var technoRaw = TechnoPhosphor.green.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @State private var copied = false

    private var skin: AppSkin { AppSkin(rawValue: skinRaw) ?? .default }
    private var techno: TechnoPalette { TechnoPalette(stored: technoRaw) }

    static let width: CGFloat = 420
    private static let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

    var body: some View {
        Group {
            switch skin {
            case .minimal:
                content
                    .frame(width: Self.width)
                    .minimalGlass(in: Self.shape)
                    .overlay(Self.shape.strokeBorder(.primary.opacity(0.10), lineWidth: 1))
                    .clipShape(Self.shape)
            case .techno:
                HStack(spacing: 6) {
                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Self.shape.fill(techno.screen))
                        .overlay {
                            // Drawn over the text, as the glass is, and never in a click's way.
                            ZStack {
                                InnerShadow(shape: Self.shape, width: 6.6, blur: 3.3)
                                InnerShadow(shape: Self.shape, width: 4, blur: 2, offset: CGSize(width: 0, height: -1))
                            }
                            .allowsHitTesting(false)
                        }
                        .clipShape(Self.shape)
                    if !railButtons.isEmpty {
                        ButtonRail {
                            ForEach(railButtons, id: \.self) { button in
                                PlasticButton(systemImage: Self.symbol(button), label: button.title, help: button.title) { press(button) }
                            }
                        }
                    }
                }
                .frame(width: Self.width)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.technoPalette, techno)
    }

    @ViewBuilder
    private var content: some View {
        switch strip {
        case .consent(let engine): consent(engine)
        case .banner(let banner): line(banner)
        }
    }

    // MARK: Inks

    private var ink: Color { skin == .techno ? techno.phosphorText : .primary }
    private var faint: Color { skin == .techno ? techno.phosphorText.opacity(0.6) : .secondary }
    private var buttonStyle: NoticeActionButtonStyle {
        NoticeActionButtonStyle(foreground: ink, fill: skin == .techno ? techno.phosphor : .primary)
    }
    private func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: skin == .techno ? .monospaced : .default)
    }

    // MARK: The banner

    private static func symbol(_ button: CallBanner.Button) -> String {
        switch button {
        case .pause: "pause.fill"
        // What resuming does here, as the Record Window's knob: recording goes on.
        case .resume: "record.circle"
        case .stop: "stop.fill"
        case .keepRecording: "record.circle"
        case .close: "xmark"
        case .open: "doc.text"
        case .chooseFolder: "folder"
        case .tryAgain: "arrow.clockwise"
        case .openSettings: "gear"
        }
    }

    /// The buttons the device has a key for. One that has to be read is printed on the display,
    /// as a notice's is.
    private static let keys: [CallBanner.Button] = [.pause, .resume, .stop, .close]
    private var railButtons: [CallBanner.Button] {
        guard case .banner(let banner) = strip else { return [] }
        return banner.buttons.filter(Self.keys.contains)
    }

    private func line(_ banner: CallBanner) -> some View {
        HStack(spacing: 10) {
            mark(banner)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                words(banner)
                // Under the words that send there, which need the width that the buttons beside them have left.
                if banner.buttons.contains(.openSettings) { textButton(.openSettings) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ForEach(banner.buttons.filter { $0 != .openSettings && (skin == .minimal || !Self.keys.contains($0)) }, id: \.self) { button in
                if button == .close {
                    CloseMark(label: button.title) { press(.close) }
                } else {
                    textButton(button)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: skin == .techno ? 64 : 52)
    }

    private func textButton(_ button: CallBanner.Button) -> some View {
        Button { press(button) } label: { Text(verbatim: button.title) }
            .buttonStyle(buttonStyle)
            .fixedSize()
            .pointingHandCursor()
    }

    private func words(_ banner: CallBanner) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if skin == .techno {
                title(banner, size: 11)
                if let time = banner.time { Text(verbatim: time).font(font(20, .medium)).foregroundStyle(techno.phosphor).monospacedDigit() }
            } else {
                HStack(spacing: 4) {
                    title(banner, size: 12)
                    if let time = banner.time {
                        Text(verbatim: "· \(time)").font(font(12, .semibold)).foregroundStyle(ink).monospacedDigit().fixedSize()
                    }
                }
            }
            if let detail = banner.detail {
                Text(verbatim: detail)
                    .font(font(11))
                    .foregroundStyle(faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [banner.title, banner.detail].compactMap { $0 }.joined(separator: ". ")))
        .accessibilityValue(Text(verbatim: banner.time ?? ""))
    }

    private func title(_ banner: CallBanner, size: CGFloat) -> some View {
        Text(verbatim: banner.title)
            .font(font(size, .semibold))
            .foregroundStyle(ink)
            // One line beside the time, which is there for hours and must not be pushed out.
            .lineLimit(banner.time == nil ? 2 : 1)
            .help(Text(verbatim: banner.title))
    }

    /// What kind of line this is, for an eye that does not read it.
    @ViewBuilder
    private func mark(_ banner: CallBanner) -> some View {
        switch banner.state {
        // Red, as the menu bar icon is and for the same reason.
        case .recording: Circle().fill(skin == .techno ? techno.phosphor : AccentColor.transport(AccentColor.neutral)).frame(width: 9, height: 9)
        case .paused: symbol("pause.fill", faint)
        case .ending: symbol("phone.down", ink)
        case .saving: ProgressView().controlSize(.small)
            // The device's display is dark whatever the Mac's appearance.
            .environment(\.colorScheme, skin == .techno ? .dark : colorScheme)
        case .saved: symbol("checkmark", ink)
        case .asksForFolder, .waitsToMove: symbol("folder", ink)
        case .keptHere, .folderWasLate, .unsaved: symbol("exclamationmark.triangle.fill", .orange)
        }
    }

    private func symbol(_ name: String, _ color: Color) -> some View {
        Image(systemName: name).font(.system(size: 14, weight: skin == .techno ? .light : .medium)).foregroundStyle(color)
    }

    // MARK: Before a recording

    private func consent(_ engine: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: CallConsentWords.title).font(font(13, .semibold)).foregroundStyle(ink)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: CallConsentWords.detail).font(font(11)).foregroundStyle(faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 10) {
                Text(verbatim: CallConsentWords.sentence).font(font(12)).foregroundStyle(ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: copy) {
                    // Both words are laid out, so that the sentence does not wrap anew.
                    ZStack {
                        Text(verbatim: CallConsentWords.copy).opacity(copied ? 0 : 1).accessibilityHidden(copied)
                        Text(verbatim: CallConsentWords.copied).opacity(copied ? 1 : 0).accessibilityHidden(!copied)
                    }
                }
                .buttonStyle(buttonStyle)
                .fixedSize()
                .pointingHandCursor()
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ink.opacity(0.07)))
            Text(verbatim: engine).font(font(11)).foregroundStyle(faint)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button { answer(false) } label: { Text(verbatim: CallConsentWords.cancel) }
                    .buttonStyle(buttonStyle)
                    .pointingHandCursor()
                Button { answer(true) } label: { Text(verbatim: CallConsentWords.start) }
                    .buttonStyle(StartButtonStyle(foreground: skin == .techno ? techno.screen : Color(nsColor: .windowBackgroundColor), fill: ink))
                    .pointingHandCursor()
            }
        }
        .padding(16)
    }

    private func copy() {
        PasteService.copyToClipboard(CallConsentWords.sentence)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }
}

/// The overlay's own ✕, on the minimal strip.
private struct CloseMark: View {
    let label: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary.opacity(isHovering ? 1 : 0.6))
                .frame(width: 24, height: 24)
                .background(Circle().fill(.primary.opacity(isHovering ? 0.12 : 0)))
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: label))
        .accessibilityLabel(Text(verbatim: label))
        .pointingHandCursor { isHovering = $0 }
    }
}

/// The button that starts the recording: the notice's capsule, filled.
private struct StartButtonStyle: ButtonStyle {
    let foreground: Color
    let fill: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(fill.opacity(configuration.isPressed ? 0.7 : 0.9)))
            .contentShape(Capsule())
    }
}

// MARK: - Panel

/// The strip's window. It takes a click and never the keyboard or the front, as the overlay, and
/// is on every Space and over a full-screen app. Like the overlay it sets no `sharingType`, so
/// whoever sees the shared screen sees that the call is recorded, which the spec wants
/// (*Deliberately excluded*: windows hidden from screen sharing).
final class NotetakerStripPanel: NSPanel {
    private var hosting: NSHostingView<NotetakerStripView>?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: NotetakerStripView.width, height: 60),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        isReleasedWhenClosed = false
        // A notice's level and not the overlay's: macOS puts its notifications in the corner the
        // strip is in, at level 21 (macOS 27.0.1, 2026-12-16). Under them it is covered for a
        // few seconds; the overlay's 25 would cover them for as long as the call lasts.
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .fullScreenDisallowsTiling, .stationary, .ignoresCycle]
        // It is there for hours, so it can be dragged out of the way of what is under it.
        isMovableByWindowBackground = true
        hasShadow = true
    }

    func show(_ strip: NotetakerStrip, press: @escaping (CallBanner.Button) -> Void, answer: @escaping (Bool) -> Void) {
        let view = NotetakerStripView(strip: strip, press: press, answer: answer)
        if let hosting {
            hosting.rootView = view
        } else {
            let hosting = NSHostingView(rootView: view)
            // The window's frame is set here, from the content's own size.
            hosting.sizingOptions = [.intrinsicContentSize]
            contentView = hosting
            self.hosting = hosting
        }
        place()
        if !isVisible { orderFrontRegardless() }
    }

    /// As large as what it shows, where `OverlayPlacement.notetakerOrigin` has it. Not while the
    /// mouse is down on it: it may be on its way somewhere, and the next second places it.
    private func place() {
        if isVisible, NSEvent.pressedMouseButtons & 1 != 0, frame.contains(NSEvent.mouseLocation) { return }
        guard let content = contentView, let screen = ((isVisible ? self.screen : nil) ?? NSScreen.main)?.visibleFrame else { return }
        let size = content.fittingSize
        var reserved: CGRect?
        let geometry = AppSkin.current.overlayGeometry(showsTranscript: true)
        let saved = OverlayPlacement.decode(UserDefaults.standard.string(forKey: SettingsKeys.overlayOrigin) ?? "")
        if let overlay = OverlayPlacement.placement(saved: saved, geometry, screens: NSScreen.screens.map(\.visibleFrame),
                                                    main: NSScreen.main?.visibleFrame) {
            let host = NSScreen.screens.map(\.visibleFrame).first { $0.contains(overlay.strip) } ?? screen
            reserved = OverlayPlacement.reserved(overlay, geometry, noticeWidth: StatusOverlayPanel.panelWidth, in: host)
        }
        let onScreen = NSApp.windows.filter {
            $0.isVisible && ($0 is RecordingOverlayPanel || $0 is StatusOverlayPanel || $0 is HoldTipPanel || $0 is DirectRecordingPanelWindow)
        }.map(\.frame)
        let placed = NSRect(origin: OverlayPlacement.notetakerOrigin(size, in: screen, onScreen: onScreen, reserved: reserved,
                                                                     current: isVisible ? frame : nil), size: size)
        guard placed != frame else { return }
        let isResized = placed.size != frame.size
        setFrame(placed, display: true)
        // A clear window's shadow follows what is drawn, which exists only after a pass.
        if isResized { DispatchQueue.main.async { [weak self] in self?.invalidateShadow() } }
    }
}
