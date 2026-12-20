// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import SpeechTextCore

// MARK: - The page of one call

/// A call read in the app, in place of the list it was opened from: its recording to play, its
/// transcript, and its summary apart from that on AI Rewrite's violet. What there is to show, and
/// what is missing and why, is `CallPage`'s and what is heard `CallPlayer`'s, both in
/// SpeechTextCore.
///
/// The name and the player stay while the transcript scrolls under them, so that a recording can
/// be stopped from any line of it.
struct CallPageView: View {
    let model: CallPageModel
    let summaries: CallSummaries
    let page: CallPage
    /// Why nothing can be played now, a dictation or a call being recorded; nil when it can.
    var heldBack: Text?
    /// What its missing lines wait for, if any do.
    var wait: CallWaitNotice?
    let openNote: (URL) -> Void
    /// Where AI Rewrite's model is picked, which summarizes calls too.
    let openModels: () -> Void

    /// Counts the windows that came to the front: whether a summary can be made may have changed in
    /// Settings meanwhile, and nothing else says so.
    @State private var comingsToFront = 0

    /// The least width, the paddings taken off, that two columns are drawn in: less, and a line of
    /// the transcript is some forty letters long.
    private static let wide: CGFloat = 720

    var body: some View {
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 16) {
                CallPageHeader(page: page, note: model.note, close: model.close, openNote: openNote)
                content(width: min(proxy.size.width - 96, HomeView.columnWidth))
            }
            .frame(maxWidth: HomeView.columnWidth, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 48)
            .padding(.top, 26)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in comingsToFront += 1 }
    }

    @ViewBuilder
    private func content(width: CGFloat) -> some View {
        switch page.body {
        case .reading: CallLate(after: .milliseconds(400)) { MainEmptyNote { Text("Reading the note…") } }
        case .atWork: MainEmptyNote { atWork }
        case .trouble(let trouble): MainEmptyNote { self.trouble(trouble) }
        case .note(let note, let recording):
            if let notice = page.notice { MainEmptyNote { trouble(notice) } }
            wait
            CallRecordingCard(model: model, recording: recording, heldBack: heldBack)
            let canPlay = if case .there = recording { heldBack == nil } else { false }
            let _ = comingsToFront
            let summary = summaries.panel(for: note).map { panel in
                CallSummaryCard(note: note, panel: panel, replacesTheirs: summaries.replacesTheirs(in: note), summarize: { summaries.make(of: note) }, openModels: openModels)
            }
            if let summary, width >= Self.wide {
                HStack(alignment: .top, spacing: 20) {
                    ScrollView { summary.padding(.bottom, 24) }
                        .frame(width: (width - 20) / 2.2)
                    CallTranscript(model: model, note: note, canPlay: canPlay, summary: nil, isWaiting: wait != nil)
                }
            } else {
                CallTranscript(model: model, note: note, canPlay: canPlay, summary: summary, isWaiting: wait != nil)
            }
        }
    }

    @ViewBuilder
    private var atWork: some View {
        switch page.state {
        case .recording, .paused: Text("This call is being recorded. Its transcript and recording will be here once it's saved.")
        case .unsaved: Text(verbatim: page.state.meaning ?? "")
        default: Text("This call is being saved. Its transcript and recording will be here in a moment.")
        }
    }

    @ViewBuilder
    private func trouble(_ trouble: CallPage.Trouble) -> some View {
        switch trouble {
        case .gone: Text("This call's note isn't where it was. It may have been moved, renamed, or deleted.")
        case .silent: Text("Your notes folder is taking too long to answer. The note is read again once it does.")
        case .unreadable: Text("SpeechText can't read this call's note.")
        case .notDownloaded:
            Text("This call's note isn't downloaded to this Mac.")
            if let note = page.note { CallDownloadButton(model: model, file: note) }
        }
    }
}

/// Said only once something has kept the person waiting: most of it is over before a word is read.
private struct CallLate<Words: View>: View {
    let after: Duration
    @ViewBuilder let words: () -> Words
    @State private var isLate = false

    var body: some View {
        Group { if isLate { words() } else { Color.clear.frame(height: 0) } }
            .task {
                try? await Task.sleep(for: after)
                isLate = true
            }
    }
}

// MARK: - The header

