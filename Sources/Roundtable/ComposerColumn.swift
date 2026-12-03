import SwiftUI
import AppKit

/// The right column: whom a message goes to, the message field, run status and the
/// Send / Continue / Stop actions. Keyboard shortcuts live in Commands.swift; the buttons
/// here only show the glyphs.
struct ComposerColumn: View {
    @EnvironmentObject var o: Orchestrator
    @EnvironmentObject var ws: WindowState
    @AppStorage("composerMode") private var modeRaw = TurnMode.discuss.rawValue
    @FocusState private var fieldFocused: Bool

    private var mode: TurnMode { TurnMode(rawValue: modeRaw) ?? .discuss }
    private var hasRepo: Bool { o.repo != nil }

    var body: some View {
        VStack(spacing: 0) {
            HeaderBand {
                Text("Message")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink1)
                    .opacity(hasRepo ? 1 : 0.5)
                Spacer(minLength: 8)
                ModeSwitch(modeRaw: $modeRaw)
                    .opacity(hasRepo ? 1 : 0.5)
            }
            VStack(alignment: .leading, spacing: 10) {
                if mode == .edit { editNote }
                toRow
                if !mentionChips.isEmpty { chips }
                field
                if o.running && (!o.status.isEmpty || !o.queue.isEmpty) { runStatus }
                actions
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .opacity(hasRepo ? 1 : 0.5)
        }
        .background(Theme.composerBG)
        .disabled(!hasRepo)
        .onChange(of: fieldFocused) { _, focused in ws.fieldFocused = focused }
        .onChange(of: ws.focusRequest) { _, _ in fieldFocused = true }
        .onDisappear { ws.fieldFocused = false }
    }

    // MARK: Edit note

