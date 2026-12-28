// SPDX-FileCopyrightText: 2026 Vladyslav Husakov
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import SpeechTextCore

// MARK: - The panel on a call's page

/// What AI made of the call, on its violet, so that nobody takes it for what was said; and how that
/// stands, with what can be done about it. Which of these it is, is `CallSummaryPanel`'s, in
/// SpeechTextCore. What the note has stays in sight until there is a new one.
struct CallSummaryCard: View {
    let note: CallPageNote
    let panel: CallSummaryPanel
    let replacesTheirs: Bool
    let summarize: () -> Void
    let openModels: () -> Void

    @AppStorage(SettingsKeys.callSummaryPrompt) private var stored = ""
    @State private var isEditing = false
    /// The prompt as it was left without *Save*: a click beside the popover closes it, and is to cost
    /// nobody their words.
    @State private var draft: String?
    @State private var isAsking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if note.hasSummary {
                CallSummarySections(note: note)
            } else {
                Text("Summary")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(MainColor.aiHeading)
                    .accessibilityAddTraits(.isHeader)
            }
            state
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(MainColor.aiSoft))
        .confirmationDialog("Replace this summary?", isPresented: $isAsking) {
            Button("Summarize Again", role: .destructive, action: summarize)
        } message: {
            Text("The new one takes the place of the summary and the action items, with every box you ticked and every word you changed in them.")
        }
    }

    @ViewBuilder
    private var state: some View {
        switch panel {
        case .waitsForTranscript:
            words(Text("Starts when the transcript is ready."))
            placeholder
        case .running(let progress):
            // One request says nothing of itself until it is answered.
            if let progress, progress.count > 1 {
                words(Text("Summarizing: step \(progress.done + 1) of \(progress.count)"))
                CallSummaryBar(share: Double(progress.done) / Double(progress.count)).padding(.vertical, 4)
            } else {
                words(Text("Summarizing…"))
            }
            if !note.hasSummary { placeholder }
        case .failed(let why):
            words(Text(note.hasSummary ? "A new summary couldn't be made." : "The summary couldn't be made.") + Text(verbatim: " " + why), color: MainColor.problem)
            buttons("Try Again")
        case .noModel(let why):
            words(Text(verbatim: why))
            row { Button("Choose a Model", action: openModels).buttonStyle(CallSummaryButtonStyle()).pointingHandCursor() }
        case .switchedOff:
            words(Text("Calls aren't summarized automatically. You can change that in Settings › Notetaker."))
            buttons("Summarize")
        case .notYet:
            words(Text("This call has no summary yet."))
            buttons("Summarize")
        case .made: buttons("Summarize Again")
        case .written: EmptyView()
        }
    }

    private func words(_ text: Text, color: Color = MainColor.ink2) -> some View {
        text.font(.system(size: 13)).foregroundStyle(color).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            .padding(.top, note.hasSummary ? 6 : 0)
    }

    /// Where the words will be.
    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach([0.9, 0.76, 0.58], id: \.self) { share in
                Capsule().fill(MainColor.ai.opacity(0.2)).frame(height: 8)
                    .containerRelativeWidth(share)
            }
        }
        .padding(.top, 4)
        .accessibilityHidden(true)
    }

    private func buttons(_ title: LocalizedStringKey) -> some View {
        row {
            Button(title, action: ask)
            Button("Edit Prompt…") { isEditing = true }
                .popover(isPresented: $isEditing, arrowEdge: .bottom) {
                    CallPromptEditor(draft: Binding { draft ?? CallSummarySettings { _ in stored }.prompt } set: { draft = $0 }, summarizeTitle: note.hasSummary ? "Summarize Again" : "Summarize") { summarizes in
                        stored = CallSummarySettings.stored(draft ?? stored)
                        (draft, isEditing) = (nil, false)
                        // Once the popover is gone: a question asked while it closes may not be shown.
                        if summarizes { DispatchQueue.main.async { ask() } }
                    }
                }
        }
        .buttonStyle(CallSummaryButtonStyle())
        .pointingHandCursor()
    }

    /// Side by side, or one under the other where the words are long.
    private func row(@ViewBuilder _ buttons: () -> some View) -> some View {
        FlowLayout(spacing: 6) { buttons() }.padding(.top, 4)
    }

    private func ask() { if replacesTheirs { isAsking = true } else { summarize() } }
}

private extension View {
    /// So much of the width there is.
    func containerRelativeWidth(_ share: CGFloat) -> some View {
        scaleEffect(x: share, anchor: .leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CallSummaryBar: View {
    let share: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(MainColor.ai.opacity(0.2))
                Capsule().fill(MainColor.ai).frame(width: max(4, proxy.size.width * share))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

/// A button on the violet panel: its words keep 4.5:1 there in both appearances.
private struct CallSummaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(MainColor.aiHeading)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(MainColor.ai.opacity(configuration.isPressed ? 0.24 : 0.12)))
            .contentShape(Capsule())
    }
}

// MARK: - The prompt

/// The one prompt for every call, open for editing. The form an answer has is the app's own and is not
/// shown here (`CallSummaryPrompt`).
struct CallPromptEditor: View {
    @Binding var draft: String
    let summarizeTitle: LocalizedStringKey
    /// Keeps what is typed, and has the call summarized with it where it says so.
    let save: (_ summarizes: Bool) -> Void

    private var isStandard: Bool { CallSummarySettings.stored(draft).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Summary prompt")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(MainColor.aiHeading)
                .accessibilityAddTraits(.isHeader)
            MainTextEditor(text: $draft, minHeight: 120, tint: MainColor.ai)
                .frame(maxHeight: 260)
                .accessibilityLabel("Summary prompt")
            Text("Used for every new call. Left empty, it's the default one.")
                .font(.system(size: 12))
                .foregroundStyle(MainColor.ink2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Restore Default") { draft = CallSummaryPrompt.standard }
                    .buttonStyle(SetupButtonStyle(kind: .secondary, height: 30))
                    .disabled(isStandard)
                Spacer(minLength: 12)
                Button("Save") { save(false) }
                    .buttonStyle(SetupButtonStyle(kind: .secondary, height: 30))
                Button(summarizeTitle) { save(true) }
                    .buttonStyle(SetupButtonStyle(kind: .primary, height: 30))
                    .environment(\.setupTint, .violet)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
        }
        .padding(16)
        .frame(minWidth: 440)
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - Settings

/// Settings › Notetaker: whether calls are summarized by themselves, and what is sent then, to whom.
struct CallSummaryRow: View {
    @AppStorage(SettingsKeys.callSummary) private var isAutomatic = true

    var body: some View {
        SettingsRow(title: "Summarize calls automatically",
                    detailText: Text(verbatim: CallSummaryModel.sent(CallSummaryModel.current(), isAutomatic: isAutomatic))) {
            SettingsSwitch(isOn: $isAutomatic)
        }
    }
}

/// The same for Settings › Privacy & Data.
struct CallSummariesSentRow: View {
    @AppStorage(SettingsKeys.callSummary) private var isAutomatic = true

    var body: some View {
        SettingsRow(title: "Call summaries", detailText: Text(verbatim: CallSummaryModel.sent(CallSummaryModel.current(), isAutomatic: isAutomatic)))
    }
}
