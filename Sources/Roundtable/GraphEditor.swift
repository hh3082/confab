import SwiftUI
import AppKit

/// The left pane: the interaction graph, editable in place and showing who is working.
struct GraphPane: View {
    @EnvironmentObject var o: Orchestrator
    @AppStorage("roundLimit") private var roundLimit = 3
    @State private var selNode: Speaker?
    @State private var selEdge: InteractionGraph.Edge?
    @State private var hint: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { geo in
                ScrollView([.horizontal, .vertical]) {
                    GraphCanvas(g: $o.graph, selNode: $selNode, selEdge: $selEdge, hint: $hint,
                                status: o.status, queued: o.queue, liveEdges: o.liveEdges, animate: o.running)
                        .padding(14)
                        .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                }
            }
            .frame(minHeight: InteractionGraph.canvas.height + 28)
            Divider()
            ScrollView {
                details
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 110)
            if o.repo != nil {
                Divider()
                paperRow
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Interaction graph").font(.headline)
                Text(o.graph.presetLabel).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            let missing = Speaker.agents.filter { !o.graph.contains($0) }
            ForEach(missing, id: \.self) { s in
                Button { o.graph.add(s, at: o.graph.freeSpot()) } label: {
                    Label(s.agentName, systemImage: "plus").labelStyle(.titleAndIcon)
                }
                .buttonStyle(.bordered).controlSize(.small).tint(s.color)
                .draggable(s.rawValue)
                .help("Add \(s.agentName) to the graph (or drag it onto the canvas)")
            }
            Menu {
                Button("Round: everyone replies in turn") { apply(.round) }
                Menu("Lead") {
                    ForEach(presetModels, id: \.self) { m in Button(m.agentName) { apply(.lead(m)) } }
                }
                Button("Lead and reviewer") { apply(.review) }
                Divider()
                Button("Remove all arrows") { o.graph.edges.removeAll(); selEdge = nil }
            } label: { Label("Presets", systemImage: "square.grid.2x2") }
            .menuStyle(.borderlessButton).fixedSize()
            Picker(selection: $roundLimit) {
                ForEach(1...8, id: \.self) { Text("\($0)").tag($0) }
                Divider()
                Text("No limit").tag(0)
            } label: { Text("Rounds") }
            .pickerStyle(.menu).fixedSize()
            .help("Per loop: rounds of briefs per model, and extra turns from @mentions per conversation. With no limit, a message still stops after \(Orchestrator.maxTurnsPerRun) turns.")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    /// Presets use the models on the canvas, or all four if fewer than two are there.
    private var presetModels: [Speaker] {
        let on = Speaker.agents.filter { o.graph.contains($0) }
        return on.count >= 2 ? on : Speaker.agents
    }

    private func apply(_ p: InteractionGraph.Preset) {
        o.graph = InteractionGraph.make(p, models: presetModels)
        selNode = nil
        selEdge = nil
        hint = nil
    }

    // MARK: Details (selection, else the plan)

    @ViewBuilder
    private var details: some View {
        let g = o.graph
        VStack(alignment: .leading, spacing: 8) {
            if let hint { Text(hint).font(.callout).foregroundStyle(.orange) }
            if let s = selNode, g.contains(s) {
                HStack {
                    Text(g.label(s)).font(.headline).foregroundStyle(s.color)
                    Spacer()
                    if s.isAgent {
                        Button("Remove from graph", role: .destructive) { o.graph.remove(s); selNode = nil }
                            .controlSize(.small)
                    }
                    Button("Done") { selNode = nil }.controlSize(.small)
                }
                if s.isAgent {
                    Toggle("May edit files in Edit mode (only one block can)", isOn: Binding(
                        get: { o.graph.editor == s },
                        set: { on in o.graph.editor = on ? s : (o.graph.editor == s ? nil : o.graph.editor) }))
                } else {
                    Text("Every message starts here. Arrows cannot point into You.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                let arrows = g.edges.filter { $0.from == s || $0.to == s }
                ForEach(arrows, id: \.self) { e in
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(g.label(e.from)) → \(g.label(e.to))").font(.callout.weight(.medium))
                        Text(g.describe(e)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        Spacer()
                        Button { o.graph.disconnect(e) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove this arrow")
                    }
                }
            } else if let e = selEdge, g.edges.contains(e) {
                HStack {
                    Text("\(g.label(e.from)) → \(g.label(e.to))").font(.headline)
                    Spacer()
                    Button("Remove arrow", role: .destructive) { o.graph.disconnect(e); selEdge = nil }
                        .controlSize(.small)
                    Button("Done") { selEdge = nil }.controlSize(.small)
                }
                Text(g.describe(e)).font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("What happens to a message").font(.subheadline.weight(.semibold))
                ForEach(Array(g.plan(rounds: Prefs.roundLimit).enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").foregroundStyle(.secondary)
                        Text(line).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                }
                Text("Drag from a block's dot to another block to draw an arrow; click a block or arrow to change it.")
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 2)
            }
        }
        .id(roundLimit)   // refresh the plan when the limit changes
    }

    // MARK: Paper

    private var paperRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.text").foregroundStyle(.secondary)
            if o.texCandidates.isEmpty {
                Text("No .tex file with \\documentclass").font(.caption).foregroundStyle(.secondary)
            } else {
                Picker("Main file", selection: Binding(get: { o.mainTex }, set: { o.setMainTex($0) })) {
                    ForEach(o.texCandidates, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize()
            }
            Spacer()
            Button("Show DISCUSSION.md") { o.revealDiscussion() }.buttonStyle(.link).font(.callout)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }
}

/// The drawing surface: blocks, arrows, dragging, drawing arrows, and the live state of a run.
struct GraphCanvas: View {
    @Binding var g: InteractionGraph
    @Binding var selNode: Speaker?
    @Binding var selEdge: InteractionGraph.Edge?
    @Binding var hint: String?
    var status: [Speaker: String] = [:]
    var queued: [Speaker] = []
    var liveEdges: Set<InteractionGraph.Edge> = []
    var animate = false

    @State private var linkFrom: Speaker?
    @State private var linkTo: CGPoint = .zero
    @State private var dragOrigin: CGPoint?

    private let box = InteractionGraph.box
    private let size = InteractionGraph.canvas
    private let space = "graph"

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animate)) { ctx in
            let t = animate ? ctx.date.timeIntervalSinceReferenceDate : 0
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .textBackgroundColor))
                    .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                    .contentShape(Rectangle())
                    .onTapGesture { selNode = nil; selEdge = nil; hint = nil }
                ForEach(g.edges, id: \.self) { e in edgeView(e, t: t) }
                if let f = linkFrom, let n = g.node(f) {
                    Path { p in
                        p.move(to: CGPoint(x: n.x + box.width / 2, y: n.y))
                        p.addLine(to: linkTo)
                    }
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .allowsHitTesting(false)
                }
                ForEach(g.nodes, id: \.who) { n in nodeView(n, t: t) }
            }
            .frame(width: size.width, height: size.height)
            .coordinateSpace(.named(space))
        }
        .frame(width: size.width, height: size.height)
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

