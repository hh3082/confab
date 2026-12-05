import SwiftUI
import AppKit

/// The right column: whom a message goes to, the message field, run status and the
/// Send / Continue / Stop actions. Keyboard shortcuts live in Commands.swift; the buttons
/// here only show the glyphs.
struct ComposerColumn: View {
    @EnvironmentObject var o: Orchestrator
    @EnvironmentObject var ws: WindowState

    private var mode: TurnMode { ws.mode }
    private var hasRepo: Bool { o.repo != nil }

    var body: some View {
        VStack(spacing: 0) {
            HeaderBand {
                Text("Message")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink1)
                    .opacity(hasRepo ? 1 : 0.5)
                Spacer(minLength: 8)
                ModeSwitch(modeRaw: Binding(get: { ws.mode.rawValue },
                                            set: { ws.mode = TurnMode(rawValue: $0) ?? .discuss }))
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
                    // A chip appends to the draft; the field puts the cursor after it.
                    let d = ws.draft
                    ws.draft = d + (d.isEmpty || d.hasSuffix(" ") || d.hasSuffix("\n") ? "" : " ") + chip.tag + " "
                    ws.focusRequest += 1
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
            MessageField(text: $ws.draft, focused: $ws.fieldFocused, focusRequest: ws.focusRequest)
            if ws.draft.isEmpty {
                // Inset by the same amounts as the typed text: the container inset, plus the
                // line fragment padding at each side.
                Text(hasRepo ? "Write to the group. @Name addresses one model." : "Open a paper to start a discussion.")
                    .font(.system(size: MessageField.fontSize))
                    .lineSpacing(MessageField.lineSpacing)
                    .foregroundStyle(Theme.ink3)
                    .padding(.horizontal, MessageField.inset + MessageField.linePadding)
                    .padding(.top, MessageField.inset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.fieldBG))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(ws.fieldFocused ? Theme.fieldFocus : Theme.fieldBorder, lineWidth: ws.fieldFocused ? 1.5 : 0.5))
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
            Button { ComposerActions.stop(o) } label: {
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

                Button { ComposerActions.continueDiscussion(o) } label: {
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
        if o.send(ws.draft, mode: mode) { ws.draft = "" }   // kept when the send was refused
    }

    /// Continue needs a discussion to continue and no run going.
    @MainActor static func continueDiscussion(_ o: Orchestrator) {
        guard !o.messages.isEmpty, !o.running else { return }
        o.continueDiscussion()
    }

    /// Stop acts only while a run is going.
    @MainActor static func stop(_ o: Orchestrator) {
        guard o.running else { return }
        o.stop()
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

// MARK: - Message field

/// The message field: an NSTextView in a scroll view. SwiftUI's TextEditor follows the
/// system's smart quotes, smart dashes and text replacements, which rewrite typed LaTeX
/// (`$f'(x)$`, `--`); this field turns those off, with spelling correction and data
/// detection, so the draft is exactly what was typed.
private struct MessageField: NSViewRepresentable {
    @Binding var text: String
    /// Mirrors whether the text view is its window's first responder.
    @Binding var focused: Bool
    /// The field takes focus each time this changes (ws.focusRequest).
    var focusRequest: Int

    static let fontSize: CGFloat = 13.5
    static let lineSpacing: CGFloat = 3
    /// From the field's edges to the text container.
    static let inset: CGFloat = 10
    /// The text container's line fragment padding, at each side of every line.
    static let linePadding: CGFloat = 5

    /// SF Pro 13.5 in ink1 with 3 pt line spacing.
    @MainActor static var attributes: [NSAttributedString.Key: Any] {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = lineSpacing
        return [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor(Theme.ink1), .paragraphStyle: para]
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = FieldScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        // Keep the scroller clear of the field's rounded corners.
        scroll.scrollerInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        scroll.focusRingType = .none

        let tv = FieldTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.smartInsertDeleteEnabled = false   // no spaces added or removed around pasted text
        tv.inlinePredictionType = .no         // accepted predictions would insert text into LaTeX
        if #available(macOS 15, *) { tv.mathExpressionCompletionType = .no }
        tv.drawsBackground = false
        tv.focusRingType = .none
        let attrs = MessageField.attributes
        tv.font = attrs[.font] as? NSFont
        tv.textColor = attrs[.foregroundColor] as? NSColor
        tv.insertionPointColor = NSColor(Theme.ink1)
        tv.defaultParagraphStyle = attrs[.paragraphStyle] as? NSParagraphStyle
        tv.typingAttributes = attrs
        tv.textContainerInset = NSSize(width: MessageField.inset, height: MessageField.inset)
        tv.textContainer?.lineFragmentPadding = MessageField.linePadding
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.setAccessibilityLabel("Message")
        tv.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attrs))
        tv.delegate = context.coordinator
        tv.textStorage?.delegate = context.coordinator
        let c = context.coordinator
        tv.onFocusChange = { [weak c] in c?.focusChanged() }
        c.textView = tv
        scroll.documentView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard let tv = scroll.documentView as? FieldTextView else { return }
        let enabled = context.environment.isEnabled
        if tv.isEditable != enabled {
            tv.isEditable = enabled
            tv.isSelectable = enabled
            if !enabled, tv.window?.firstResponder === tv { tv.window?.makeFirstResponder(nil) }
        }
        // The draft changed elsewhere (Send cleared it, a chip appended to it).
        if tv.string != text { c.apply(text, to: tv) }
        if focusRequest != c.lastFocusRequest {
            c.lastFocusRequest = focusRequest
            if enabled {
                DispatchQueue.main.async { [weak tv] in
                    guard let tv, tv.isEditable, let w = tv.window else { return }
                    w.makeFirstResponder(tv)
                }
            }
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        (scroll.documentView as? FieldTextView)?.onFocusChange = nil
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var parent: MessageField
        var lastFocusRequest: Int
        weak var textView: FieldTextView?
        /// The field's own undo history, so that it can be cleared when the draft changes
        /// from outside without touching the window's other undo actions.
        private let undo = UndoManager()
        /// True while a draft set from outside is written into the text view, so that the
        /// edit is not written back to the binding.
        private var applying = false

        init(_ parent: MessageField) {
            self.parent = parent
            self.lastFocusRequest = parent.focusRequest
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        /// Every change to the characters (typing, paste, drop, undo and redo) updates the
        /// draft. The storage is watched because undo posted no text-did-change notification
        /// in an offscreen test.
        nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                     range editedRange: NSRange, changeInLength delta: Int) {
            guard editedMask.contains(.editedCharacters) else { return }
            MainActor.assumeIsolated {
                guard !applying else { return }
                parent.text = textStorage.string
            }
        }

        /// Called when the text view gains or loses first responder or changes window. The
        /// binding is written on the next turn of the run loop, so that a focus change made
        /// during a view update does not publish from inside it.
        func focusChanged() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let tv = self.textView
                let f = tv?.window != nil && tv?.window?.firstResponder === tv
                if self.parent.focused != f { self.parent.focused = f }
            }
        }

        /// Writes a draft set from outside into the text view and puts the cursor at its end.
        /// The field's undo history is cleared, because its entries refer to ranges in the
        /// old text.
        func apply(_ new: String, to tv: NSTextView) {
            guard let storage = tv.textStorage else { return }
            applying = true
            defer { applying = false }
            if tv.hasMarkedText() { tv.unmarkText() }
            tv.breakUndoCoalescing()
            storage.setAttributedString(NSAttributedString(string: new, attributes: MessageField.attributes))
            undo.removeAllActions()
            let end = NSRange(location: (new as NSString).length, length: 0)
            tv.setSelectedRange(end)
            tv.scrollRangeToVisible(end)
        }
    }
}

/// Reports first-responder changes to the coordinator.
private final class FieldTextView: NSTextView {
    var onFocusChange: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?() }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?() }
        return ok
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onFocusChange?()
    }
}

/// Keeps the text view at least as tall as the visible area, so a click anywhere in the
/// field (also below the last line) places the cursor.
private final class FieldScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let tv = documentView as? NSTextView else { return }
        let h = contentSize.height
        if tv.minSize.height != h {
            tv.minSize = NSSize(width: 0, height: h)
            tv.sizeToFit()
        }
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