private struct CallPageHeader: View {
    let page: CallPage
    let note: URL?
    let close: () -> Void
    let openNote: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: close) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                    Text("All calls")
                }
                .font(.system(size: 13))
                .foregroundStyle(MainColor.ink2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .keyboardShortcut("[", modifiers: .command)
            HStack(spacing: 16) {
                // A long name takes a line of its own before it is cut.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        name.lineLimit(1).fixedSize()
                        facts
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        name.lineLimit(2)
                        facts
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let note { buttons(note) }
            }
        }
    }

    private var name: some View {
        Text(verbatim: page.name)
            .font(.system(size: 28, weight: .bold))
            .tracking(-0.9)
            .foregroundStyle(MainColor.ink)
            .accessibilityAddTraits(.isHeader)
    }

    private var facts: some View {
        HStack(spacing: 8) {
            Text(verbatim: page.when())
                .font(.system(size: 13))
                .foregroundStyle(MainColor.ink2)
                .monospacedDigit()
                .fixedSize()
            if let time = page.inHand?.banner.time {
                // As in the list's own row.
                if page.state == .recording { Circle().fill(AccentColor.transport(AccentColor.neutral)).frame(width: 8, height: 8) }
                Text(verbatim: time)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(MainColor.ink)
                    .monospacedDigit()
                    .fixedSize()
            }
            if page.isWaiting { HomeTag(title: "Kept on this Mac", tint: .neutral) }
            if page.state != .final {
                HomeTag(symbol: page.state == .paused ? "pause.fill" : nil, verbatim: page.state.title,
                        tint: [.unfinished, .unsaved].contains(page.state) ? .problem : .neutral)
                    .help(Text(verbatim: page.state.meaning ?? ""))
            }
        }
    }

    private func buttons(_ note: URL) -> some View {
        HStack(spacing: 8) {
            Button("Open Note") { openNote(note) }
                .buttonStyle(SetupButtonStyle(kind: .secondary, height: 30))
                .pointingHandCursor()
            Menu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([note]) }
            } label: {
                Label("More actions", systemImage: "ellipsis").labelStyle(.iconOnly)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(SetupButtonStyle(kind: .secondary, height: 30))
            .pointingHandCursor()
        }
        .fixedSize()
    }
}

// MARK: - The recording

/// The player, or in its place why there is none.
private struct CallRecordingCard: View {
    let model: CallPageModel
    let recording: CallRecording
    let heldBack: Text?

    var body: some View {
        Group {
            switch recording {
            case .there: CallPlayerBar(model: model, player: model.player, heldBack: heldBack)
            case .notDownloaded(let file):
                HStack(spacing: 12) {
                    Text("The recording isn't downloaded to this Mac.")
                    CallDownloadButton(model: model, file: file)
                }
            case .missing: Text("The recording isn't where the note says it is.")
            case .unplayable: Text("This Mac can't play the recording.")
            case .notKept: Text("The recording of this call wasn't kept.")
            case .notYet: Text("There's no recording in this note yet.")
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(MainColor.ink2)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(MainColor.panel))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(MainColor.panelBorder, lineWidth: 1))
    }
}

/// Fetches a file a cloud keeps, and says how that went.
private struct CallDownloadButton: View {
    let model: CallPageModel
    let file: URL

    var body: some View {
        if model.fetching.contains(file) {
            Text("Downloading…")
        } else {
            HStack(spacing: 10) {
                if model.notFetched.contains(file) { Text("It couldn't be downloaded.").foregroundStyle(MainColor.problem) }
                Button("Download") { model.fetch(file) }
                    .buttonStyle(SetupButtonStyle(kind: .secondary, height: 28))
                    .pointingHandCursor()
            }
        }
    }
}

private struct CallPlayerBar: View {
    let model: CallPageModel
    @Bindable var player: CallPlayer
    let heldBack: Text?
    /// Where the pointer has the line while it is dragged: the sound moves once it is let go, and a
    /// drag that is called off gives the clock back to it.
    @GestureState private var dragged: TimeInterval?
    @Environment(\.setupTint) private var tint

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                Button { model.press() } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                        // A triangle's middle is not its box's.
                        .offset(x: isPlaying ? 0 : 1)
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(tint.primary).overlay(Circle().fill(SetupButtonStyle.sheen)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor(enabled: model.canPress)
                .disabled(!model.canPress)
                .opacity(model.canPress ? 1 : 0.4)
                .help(heldBack ?? Text(verbatim: ""))
                .accessibilityLabel(isPlaying ? Text("Pause") : Text("Play"))
                clock(dragged ?? player.time)
                CallWaveformView(waveform: model.waveform, time: dragged ?? player.time, length: player.length, dragged: $dragged, move: model.move(to:))
                clock(player.length)
                Button { player.speed = player.speed.next } label: {
                    Text(verbatim: player.speed.title).frame(minWidth: 28)
                }
                .buttonStyle(SetupButtonStyle(kind: .secondary, height: 28))
                .pointingHandCursor()
                .help("Playback speed")
                .accessibilityLabel(Text("Playback speed"))
                .accessibilityValue(Text(verbatim: player.speed.title))
            }
            if player.state == .starting { CallLate(after: .seconds(1)) { Text("Waiting for your Mac's sound output…") } }
            if player.failed { Text("The recording couldn't be played. Check your Mac's sound output.").foregroundStyle(MainColor.problem) }
        }
    }

    /// From the press on: what the button does while the output is waited for is to call it off.
    private var isPlaying: Bool { player.state != .paused }

    private func clock(_ time: TimeInterval) -> some View {
        Text(verbatim: playedTime(time))
            .font(.system(size: 12.5))
            .monospacedDigit()
            .foregroundStyle(MainColor.ink2)
            .fixedSize()
            .accessibilityLabel(Text(verbatim: spokenTime(time)))
    }
}

