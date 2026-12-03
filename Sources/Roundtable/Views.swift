import SwiftUI
import AppKit

/// Stub: the transcript column (replaced by the redesign).
struct TranscriptColumn: View {
    @EnvironmentObject var o: Orchestrator

    var body: some View {
        VStack(spacing: 0) {
            if let b = o.banner {
                HStack {
                    Text(b).font(.callout).lineLimit(2)
                    Spacer()
                    Button { o.banner = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                .padding(8)
                .background(.yellow.opacity(0.15))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if o.messages.isEmpty {
                            Text("No discussion yet. Your message goes to the models connected to You in the graph on the left; @Name sends it to one of them.")
                                .foregroundStyle(.secondary).padding(.top, 30)
                        }
                        let current = currentIDs
                        ForEach(o.messages) { m in
                            DimmableRow(isCurrent: current.contains(m.id)) { MessageRow(message: m) }.id(m.id)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(16)
                }
                .onChange(of: o.messages.count) { _, _ in withAnimation { proxy.scrollTo("bottom") } }
                .onChange(of: o.messages.last?.text) { _, _ in proxy.scrollTo("bottom") }
                .onAppear { proxy.scrollTo("bottom") }
            }
        }
        .background(Theme.paperBG)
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

/// Dims earlier messages; hovering one brings it back to full opacity for reading.
struct DimmableRow<Content: View>: View {
    let isCurrent: Bool
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        content
            .opacity(isCurrent || hovering ? 1 : 0.4)
            .animation(.easeInOut(duration: 0.25), value: isCurrent || hovering)
            .onHover { hovering = $0 }
    }
}

struct Avatar: View {
    let speaker: Speaker
    let name: String
    var body: some View {
        ZStack {
            Circle().fill(speaker.color.gradient)
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
        .frame(width: 28, height: 28)
    }
}

struct MessageRow: View {
    @EnvironmentObject var o: Orchestrator
    let message: ChatMessage

    var body: some View {
        if message.speaker == .system {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: message.isError ? "exclamationmark.triangle.fill" : "gearshape")
                    .font(.caption)
                    .foregroundStyle(message.isError ? .orange : .secondary)
                Text(message.text.hasPrefix("⚠️ ") ? String(message.text.dropFirst(3)) : message.text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary).textSelection(.enabled)
                Spacer(minLength: 0)
                if let sha = message.commitSHA {
                    Button("Revert \(sha)") { o.revert(sha) }
                        .controlSize(.small).disabled(o.running)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
            .padding(.leading, 38)
        } else if message.speaker == .human {
            HStack(alignment: .top, spacing: 10) {
                Spacer(minLength: 48)
                card
                Avatar(speaker: .human, name: message.name)
            }
        } else {
            HStack(alignment: .top, spacing: 10) {
                Avatar(speaker: message.speaker, name: message.name)
                card
                Spacer(minLength: 24)
            }
        }
    }

    private var card: some View {
        let c = message.speaker.color
        let isHuman = message.speaker == .human
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(message.name).fontWeight(.semibold).foregroundStyle(c)
                if message.mode == .edit { badge("EDIT", .orange) }
                ForEach(handoffs, id: \.self) { h in badge(h, .secondary) }
                Text(message.date, style: .time).font(.caption).foregroundStyle(.tertiary)
                if message.isStreaming { ProgressView().controlSize(.mini) }
            }
            if message.text.isEmpty && message.isStreaming {
                Text(message.activity.map { "… \($0)" } ?? "…").foregroundStyle(.secondary).italic()
            } else {
                Text(markdown(message.text))
                    .textSelection(.enabled)
                    .lineSpacing(2)
                    .foregroundStyle(message.isError ? Color.orange : Color.primary)
                if message.isStreaming, let a = message.activity {
                    Text("… \(a)").font(.caption).foregroundStyle(.secondary).italic()
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(c.opacity(isHuman ? 0.13 : 0.07)))
        .overlay(alignment: .leading) {
            if !isHuman {
                UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12)
                    .fill(c.opacity(0.8)).frame(width: 3)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(c.opacity(message.isStreaming ? 0.6 : 0.15), lineWidth: 1))
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.semibold))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.15)))
            .foregroundStyle(color == .secondary ? Color.secondary : color)
    }

    /// "→ Gemini, Qwen" for briefs this message sends, "↩ Claude" for a reply to a briefer.
    private var handoffs: [String] {
        guard message.speaker.isAgent else { return [] }
        let g = o.graph
        var targets: [Speaker] = []
        for (s, _) in Orchestrator.briefs(in: message.text) where s != message.speaker && !targets.contains(s) {
            targets.append(s)
        }
        let repliesTo = targets.filter { g.has($0, message.speaker) && !g.has(message.speaker, $0) }
        let briefs = targets.filter { !repliesTo.contains($0) }
        var out: [String] = []
        if !briefs.isEmpty { out.append("→ " + briefs.map(\.agentName).joined(separator: ", ")) }
        if !repliesTo.isEmpty { out.append("↩ " + repliesTo.map(\.agentName).joined(separator: ", ")) }
        return out
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}

