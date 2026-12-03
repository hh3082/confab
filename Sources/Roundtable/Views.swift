import SwiftUI
import AppKit

/// The discussion: a header band, the banner, and the messages in a centered reading column.
struct TranscriptColumn: View {
    @EnvironmentObject var o: Orchestrator
    @EnvironmentObject var ws: WindowState
    @AppStorage("textSize") private var textSize = 14.0
    @AppStorage("dimEarlier") private var dimEarlier = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Whether the bottom sentinel is on screen (scroll follow and the "Latest" capsule).
    @State private var atBottom = true

    var body: some View {
        VStack(spacing: 0) {
            header
            if let b = o.banner {
                TranscriptBanner(text: b) { o.banner = nil }
            }
            if o.repo == nil {
                noRepo
            } else {
                reading
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.paperBG)
    }

    // MARK: Header

    private var header: some View {
        HeaderBand {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("Discussion")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink1)
                if o.repo != nil {
                    let n = o.messages.count
                    Text("· \(n) \(n == 1 ? "message" : "messages")")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink2)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if o.repo != nil {
                Button { o.revealDiscussion() } label: {
                    Label("Show DISCUSSION.md", systemImage: "doc.plaintext")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12))
                .foregroundStyle(Theme.ink2)
                .lineLimit(1)
            }
        }
    }

    // MARK: Empty state without a paper

    private var noRepo: some View {
        VStack(spacing: 14) {
            if let icon = NSApplication.shared.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
            }
            Text("Open the folder of a paper (a git clone of your Overleaf project).")
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink2)
                .multilineTextAlignment(.center)
            // No keyboard shortcut here: ⌘O belongs to the File menu.
            Button("Open Paper…") { o.chooseProject() }
                .buttonStyle(PrimaryButtonStyle())
                .frame(width: 180)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Reading column

    /// Text size, clamped to the supported range.
    private var size: Double { min(max(textSize, 12), 18) }
    /// About 90 characters of New York per line at any text size.
    private var measure: CGFloat { 600 * size / 14 }

    private var reading: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if o.messages.isEmpty {
                        Text("No discussion yet. Your message goes to the models connected to You in the graph on the left; @Name sends it to one of them.")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 30)
                    }
                    let current = currentIDs
                    ForEach(o.messages) { m in
                        MessageRow(message: m, dimmed: dimEarlier && !current.contains(m.id))
                            .id(m.id)
                    }
                    // Tall enough that one streamed update cannot push it off screen by itself.
                    Color.clear
                        .frame(height: 32)
                        .id("bottom")
                        .onAppear { atBottom = true }
                        .onDisappear { atBottom = false }
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: measure + 14)
                .padding(.horizontal, 28)
                .padding(.top, 18)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .overlay(alignment: .bottom) {
                ZStack {
                    if !atBottom && !o.messages.isEmpty {
                        LatestCapsule { jumpToLatest(proxy) }
                            .padding(.bottom, 14)
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: atBottom)
            }
            .onChange(of: o.messages.count) { _, _ in
                guard atBottom else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            .onChange(of: o.messages.last?.text) { _, _ in
                guard atBottom else { return }
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: ws.jumpRequest) { _, _ in jumpToLatest(proxy) }
            .onChange(of: o.repo) { _, _ in
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private func jumpToLatest(_ proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }
}

extension TranscriptColumn {
    /// Messages shown at full opacity: the newest one and any still streaming
    /// (models briefed in parallel stream side by side). Everything earlier is dimmed.
    var currentIDs: Set<ChatMessage.ID> {
        var ids = Set(o.messages.filter(\.isStreaming).map(\.id))
        if let last = o.messages.last { ids.insert(last.id) }
        return ids
    }
}

// MARK: - Rows

/// One message: an agent row (speaker rule, header, body), the human card, or a system line.
struct MessageRow: View {
    @EnvironmentObject var o: Orchestrator
    let message: ChatMessage
    /// Earlier messages are dimmed when "Dim Earlier Messages" is on.
    var dimmed = false
    @AppStorage("textSize") private var textSize = 14.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var showSource = false

    /// Dimmed and not hovered: hovering restores full opacity for reading.
    private var faded: Bool { dimmed && !hovering }
    /// Body and rule drop to 0.70 and the header to 0.92, so every color stays at 4.5:1 or more.
    private var bodyOpacity: Double { faded ? 0.70 : 1 }
    private var headerOpacity: Double { faded ? 0.92 : 1 }
    private var size: Double { min(max(textSize, 12), 18) }
    /// Opacity changes fade over 0.15 s (none under Reduce Motion); scoped to opacity only.
    private var fade: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.15) }

    var body: some View {
        row
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .contextMenu {
                Button("Copy Message Source") { copySource() }
            }
            .accessibilityAction(named: "Copy Message Source") { copySource() }
            .accessibilityAction(named: showSource ? "Hide Source" : "Show Source") { showSource.toggle() }
    }

    @ViewBuilder private var row: some View {
        switch message.speaker {
        case .system: systemRow
        case .human: humanCard
        default: agentRow
        }
    }

    // MARK: Agent row

    private var agentRow: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(message.speaker.ink)
                .frame(width: 2)
                .animation(fade) { $0.opacity(bodyOpacity) }
            VStack(alignment: .leading, spacing: 6) {
                header.animation(fade) { $0.opacity(headerOpacity) }
                messageBody.animation(fade) { $0.opacity(bodyOpacity) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // The rule runs the full height of the message.
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    // MARK: Human card

    private var humanCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            header.animation(fade) { $0.opacity(headerOpacity) }
            messageBody.animation(fade) { $0.opacity(bodyOpacity) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .background {
            // The 3 pt rule is clipped by the card, so its outer corners follow the card's radius 8.
            ZStack(alignment: .leading) {
                Theme.paperSurface
                Speaker.human.ink
                    .frame(width: 3)
                    .animation(fade) { $0.opacity(bodyOpacity) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }

    // MARK: System line

    private var systemRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: message.isError ? "exclamationmark.triangle.fill" : "gearshape")
                .font(.system(size: 10))
                .foregroundStyle(message.isError ? Theme.danger : Theme.ink3)
            Text(showSource ? message.text : systemText)
                .font(.system(size: showSource ? 12 : 11, design: .monospaced))
                .foregroundStyle(message.isError ? Theme.danger : Theme.ink2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let sha = message.commitSHA {
                Button("Revert \(sha)") { o.revert(sha) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(o.running)
            }
        }
        .padding(.leading, 14)
        // System lines are ink2 already; 0.92 keeps them at 4.5:1 or more when dimmed.
        .animation(fade) { $0.opacity(headerOpacity) }
        .accessibilityElement(children: .contain)
    }

    /// The system text without its warning-sign prefix ("⚠️ " is two Characters).
    private var systemText: String {
        let warn = "⚠️ "
        return message.text.hasPrefix(warn) ? String(message.text.dropFirst(warn.count)) : message.text
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(message.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(message.speaker.ink)
                .lineLimit(1)
            if message.isStreaming {
                StreamingDot(color: message.speaker.ink)
                    .accessibilityHidden(true)
            }
            if message.mode == .edit {
                EditBadge()
            }
            if let h = handoffText {
                Text(h.styled)
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                    .help(h.plain)
            }
            Spacer(minLength: 8)
            hoverActions
            Text(timeLabel)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Theme.ink3)
                .lineLimit(1)
                .help(message.date.formatted(date: .complete, time: .shortened))
        }
    }

    /// "Copy" and "Source", shown on hover ("Source" stays while the source is shown).
    private var hoverActions: some View {
        let visible = hovering || showSource
        return HStack(spacing: 10) {
            Button("Copy") { copySource() }
            Button("Source") { showSource.toggle() }
                .foregroundStyle(showSource ? Theme.ink1 : Theme.ink2)
        }
        .buttonStyle(.borderless)
        .font(.system(size: 11))
        .foregroundStyle(Theme.ink2)
        .lineLimit(1)
        .animation(fade) { $0.opacity(visible ? 1 : 0) }
        .allowsHitTesting(visible)
        // The row's accessibility actions cover both.
        .accessibilityHidden(true)
    }

    /// "11:32" today, "Dec 2, 11:32" otherwise (with the year when it is not this year).
    private var timeLabel: String {
        let cal = Calendar.current
        if cal.isDateInToday(message.date) { return RowTime.today.string(from: message.date) }
        if cal.isDate(message.date, equalTo: Date(), toGranularity: .year) {
            return RowTime.thisYear.string(from: message.date)
        }
        return RowTime.otherYear.string(from: message.date)
    }

    // MARK: Body

    @ViewBuilder private var messageBody: some View {
        if showSource {
            Text(message.text)
                .font(.system(size: size * 12 / 14, design: .monospaced))
                .lineSpacing(3)
                .foregroundStyle(Theme.ink1)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else if message.isStreaming && message.text.isEmpty {
            activityLine
        } else {
            VStack(alignment: .leading, spacing: 6) {
                MessageBody(text: message.text, isError: message.isError, isStreaming: message.isStreaming)
                if message.isStreaming && message.activity != nil {
                    activityLine
                }
            }
        }
    }

    /// What a streaming model is doing ("reading main.tex"), always the last body line.
    private var activityLine: some View {
        Text(message.activity.map { "… \($0)" } ?? "…")
            .font(.system(size: 12))
            .italic()
            .foregroundStyle(Theme.ink2)
            .lineLimit(2)
            .truncationMode(.middle)
    }

    // MARK: Handoffs

    /// Briefs this message sends and the briefers it replies to (as in the graph).
    private var handoffs: (briefs: [Speaker], replies: [Speaker]) {
        guard message.speaker.isAgent else { return ([], []) }
        let g = o.graph
        var targets: [Speaker] = []
        for (s, _) in Orchestrator.briefs(in: message.text) where s != message.speaker && !targets.contains(s) {
            targets.append(s)
        }
        let repliesTo = targets.filter { g.has($0, message.speaker) && !g.has(message.speaker, $0) }
        let briefs = targets.filter { !repliesTo.contains($0) }
        return (briefs, repliesTo)
    }

    /// "to Gemini, Qwen" and "reply to Claude" in words, names in their ink.
    private var handoffText: (styled: AttributedString, plain: String)? {
        let h = handoffs
        var parts: [(lead: String, names: [Speaker])] = []
        if !h.briefs.isEmpty { parts.append(("to ", h.briefs)) }
        if !h.replies.isEmpty { parts.append(("reply to ", h.replies)) }
        guard !parts.isEmpty else { return nil }
        var styled = AttributedString()
        var plain = ""
        func add(_ s: String, _ c: Color) {
            var run = AttributedString(s)
            run.foregroundColor = c
            styled += run
            plain += s
        }
        for (i, part) in parts.enumerated() {
            if i > 0 { add(" · ", Theme.ink2) }
            add(part.lead, Theme.ink2)
            for (j, s) in part.names.enumerated() {
                if j > 0 { add(", ", Theme.ink2) }
                add(s.agentName, s.ink)
            }
        }
        return (styled, plain)
    }

    // MARK: Actions

    private func copySource() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(message.text, forType: .string)
    }
}

// MARK: - Pieces

private enum RowTime {
    static let today: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    static let thisYear: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, HH:mm"
        return f
    }()
    static let otherYear: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, yyyy, HH:mm"
        return f
    }()
}

/// A 6 pt dot that pulses while a message streams (static under Reduce Motion).
private struct StreamingDot: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                dot
            } else {
                dot.phaseAnimator([false, true]) { v, bright in
                    v.opacity(bright ? 1 : 0.3)
                } animation: { _ in .easeInOut(duration: 0.8) }
            }
        }
        // Centered on the x-height of the 13 pt name.
        .alignmentGuide(.firstTextBaseline) { d in d.height / 2 + 4 }
    }

    private var dot: some View {
        Circle().fill(color).frame(width: 6, height: 6)
    }
}

/// Hue-free EDIT badge: outlined capsule, pencil and the word.
private struct EditBadge: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "pencil")
                .font(.system(size: 8, weight: .semibold))
            Text("EDIT")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.4)
        }
        .foregroundStyle(Theme.ink2)
        .padding(.horizontal, 6)
        .frame(height: 16)
        .overlay(Capsule().strokeBorder(Theme.ink2, lineWidth: 0.75))
        .fixedSize()
    }
}

/// The banner under the header (o.banner): a neutral rule, no warning hue.
private struct TranscriptBanner: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "info.circle")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.ink2)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.ink1)
                .lineLimit(2)
                .textSelection(.enabled)
                .help(text)
            Spacer(minLength: 8)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Theme.ink2)
            .accessibilityLabel("Dismiss")
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.paperSurface)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.ink2).frame(width: 3) }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }
}

/// Floating "Latest" capsule, shown when the newest message is out of view.
private struct LatestCapsule: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 10, weight: .semibold))
                Text("Latest")
                    .font(.system(size: 11.5))
            }
            .foregroundStyle(Theme.ink1)
            .padding(.horizontal, 11)
            .frame(height: 24)
            .background(Capsule().fill(Theme.paperSurface))
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