/// The recording from end to end, the user above the line and the others below it, and the place in
/// it, which a click or a drag moves.
private struct CallWaveformView: View {
    let waveform: CallWaveform?
    let time: TimeInterval
    let length: TimeInterval
    let dragged: GestureState<TimeInterval?>
    let move: (TimeInterval) -> Void

    /// How far VoiceOver moves at a time, in seconds.
    private static let step = 10.0

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1), at = width * CallWaveform.share(of: time, in: length)
            ZStack(alignment: .leading) {
                CallWaveformBars(waveform: waveform).opacity(0.35)
                CallWaveformBars(waveform: waveform).mask(alignment: .leading) { Rectangle().frame(width: at) }
                Rectangle().fill(MainColor.ink).frame(width: 1.5).offset(x: min(at, width - 1.5))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating(dragged) { drag, dragged, _ in dragged = CallWaveform.time(at: drag.location.x / width, in: length) }
                .onEnded { move(CallWaveform.time(at: $0.location.x / width, in: length)) })
        }
        .frame(height: 46)
        .accessibilityRepresentation {
            Slider(value: Binding { time } set: { move($0) }, in: 0...max(length, Self.step), step: Self.step) { Text("Position in the recording") }
                .accessibilityValue(Text(verbatim: spokenTime(time)))
        }
    }
}

/// The bars alone, apart from the place in them: drawn when the recording has been read and not
/// each time it has moved on. A flat line until then.
private struct CallWaveformBars: View {
    let waveform: CallWaveform?

    var body: some View {
        Canvas { context, size in
            let pitch: CGFloat = 4, bar: CGFloat = 2.4, middle = size.height / 2
            let count = Int(size.width / pitch)
            let bars = waveform?.bars(count) ?? []
            var (mine, theirs) = (Path(), Path())
            for index in 0..<count {
                let x = CGFloat(index) * pitch, loud = index < bars.count ? bars[index] : nil
                let up = max(1, (loud?.microphone ?? 0) * (middle - 2)), down = max(1, (loud?.call ?? 0) * (middle - 2))
                mine.addRoundedRect(in: CGRect(x: x, y: middle - 1 - up, width: bar, height: up), cornerSize: CGSize(width: 1, height: 1))
                theirs.addRoundedRect(in: CGRect(x: x, y: middle + 1, width: bar, height: down), cornerSize: CGSize(width: 1, height: 1))
            }
            context.fill(mine, with: .color(MainColor.mine))
            context.fill(theirs, with: .color(MainColor.theirs))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - The summary

/// The note's two sections that AI writes, in its violet panel (`CallSummaryCard`).
struct CallSummarySections: View {
    let note: CallPageNote

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !note.summary.isEmpty {
                title("Summary", size: 15)
                blocks(note.summary)
            }
            if !note.actionItems.isEmpty {
                title("Action items", size: note.summary.isEmpty ? 15 : 13)
                    .padding(.top, note.summary.isEmpty ? 0 : 6)
                blocks(note.actionItems)
            }
        }
    }

    private func title(_ words: LocalizedStringKey, size: CGFloat) -> some View {
        Text(words)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(MainColor.aiHeading)
            .accessibilityAddTraits(.isHeader)
    }

    /// Lazy, since a hand or a model may have left any number of pieces. Each section has a stack of its
    /// own: in one, two pieces with the same number are taken for the same piece, and one is not drawn.
    private func blocks(_ blocks: [NoteBlock]) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    switch block.kind {
                    case .paragraph, .heading: EmptyView()
                    case .item(let mark): Text(verbatim: mark).foregroundStyle(MainColor.ink2)
                    case .task(let isDone):
                        Image(systemName: isDone ? "checkmark.square.fill" : "square").foregroundStyle(MainColor.ink2)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(block.text)
                            .fontWeight(block.kind == .heading ? .semibold : .regular)
                            .foregroundStyle(MainColor.ink)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                        if block.isCut { CallCutMark() }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 13.5))
                .padding(.leading, CGFloat(block.level) * 16)
                // Text that can be selected is left out when children are combined.
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(block.kind == .heading ? .isHeader : .isStaticText)
                .accessibilityLabel(Text(block.text))
                .accessibilityValue(value(of: block.kind))
            }
        }
    }

    private func value(of kind: NoteBlock.Kind) -> Text {
        switch kind {
        case .task(isDone: true): Text("Checked")
        case .task(isDone: false): Text("Not checked")
        default: Text(verbatim: "")
        }
    }
}