    private var editNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let e = o.graph.editor {
                Image(systemName: "pencil")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.ink1)
                Text("Edit mode: \(Text(e.agentName).fontWeight(.semibold).foregroundStyle(e.ink)) may edit .tex and .bib files; the others read. Each edit turn is compiled and committed under the model's name.")
                    .noteText()
            } else {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.danger)
                Text("Edit mode: no model may edit files. Select a block in the graph and tick May edit files.")
                    .noteText()
            }
        }
        .padding(10)
        .padding(.leading, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.noteBG)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.accent).frame(width: 2) }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }

    // MARK: To row and mention chips

    private var recipients: [Speaker] {
        ComposerActions.recipients(draft: ws.draft, youChildren: o.graph.youChildren)
    }

    private var toRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("To")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.ink3)
            let r = recipients
            if r.isEmpty {
                Text("No model gets your messages. Draw an arrow from You in the graph.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(ComposerActions.names(r))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Quick @mentions for the models that get the human's messages.
    private var mentionChips: [(tag: String, who: Speaker?)] {
        let kids = o.graph.youChildren
        return kids.map { ("@" + $0.agentName, Optional($0)) } + (kids.count > 1 ? [("@all", nil)] : [])
    }

    private var chips: some View {
        FlowLayout(spacing: 6) {
            ForEach(mentionChips, id: \.tag) { chip in
                Button {
                    // macOS 14's TextEditor has no cursor API, so a chip appends to the draft.
                    let d = ws.draft
                    ws.draft = d + (d.isEmpty || d.hasSuffix(" ") || d.hasSuffix("\n") ? "" : " ") + chip.tag + " "
                    fieldFocused = true
                } label: {
                    MentionChip(tag: chip.tag, who: chip.who)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Message field

    private var field: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $ws.draft)
                .font(.system(size: 13.5))
                .lineSpacing(3)
                .foregroundStyle(Theme.ink1)
                .scrollContentBackground(.hidden)
                .padding(10)
                .focusEffectDisabled()
                .focused($fieldFocused)
                .accessibilityLabel("Message")
            if ws.draft.isEmpty {
                // The text view indents its text by its 5 pt line fragment padding.
                Text(hasRepo ? "Write to the group. @Name addresses one model." : "Open a paper to start a discussion.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.ink3)
                    .padding(.leading, 15)
                    .padding(.trailing, 10)
                    .padding(.top, 10)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.fieldBG))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(fieldFocused ? Theme.fieldFocus : Theme.fieldBorder, lineWidth: fieldFocused ? 1.5 : 0.5))
        .frame(minHeight: 160, maxHeight: .infinity)
        .layoutPriority(1)
    }

    // MARK: Run status (the one place outside the graph; visible when the graph is hidden)

    private var runStatus: some View {
        let working = o.graph.ordered(o.status.keys.filter(\.isAgent))
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(working.prefix(3), id: \.self) { s in
                let line = "\(s.agentName): \(o.status[s] ?? "")"
                HStack(spacing: 7) {
                    PulseDot(color: s.ink)
                    Text(line)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help(line)
            }
            if working.count > 3 {
                Text("and \(working.count - 3) more")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink2)
                    .padding(.leading, 13)
            }
            if !o.queue.isEmpty {
                Text("Next: \(joinNames(o.queue.map(\.agentName)))")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        if o.running {
            Button { o.stop() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "stop.fill").font(.system(size: 11))
                    Text("Stop")
                    Spacer(minLength: 8)
                    Keycap(text: "⌘.")
                }
            }
            .buttonStyle(ComposerOutlineButtonStyle(
                height: 32, font: .system(size: 13, weight: .semibold), foreground: Theme.danger,
                fill: Theme.danger.opacity(0.10), hoverFill: Theme.danger.opacity(0.16),
                border: Theme.danger.opacity(0.40)))
        } else {
            VStack(spacing: 8) {
                Button { ComposerActions.send(o, ws, mode: mode) } label: {
                    HStack {
                        Text("Send")
                        Spacer(minLength: 8)
                        Keycap(text: "⌘↩")
                    }
                }
                .buttonStyle(PrimaryButtonStyle(height: 32))
                .disabled(!ComposerActions.canSend(o, ws))

                Button { o.continueDiscussion() } label: {
                    HStack {
                        Text("Continue")
                        Spacer(minLength: 8)
                        Keycap(text: "⇧⌘↩")
                    }
                }
                .buttonStyle(ComposerOutlineButtonStyle(
                    height: 28, font: .system(size: 12.5, weight: .medium), foreground: Theme.ink1,
                    fill: .clear, hoverFill: Theme.hairline, border: Theme.fieldBorder))
                .help("Let the models keep talking without a new message from you")
                .disabled(o.messages.isEmpty)
            }
        }
    }
}

// MARK: - Shared by the column and the Message menu

enum ComposerActions {
    /// Send is possible when the draft has text, no run is going and a paper is open.
    @MainActor static func canSend(_ o: Orchestrator, _ ws: WindowState) -> Bool {
        !ws.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !o.running && o.repo != nil
    }

    /// Sends the draft in `mode` and clears it.
    @MainActor static func send(_ o: Orchestrator, _ ws: WindowState, mode: TurnMode) {
        guard canSend(o, ws) else { return }
        o.send(ws.draft, mode: mode)
        ws.draft = ""
    }

    /// Who gets the draft, by the same rule as Orchestrator.send: the models @mentioned in it
    /// that are connected to You, otherwise (no mention, @all, @everyone, or only models
    /// outside the graph's reach) every model connected to You.
    @MainActor static func recipients(draft: String, youChildren kids: [Speaker]) -> [Speaker] {
        let ms = Orchestrator.mentions(in: draft)
        guard !ms.isEmpty, !ms.contains("all"), !ms.contains("everyone") else { return kids }
        let named = Orchestrator.mentionedModels(draft)
        let picked = kids.filter { named.contains($0) }
        return picked.isEmpty ? kids : picked
    }

    /// "Claude, Gemini and Qwen" with each name in its ink (12 medium) and the joins in ink2.
    static func names(_ xs: [Speaker]) -> AttributedString {
        var out = AttributedString()
        for (i, s) in xs.enumerated() {
            if i > 0 {
                var join = AttributedString(i == xs.count - 1 ? " and " : ", ")
                join.font = .system(size: 12)
                join.foregroundColor = Theme.ink2
                out += join
            }
            var name = AttributedString(s.agentName)
            name.font = .system(size: 12, weight: .medium)
            name.foregroundColor = s.ink
            out += name
        }
        return out
    }
}

// MARK: - Mode switch

/// Discuss | Edit. The thumb slides between the segments; the Edit thumb is a navy (light)
/// or chalk (dark) fill, so the edit cue carries no hue.
struct ModeSwitch: View {
    @Binding var modeRaw: String
    @Namespace private var thumb
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var mode: TurnMode { TurnMode(rawValue: modeRaw) ?? .discuss }

    var body: some View {
        HStack(spacing: 0) {
            segment(.discuss, symbol: "bubble.left.and.bubble.right", title: "Discuss")
            segment(.edit, symbol: "pencil", title: "Edit")
        }
        .padding(2)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.accent.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .fixedSize()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: modeRaw)
        .help("Discuss: models read only. Edit: the block marked May edit files edits .tex/.bib; the app compiles and commits.")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mode")
    }

    private func segment(_ m: TurnMode, symbol: String, title: String) -> some View {
        let on = mode == m
        return Button { modeRaw = m.rawValue } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 9)
            .frame(maxHeight: .infinity)
            .foregroundStyle(on ? (m == .edit ? Theme.onAccent : Theme.ink1) : Theme.ink2)
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(m == .edit ? Theme.accent : Theme.paperSurface)
                        .shadow(color: .black.opacity(m == .discuss ? 0.08 : 0), radius: 1, y: 1)
                        .matchedGeometryEffect(id: "thumb", in: thumb)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Pieces

private extension Text {
    /// Edit-note copy: 12 pt ink1 with 2 pt line spacing, wrapping.
    func noteText() -> some View {
        self.font(.system(size: 12))
            .foregroundStyle(Theme.ink1)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// An @mention chip: a 22 pt capsule in the model's ink ("@all" in ink2 with a hairline).
private struct MentionChip: View {
    let tag: String
    let who: Speaker?

    var body: some View {
        let ink = who?.ink ?? Theme.ink2
        Text(tag)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(ink)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(ink.opacity(0.07)))
            .overlay(Capsule().strokeBorder(who == nil ? Theme.hairline : ink.opacity(0.28), lineWidth: 0.5))
            .contentShape(Capsule())
    }
}

/// A 6 pt dot that pulses while a model works (static under Reduce Motion).
private struct PulseDot: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let p = reduceMotion ? 0.6 : 0.5 + 0.5 * sin(2 * .pi * t / 1.6)
            Circle().fill(color).frame(width: 6, height: 6).opacity(0.35 + 0.65 * p)
        }
        .frame(width: 6, height: 6)
        .accessibilityHidden(true)
    }
}

/// Full-width outlined button (Continue, Stop) with a hover fill.
private struct ComposerOutlineButtonStyle: ButtonStyle {
    var height: CGFloat
    var font: Font
    var foreground: Color
    var fill: Color
    var hoverFill: Color
    var border: Color

    func makeBody(configuration: Configuration) -> some View {
        OutlineBody(configuration: configuration, style: self)
    }

    private struct OutlineBody: View {
        let configuration: ButtonStyleConfiguration
        let style: ComposerOutlineButtonStyle
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            configuration.label
                .font(style.font)
                .foregroundStyle(style.foreground)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: style.height)
                .background(shape.fill(hovering && enabled ? style.hoverFill : style.fill))
                .overlay(shape.strokeBorder(style.border, lineWidth: 0.5))
                .contentShape(shape)
                .opacity(enabled ? (configuration.isPressed ? 0.85 : 1) : 0.35)
                .onHover { hovering = $0 }
        }
    }
}
