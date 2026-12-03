import SwiftUI
import AppKit

/// Sheet for setting who talks to whom. Edits a draft; Done saves it.
struct GraphEditorSheet: View {
    @EnvironmentObject var o: Orchestrator
    @Environment(\.dismiss) private var dismiss
    @State private var g: InteractionGraph
    @State private var rounds: Int
    @State private var selNode: Speaker?
    @State private var selEdge: InteractionGraph.Edge?
    @State private var linkFrom: Speaker?
    @State private var linkTo: CGPoint = .zero
    @State private var dragOrigin: CGPoint?
    @State private var hint: String?

    private let box = InteractionGraph.box
    private let size = InteractionGraph.canvas
    private let space = "graph"

    init(graph: InteractionGraph) {
        _g = State(initialValue: graph)
        _rounds = State(initialValue: max(1, Prefs.followUps))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                palette
                Divider()
                canvas
                Divider()
                inspector
            }
            .frame(height: size.height)
            Divider()
            plan
            Divider()
            footer
        }
        .frame(width: 140 + size.width + 220 + 2)
    }

    // MARK: Palette

    private var palette: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Models").font(.headline)
            ForEach(Speaker.agents.filter { !g.contains($0) }, id: \.self) { s in
                block(s, selected: false)
                    .draggable(s.rawValue)
                    .onTapGesture(count: 2) { g.add(s, at: g.freeSpot()) }
                    .help("Drag onto the canvas, or double-click")
            }
            if Speaker.agents.allSatisfy(g.contains) {
                Text("All models are on the canvas.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text("Drag a model onto the canvas, or double-click it.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 140, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func color(_ s: Speaker) -> Color { s.color }

    private func block(_ s: Speaker, selected: Bool) -> some View {
        let c = color(s)
        return ZStack {
            RoundedRectangle(cornerRadius: 9).fill(c.opacity(0.14))
            RoundedRectangle(cornerRadius: 9).stroke(c, lineWidth: selected ? 2.5 : 1.2)
            HStack(spacing: 4) {
                Text(g.label(s)).font(.callout.weight(.semibold))
                if g.editor == s { Image(systemName: "pencil").font(.caption) }
            }
            .foregroundStyle(c)
        }
        .frame(width: box.width, height: box.height)
        .contentShape(Rectangle())
    }

    // MARK: Canvas

    private var canvas: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color(nsColor: .textBackgroundColor))
                .contentShape(Rectangle())
                .onTapGesture { selNode = nil; selEdge = nil }
            ForEach(g.edges, id: \.self) { e in edgeView(e) }
            if let f = linkFrom, let n = g.node(f) {
                Path { p in
                    p.move(to: CGPoint(x: n.x + box.width / 2, y: n.y))
                    p.addLine(to: linkTo)
                }
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .allowsHitTesting(false)
            }
            ForEach(g.nodes, id: \.who) { n in nodeView(n) }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .coordinateSpace(.named(space))
        .dropDestination(for: String.self) { items, loc in
            var added = false
            for (i, raw) in items.enumerated() {
                if let s = Speaker(rawValue: raw), s.isAgent, !g.contains(s) {
                    g.add(s, at: CGPoint(x: loc.x, y: loc.y + CGFloat(i) * 50))
                    added = true
                }
            }
            return added
        }
    }

    private func nodeView(_ n: InteractionGraph.Node) -> some View {
        let s = n.who
        return block(s, selected: selNode == s)
            .overlay(alignment: .trailing) { port(s).offset(x: 6) }
            .onTapGesture { selNode = s; selEdge = nil; hint = nil }
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named(space))
                    .onChanged { v in
                        if dragOrigin == nil {
                            dragOrigin = CGPoint(x: n.x, y: n.y)
                            selNode = s
                            selEdge = nil
                        }
                        if let p = dragOrigin {
                            g.move(s, to: CGPoint(x: p.x + v.translation.width, y: p.y + v.translation.height))
                        }
                    }
                    .onEnded { _ in dragOrigin = nil }
            )
            .position(x: n.x, y: n.y)
    }

    /// The dot on a block's right edge: drag from it to another block to draw an arrow.
    private func port(_ s: Speaker) -> some View {
        Circle().fill(color(s))
            .frame(width: 11, height: 11)
            .overlay(Circle().stroke(Color(nsColor: .textBackgroundColor), lineWidth: 2))
            .padding(5)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named(space))
                    .onChanged { v in
                        linkFrom = s
                        linkTo = v.location
                    }
                    .onEnded { v in
                        if let t = g.hit(v.location), t != s {
                            hint = g.connect(s, t)
                            if hint == nil { selEdge = InteractionGraph.Edge(from: s, to: t); selNode = nil }
                        }
                        linkFrom = nil
                    }
            )
            .help("Drag to another block to draw an arrow")
    }

    private func edgeView(_ e: InteractionGraph.Edge) -> some View {
        let geo = g.geometry(e)
        let line = Path { p in
            guard let geo else { return }
            p.move(to: geo.start)
            p.addQuadCurve(to: geo.end, control: geo.control)
        }
        let head = Path { p in
            guard let geo else { return }
            p.move(to: geo.end)
            p.addLine(to: geo.left)
            p.addLine(to: geo.right)
            p.closeSubpath()
        }
        let selected = selEdge == e
        let c: Color = selected ? .accentColor : .secondary
        return ZStack {
            line.stroke(c, lineWidth: selected ? 2.5 : 1.6)
            head.fill(c)
        }
        .contentShape(line.strokedPath(StrokeStyle(lineWidth: 14, lineCap: .round)))
        .onTapGesture { selEdge = e; selNode = nil; hint = nil }
    }

    // MARK: Inspector

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let s = selNode, g.contains(s) {
                Text(g.label(s)).font(.headline).foregroundStyle(color(s))
                if s.isAgent {
                    Toggle("May edit files", isOn: Binding(
                        get: { g.editor == s },
                        set: { on in g.editor = on ? s : (g.editor == s ? nil : g.editor) }))
                    Text("In Edit mode only this block edits; the others read.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                let arrows = g.edges.filter { $0.from == s || $0.to == s }
                if !arrows.isEmpty {
                    Text("Arrows").font(.subheadline.weight(.semibold)).padding(.top, 4)
                    ForEach(arrows, id: \.self) { e in
                        HStack {
                            Text("\(g.label(e.from)) → \(g.label(e.to))").font(.callout)
                            Spacer()
                            Button { g.disconnect(e) } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary)
                                .help("Remove this arrow")
                        }
                    }
                }
                if s.isAgent {
                    Button("Remove from graph", role: .destructive) { g.remove(s); selNode = nil }
                        .keyboardShortcut(.delete, modifiers: [])
                        .padding(.top, 4)
                } else {
                    Text("Every message starts here. You cannot be removed, and arrows cannot point into You.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if let e = selEdge, g.edges.contains(e) {
                Text("\(g.label(e.from)) → \(g.label(e.to))").font(.headline)
                Text(g.describe(e)).font(.callout).fixedSize(horizontal: false, vertical: true)
                Button("Remove arrow", role: .destructive) { g.disconnect(e); selEdge = nil }
                    .keyboardShortcut(.delete, modifiers: [])
            } else {
                Text("How to edit").font(.headline)
                Text("Drag from a block's dot onto another block to draw an arrow. An arrow A → B means A may brief B, and B's reply goes back to A.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Text("Arrows both ways mean the two share a conversation and can @mention each other.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Text("Click a block or an arrow to change or remove it. Turns go top to bottom.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(12)
        .frame(width: 220, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Plan and footer

    private var plan: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("What happens to a message").font(.subheadline.weight(.semibold))
            ForEach(Array(g.plan(rounds: rounds).enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•")
                    Text(line).fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Presets use the models on the canvas, or all four if fewer than two are there.
    private var presetModels: [Speaker] {
        let on = Speaker.agents.filter { g.contains($0) }
        return on.count >= 2 ? on : Speaker.agents
    }

    private func apply(_ p: InteractionGraph.Preset) {
        g = InteractionGraph.make(p, models: presetModels)
        selNode = nil
        selEdge = nil
        hint = nil
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Menu("Presets") {
                Button("Round: everyone replies in turn") { apply(.round) }
                Menu("Lead") {
                    ForEach(presetModels, id: \.self) { m in Button(m.agentName) { apply(.lead(m)) } }
                }
                Button("Lead and reviewer") { apply(.review) }
                Divider()
                Button("Remove all arrows") { g.edges.removeAll(); selEdge = nil }
            }
            .fixedSize()
            Text(g.presetLabel).font(.callout).foregroundStyle(.secondary)
            Stepper("Rounds per loop: \(rounds)", value: $rounds, in: 1...8)
                .fixedSize()
            if let hint { Text(hint).font(.caption).foregroundStyle(.orange).lineLimit(2) }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Done") {
                o.graph = g.normalized()
                UserDefaults.standard.set(rounds, forKey: "followUps")
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(12)
    }
}