/// Under a text that was cut (`CallPageNote.Line.isCut`).
private struct CallCutMark: View {
    var body: some View { Text("The rest is in the note.").font(.system(size: 12)).foregroundStyle(MainColor.ink2) }
}

// MARK: - The transcript

private struct CallTranscript: View {
    let model: CallPageModel
    let note: CallPageNote
    let canPlay: Bool
    /// In a narrow window the summary is above the lines and scrolls away with the title; beside
    /// them, the title stays.
    let summary: CallSummaryCard?
    /// Whether lines of it may still come, as `CallWaitNotice` says over them.
    let isWaiting: Bool
    /// Whether the line being said is on the screen.
    @State private var isSaidInView = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { scroller in
            VStack(alignment: .leading, spacing: 6) {
                if summary == nil { title }
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if let summary {
                            summary.padding(.bottom, 10)
                            title
                        }
                        if note.lines.isEmpty {
                            MainEmptyNote {
                                note.isNotTranscribed && !isWaiting ? Text("This call has no transcript: no speech engine could be used for it. You pick the engine for calls in Settings › Notetaker.")
                                    : Text("No transcript in this note yet.")
                            }
                        }
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(note.lines) { line in
                                CallLineRow(model: model, line: line, isSaid: model.said == line.said.time, canPlay: canPlay, isInView: $isSaidInView)
                            }
                        }
                    }
                    .padding(.bottom, 32)
                }
            }
            .onChange(of: model.said) { keepInView(scroller) }
            // Played again from out of sight. Scrolled back to, it is where the person put it.
            .onChange(of: model.isFollowing) { if !isSaidInView { keepInView(scroller) } }
        }
        // What a person scrolls, and nothing the page scrolls by itself. The line's own place is
        // known once the page has been laid out again.
        .onReceive(NotificationCenter.default.publisher(for: NSScrollView.didLiveScrollNotification)) { _ in
            DispatchQueue.main.async { model.scrolled(isSaidInView: isSaidInView) }
        }
    }

    private var title: some View {
        MainSectionHeader("Transcript") { if !note.lines.isEmpty { CallCopyButton(note: note) } }
    }

    private func keepInView(_ scroller: ScrollViewProxy) {
        guard model.isFollowing, let said = model.said, let line = note.lines.first(where: { $0.said.time == said }) else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { scroller.scrollTo(line.id, anchor: UnitPoint(x: 0.5, y: 0.4)) }
    }
}

/// Apart from the lines, since it makes the text of them all each time it is drawn.
private struct CallCopyButton: View {
    let note: CallPageNote
    @State private var copied = false

    var body: some View { HomeCopyButton(text: note.transcript, title: "Copy", copied: $copied).fixedSize() }
}

private struct CallLineRow: View {
    let model: CallPageModel
    let line: CallPageNote.Line
    /// Handed over and not asked for here: a row that asked the model itself would be drawn anew at
    /// every new line, and so is only the one that gets the mark and the one that loses it.
    let isSaid: Bool
    let canPlay: Bool
    @Binding var isInView: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if canPlay {
                Button { model.play(from: line) } label: { time.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
            } else {
                time
            }
            VStack(alignment: .leading, spacing: 2) {
                if let speaker = line.speaker {
                    Text(verbatim: speaker)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(line.isMine ? MainColor.mine : MainColor.theirs)
                }
                Text(verbatim: line.text)
                    .font(.system(size: 13.5))
                    .foregroundStyle(MainColor.ink)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                if let translation = line.translation, !translation.isEmpty {
                    Text(verbatim: translation)
                        .font(.system(size: 13))
                        .foregroundStyle(MainColor.ink2)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                }
                if line.isCut { CallCutMark() }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isSaid ? MainColor.phosphorSoft : .clear))
        .onGeometryChange(for: Bool.self) { row in
            isSaid && row.bounds(of: .scrollView)?.intersects(CGRect(origin: .zero, size: row.size)) == true
        } action: { if isSaid { isInView = $0 } }
        .onDisappear { if isSaid { isInView = false } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: line.spoken))
        .accessibilityAddTraits(canPlay ? .isButton : .isStaticText)
        .accessibilityAddTraits(isSaid ? .isSelected : [])
        .accessibilityHint(canPlay ? Text("Plays from here") : Text(verbatim: ""))
        .accessibilityAction { if canPlay { model.play(from: line) } }
    }

    private var time: some View {
        Text(verbatim: playedTime(TimeInterval(line.said.time)))
            .font(.system(size: 12))
            .monospacedDigit()
            .foregroundStyle(MainColor.ink2)
            .frame(width: 50, alignment: .leading)
    }
}