    private func block(_ s: Speaker, selected: Bool, working: Bool, t: Double) -> some View {
        let c = s.color
        let pulse = working ? 0.5 + 0.5 * sin(t * 4) : 0
        return ZStack {
            if working {
                RoundedRectangle(cornerRadius: 11)
                    .stroke(c.opacity(0.25 + 0.35 * pulse), lineWidth: 6 + 4 * pulse)
                    .blur(radius: 2)
            }
            RoundedRectangle(cornerRadius: 10).fill(c.opacity(working ? 0.24 : 0.13))
            RoundedRectangle(cornerRadius: 10).stroke(c, lineWidth: selected ? 2.5 : 1.2)
            HStack(spacing: 4) {
                Text(g.label(s)).font(.callout.weight(.semibold))
                if g.editor == s { Image(systemName: "pencil").font(.caption) }
            }
            .foregroundStyle(c)
        }
        .frame(width: box.width, height: box.height)
        .contentShape(Rectangle())
    }

    private func nodeView(_ n: InteractionGraph.Node, t: Double) -> some View {
        let s = n.who
        let working = status[s] != nil
        let caption = status[s] ?? (queued.contains(s) ? "next" : nil)
        let connected = g.reachable.contains(s)
        return block(s, selected: selNode == s, working: working, t: t)
            .opacity(connected ? 1 : 0.45)
            .overlay(alignment: .trailing) { port(s).offset(x: 6) }
            .overlay(alignment: .bottom) {
                if let caption {
                    Text(caption)
                        .font(.caption2).lineLimit(1).truncationMode(.tail)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
                        .overlay(Capsule().stroke(s.color.opacity(0.5), lineWidth: 0.8))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 150)
                        .fixedSize()
                        .offset(y: 16)
                        .allowsHitTesting(false)
                }
            }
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
        Circle().fill(s.color)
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
                        if let target = g.hit(v.location), target != s {
                            hint = g.connect(s, target)
                            if hint == nil { selEdge = InteractionGraph.Edge(from: s, to: target); selNode = nil }
                        }
                        linkFrom = nil
                    }
            )
            .help("Drag to another block to draw an arrow")
    }

    private func edgeView(_ e: InteractionGraph.Edge, t: Double) -> some View {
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
        let live = liveEdges.contains(e)
        let c: Color = selected ? .accentColor : (live ? e.to.color : Color.secondary.opacity(0.8))
        let style = live
            ? StrokeStyle(lineWidth: 2.4, lineCap: .round, dash: [7, 5], dashPhase: CGFloat(-t * 30))
            : StrokeStyle(lineWidth: selected ? 2.5 : 1.5, lineCap: .round)
        return ZStack {
            line.stroke(c, style: style)
            head.fill(c)
        }
        .contentShape(line.strokedPath(StrokeStyle(lineWidth: 14, lineCap: .round)))
        .onTapGesture { selEdge = e; selNode = nil; hint = nil }
    }
}
