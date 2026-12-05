import SwiftUI
import AppKit

// MARK: - Column

/// The left column: header band with the Preset and Rounds menus, the navy board (canvas plus
/// Add strip), the details pane, and the paper row. The canvas height follows the column
/// width, so dragging the divider keeps enlarging the graph.
struct GraphColumn: View {
    @EnvironmentObject var o: Orchestrator
    @AppStorage("roundLimit") private var roundLimit = Prefs.roundLimitDefault
    @State private var selNode: Speaker?
    @State private var selEdge: InteractionGraph.Edge?
    @State private var hint: String?

    /// The header title shows only when the column is at least this wide.
    private static let titleMinWidth: CGFloat = 450
    /// Inset of the board card from the column edges: the same 14 pt margin as the details
    /// text and the composer column, so no column runs to the window edge.
    private static let margin: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let hc = BoardTransform.canvasHeight(width: geo.size.width - 2 * Self.margin,
                                                 paneHeight: geo.size.height - Self.margin)
            VStack(spacing: 0) {
                header(showTitle: geo.size.width >= Self.titleMinWidth)
                VStack(spacing: 0) {
                    GraphCanvas(g: $o.graph, selNode: $selNode, selEdge: $selEdge, hint: $hint,
                                status: o.status, queued: o.queue, liveEdges: o.liveEdges, animate: o.running,
                                acceptsDrops: true)
                        .frame(height: hc)
                    AddStrip(g: $o.graph, hint: $hint)
                }
                .environment(\.colorScheme, .dark)
                .transaction { $0.animation = nil }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
                .padding(.horizontal, Self.margin)
                .padding(.top, Self.margin)
                // Keep the graph centered when blocks are added or removed.
                .onChange(of: o.graph.nodes.count) { _, _ in o.graph = o.graph.centered() }
                ScrollView { details }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .background(Theme.paperBand)
    }

    // MARK: Header (6a)

    private func header(showTitle: Bool) -> some View {
        HeaderBand {
            if showTitle {
                Text("Interaction graph")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink1)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                ValueMenu(title: "Preset", value: o.graph.preset?.label ?? "Custom") {
                    presetToggle("Round: everyone replies in turn", .round)
                    Menu("Lead") {
                        ForEach(o.presetModels, id: \.self) { m in presetToggle(m.agentName, .lead(m)) }
                    }
                    presetToggle("Lead and reviewer", .review)
                    Divider()
                    Button("Remove all arrows", role: .destructive) {
                        o.graph.edges.removeAll()
                        selEdge = nil
                        hint = nil
                    }
                }
                ValueMenu(title: "Rounds", value: Prefs.roundLimitLabel(roundLimit)) {
                    Picker("Rounds", selection: $roundLimit) {
                        ForEach(1...8, id: \.self) { Text("\($0)").tag($0) }
                        Divider()
                        Text("No limit").tag(0)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .help("Per loop: rounds of briefs per model, and extra turns from @mentions per conversation. With no limit, a message still stops after \(Orchestrator.maxTurnsPerRun) turns.")
            }
            // Ideal size, so a crowded band truncates the column title, never "Preset" or a value.
            .fixedSize()
        }
    }

    /// A checkmark item. The `if on` guard keeps a click on the checked item from rebuilding
    /// the graph (which would lose the block positions).
    private func presetToggle(_ title: String, _ p: InteractionGraph.Preset) -> some View {
        Toggle(title, isOn: Binding(get: { o.graph.preset == p }, set: { on in if on { apply(p) } }))
    }

    private func apply(_ p: InteractionGraph.Preset) {
        o.applyPreset(p)
        selNode = nil
        selEdge = nil
        hint = nil
    }

    // MARK: Details (6c)

    private var details: some View {
        let g = o.graph
        return VStack(alignment: .leading, spacing: 10) {
            if let hint { hintRow(hint) }
            if let s = selNode, g.contains(s) {
                nodeDetails(s, g)
            } else if let e = selEdge, g.edges.contains(e) {
                edgeDetails(e, g)
            } else {
                plan(g)
            }
            if o.repo != nil {
                Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.vertical, 4)
                documentsSection
                focusSection
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(roundLimit)   // refresh the plan when the limit changes
    }

    // MARK: Documents and focus files

    private var documentsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Documents")
            if o.documents.isEmpty {
                Text("No .tex file with \\documentclass in this folder.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink2)
            } else {
                ForEach(o.documents) { d in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Toggle("Compile \(d.path)", isOn: Binding(get: { o.compiled.contains(d.path) },
                                                                  set: { o.setCompiled(d.path, $0) }))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .help("Compile \(d.path) after an edit turn that changes it or a file it uses")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.path)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(Theme.ink1)
                            Text(Self.usesSummary(d))
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.ink3)
                                .lineLimit(2)
                                .help(d.uses.joined(separator: "\n"))
                        }
                    }
                }
                Text("Checked documents compile after an edit turn that changes them or a file they use.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func usesSummary(_ d: PaperDocument) -> String {
        guard !d.uses.isEmpty else { return "uses no other files" }
        let shown = d.uses.prefix(4).joined(separator: ", ")
        return d.uses.count > 4 ? "uses \(shown) and \(d.uses.count - 4) more" : "uses \(shown)"
    }

    private var focusSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                sectionTitle("Focus files")
                Spacer(minLength: 8)
                Menu {
                    ForEach(o.focusCandidates, id: \.self) { f in
                        Toggle(f, isOn: Binding(get: { o.focus.contains(f) }, set: { _ in o.toggleFocus(f) }))
                    }
                } label: { Text("Choose") }
                    .menuStyle(.button)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .menuIndicator(.visible)
                    .tint(nil)
                    .fixedSize()
                    .help("Files the models are told to concentrate on")
            }
            if o.focus.isEmpty {
                Text("None. The models read the whole folder and decide what to open.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(o.focus, id: \.self) { f in
                        HStack(spacing: 4) {
                            Text(f)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(Theme.ink1)
                                .lineLimit(1)
                            Button { o.toggleFocus(f) } label: {
                                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(Theme.ink3)
                            .help("Remove \(f) from the focus files")
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Capsule().fill(Theme.noteBG))
                        .overlay(Capsule().stroke(Theme.hairline, lineWidth: 0.5))
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    private func hintRow(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Theme.danger)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Theme.ink1)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.danger.opacity(0.08)))
    }

    private func plan(_ g: InteractionGraph) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("What happens to a message")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(g.plan(rounds: Prefs.roundLimit).enumerated()), id: \.offset) { i, line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(i + 1)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.ink3)
                            .frame(width: 16, alignment: .trailing)
                        Text(line)
                            .font(.system(size: 12.5))
                            .lineSpacing(2)
                            .foregroundStyle(Theme.ink1)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text("Drag from a block's dot to another block to draw an arrow; click a block or arrow to change it. Delete removes the selection.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.ink3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink1)
    }

    private func nodeDetails(_ s: Speaker, _ g: InteractionGraph) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(g.label(s))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(s.ink)
                if g.editor == s { EditsTag() }
                Spacer(minLength: 8)
                if s.isAgent {
                    Button {
                        o.graph.remove(s)
                        selNode = nil
                    } label: {
                        Text("Remove from graph").foregroundStyle(Theme.danger)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Button("Done") { selNode = nil }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            if s == .gpt {
                Text("GPT takes part in discussion only; it does not edit files.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink2)
            } else if s.isAgent {
                Toggle("May edit files in Edit mode (only one block can)", isOn: Binding(
                    get: { o.graph.editor == s },
                    set: { on in o.graph.editor = on ? s : (o.graph.editor == s ? nil : o.graph.editor) }))
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink1)
            } else {
                Text("Every message starts here. Arrows cannot point into You.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let arrows = g.edges.filter { $0.from == s || $0.to == s }
            if !arrows.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Rectangle().fill(Theme.hairline).frame(height: 0.5)
                    ForEach(arrows, id: \.self) { e in
                        ArrowRow(title: arrowTitle(e, g), description: g.describe(e)) { o.graph.disconnect(e) }
                        Rectangle().fill(Theme.hairline).frame(height: 0.5)
                    }
                }
            }
        }
    }

    private func edgeDetails(_ e: InteractionGraph.Edge, _ g: InteractionGraph) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(arrowTitle(e, g)).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Button {
                    o.graph.disconnect(e)
                    selEdge = nil
                } label: {
                    Text("Remove arrow").foregroundStyle(Theme.danger)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("Done") { selEdge = nil }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Text(g.describe(e))
                .font(.system(size: 12.5))
                .lineSpacing(2)
                .foregroundStyle(Theme.ink1)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "Claude → Qwen" with each name in its ink.
    private func arrowTitle(_ e: InteractionGraph.Edge, _ g: InteractionGraph) -> AttributedString {
        var a = AttributedString(g.label(e.from))
        a.swiftUI.foregroundColor = e.from.ink
        var arrow = AttributedString(" → ")
        arrow.swiftUI.foregroundColor = Theme.ink2
        var b = AttributedString(g.label(e.to))
        b.swiftUI.foregroundColor = e.to.ink
        return a + arrow + b
    }

}

/// The outlined, hue-free "edits" tag in the details header.
private struct EditsTag: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "pencil").font(.system(size: 9, weight: .semibold))
            Text("edits").font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(Theme.ink2)
        .padding(.horizontal, 6)
        .padding(.vertical, 1.5)
        .overlay(Capsule().strokeBorder(Theme.ink2, lineWidth: 0.75))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("may edit files")
    }
}

/// One arrow in a selected block's details: title, description and a remove button that
/// brightens while the row is hovered.
private struct ArrowRow: View {
    let title: AttributedString
    let description: String
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .medium))
                Text(description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(hovering ? Theme.ink2 : Theme.ink3)
            }
            .buttonStyle(.borderless)
            .help("Remove this arrow")
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

// MARK: - Add strip

/// Under the canvas: one chip per model not on the board. A click adds it at a free spot;
/// a chip can also be dragged onto the board.
private struct AddStrip: View {
    @Binding var g: InteractionGraph
    @Binding var hint: String?

    var body: some View {
        let missing = Speaker.agents.filter { !g.contains($0) }
        HStack(spacing: 8) {
            if missing.isEmpty {
                Text("All models are in the graph")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.chalk3)
                Spacer(minLength: 0)
            } else {
                // Four chips with their plus signs fit at the 360 pt minimum column width (about
                // 300 pt); five do not, so the strip drops the "Add" label and then the plus signs.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text("Add")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.chalk2)
                        chips(missing, plus: true)
                    }
                    chips(missing, plus: true)
                    chips(missing, plus: false)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: BoardTransform.stripHeight)
        .frame(maxWidth: .infinity)
        .clipped()
        .background(Theme.boardStrip)
        .overlay(alignment: .top) { Rectangle().fill(Theme.boardHairline).frame(height: 0.5) }
    }

    private func chips(_ ms: [Speaker], plus: Bool) -> some View {
        HStack(spacing: plus ? 6 : 4) {
            ForEach(ms, id: \.self) { s in chip(s, plus: plus).fixedSize() }
        }
    }

    private func chip(_ s: Speaker, plus: Bool) -> some View {
        Button {
            g.add(s, at: g.freeSpot())
            hint = nil
        } label: {
            HStack(spacing: 4) {
                if plus { Image(systemName: "plus").font(.system(size: 9, weight: .semibold)) }
                Text(s.agentName).font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(s.chalk)
            .padding(.horizontal, plus ? 9 : 7)
            .frame(height: 22)
            .background(Capsule().fill(s.chalk.opacity(0.08)))
            .overlay(Capsule().strokeBorder(s.chalk.opacity(0.5), lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .draggable(s.rawValue)
        .help("Add \(s.agentName) to the graph, or drag it onto the board")
        .accessibilityLabel("Add \(s.agentName)")
    }
}

// MARK: - Board canvas (6b)

/// The navy drawing surface: dot grid and arrows in one Canvas, blocks as views placed in
/// view coordinates, arrow drawing, dragging, the live state of a run, and keyboard editing.
/// It lays itself out from the size it is given; with no proposed size (an offscreen render)
/// it takes 864x594, where the scale is 1.5.
struct GraphCanvas: View {
    @Binding var g: InteractionGraph
    @Binding var selNode: Speaker?
    @Binding var selEdge: InteractionGraph.Edge?
    @Binding var hint: String?
    var status: [Speaker: String] = [:]
    var queued: [Speaker] = []
    var liveEdges: Set<InteractionGraph.Edge> = []
    var animate = false
    /// Accept Add-strip chips dropped on the board. Off by default because the drop target
    /// is an AppKit view that ImageRenderer cannot draw (Main's offscreen `--render`).
    var acceptsDrops = false

    @State private var linkFrom: Speaker?
    @State private var linkTo: CGPoint = .zero          // view point
    /// Set by Escape while an arrow is being drawn; the rest of that drag is ignored.
    @State private var linkCancelled = false
    @State private var dragOrigin: CGPoint?             // logical point
    /// True while a block or port drag is in progress. Gesture state also resets when a drag
    /// is cancelled (onEnded is not called then), so the cleanup in onChange always runs.
    @GestureState private var blockDragging = false
    @GestureState private var portDragging = false
    /// Blocks and ports under the pointer. Sets, so the order in which enter and exit events
    /// arrive does not matter.
    @State private var blockHover: Set<Speaker> = []
    @State private var portHover: Set<Speaker> = []
    /// True while the board has its one cursor pushed (see setCursor).
    @State private var cursorPushed = false
    @State private var targeted = false
    /// The board joins the focus loop only after a click, so it never takes the window's
    /// initial focus ahead of the message field. It leaves the loop again when it loses focus.
    @State private var focusArmed = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let space = "board"
    private static let idealSize = CGSize(width: 864, height: 594)
    private static let box = InteractionGraph.box

    var body: some View {
        GeometryReader { geo in
            let m = BoardTransform(size: geo.size, inset: BoardTransform.inset)
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animate || reduceMotion)) { ctx in
                let moving = animate && !reduceMotion
                let t = moving ? ctx.date.timeIntervalSinceReferenceDate : 0
                let p: CGFloat = moving ? 0.5 + 0.5 * sin(2 * .pi * t / 1.6) : 0.6
                board(m, size: geo.size, t: t, p: p)
            }
        }
        .transaction { $0.animation = nil }
        .frame(idealWidth: Self.idealSize.width, maxWidth: .infinity,
               idealHeight: Self.idealSize.height, maxHeight: .infinity)
        .background(Theme.boardSurface)
        .clipped()
        .overlay {
            if targeted {
                Rectangle()
                    .strokeBorder(Theme.chalk.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .allowsHitTesting(false)
            } else if focused {
                Rectangle()
                    .strokeBorder(Theme.chalk.opacity(0.25), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .focusable(focusArmed)
        .focused($focused)
        .focusEffectDisabled()
        // The focus request waits until the update that made the board focusable has run.
        .onChange(of: focusArmed) { _, armed in if armed { focused = true } }
        .onChange(of: focused) { _, on in if !on { focusArmed = false } }
        .onKeyPress(.escape) {
            guard selNode != nil || selEdge != nil || hint != nil || linkFrom != nil else { return .ignored }
            if linkFrom != nil { linkCancelled = true }
            selNode = nil
            selEdge = nil
            hint = nil
            linkFrom = nil
            return .handled
        }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            // Command, Option and Control arrows belong to menus and text navigation.
            guard press.modifiers.isDisjoint(with: [.command, .option, .control]),
                  let s = selNode, let n = g.node(s) else { return .ignored }
            let step: Double = press.modifiers.contains(.shift) ? 1 : 10
            var p = CGPoint(x: n.x, y: n.y)
            switch press.key {
            case .upArrow: p.y -= step
            case .downArrow: p.y += step
            case .leftArrow: p.x -= step
            default: p.x += step
            }
            g.move(s, to: p)
            hint = nil
            return .handled
        }
        .onDeleteCommand {
            if let e = selEdge {
                g.disconnect(e)
                selEdge = nil
            } else if let s = selNode, s != .human {
                g.remove(s)
                selNode = nil
            }
            hint = nil
        }
        .task(id: hint) {
            guard hint != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { hint = nil }
        }
        // Cleanup for a drag that ended or was cancelled. It runs after onEnded, which has
        // already done the same, so it only matters for a cancel.
        .onChange(of: blockDragging) { _, on in
            if !on {
                dragOrigin = nil
                g = g.centered()
            }
        }
        .onChange(of: portDragging) { _, on in
            if !on {
                linkFrom = nil
                linkCancelled = false
            }
        }
        .onChange(of: cursor) { _, c in setCursor(c) }
        .onDisappear { setCursor(.none) }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Interaction graph")
    }

    // MARK: Layers

    private func board(_ m: BoardTransform, size: CGSize, t: Double, p: CGFloat) -> some View {
        let reach = g.reachable
        return ZStack(alignment: .topLeading) {
            Canvas { gc, _ in
                drawGrid(gc, m)
                drawArrows(gc, m, t: t)
            }
            .accessibilityHidden(true)
            ForEach(g.nodes, id: \.who) { n in
                block(n, m, p: p, reachable: reach.contains(n.who))
            }
            ForEach(g.nodes, id: \.who) { n in
                pill(n, m)
            }
            drawing(m)
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .coordinateSpace(.named(Self.space))
        .gesture(SpatialTapGesture().onEnded { v in
            // Local coordinates of this ZStack are board coordinates.
            takeFocus()
            hint = nil
            if let e = m.nearestEdge(in: g, to: v.location) {
                selEdge = e
                selNode = nil
            } else {
                selNode = nil
                selEdge = nil
            }
        })
        .modifier(BoardDrop(enabled: acceptsDrops, targeted: $targeted) { items, loc in
            drop(items, at: m.logical(loc))
        })
    }

    /// Adds dragged Add-strip chips at the drop point (logical), stacked 50 units apart.
    private func drop(_ items: [String], at p: CGPoint) -> Bool {
        var added = false
        for (i, raw) in items.enumerated() {
            if let s = Speaker(rawValue: raw), s.isAgent, !g.contains(s) {
                g.add(s, at: CGPoint(x: p.x, y: p.y + CGFloat(i) * 50))
                added = true
            }
        }
        if added { hint = nil }
        return added
    }

    /// 1.2 pt dots every 20 logical units, inside the logical rect only.
    private func drawGrid(_ gc: GraphicsContext, _ m: BoardTransform) {
        let r: CGFloat = 0.6
        var dots = Path()
        for x in stride(from: 0.0, through: Double(BoardTransform.logicalSize.width), by: 20) {
            for y in stride(from: 0.0, through: Double(BoardTransform.logicalSize.height), by: 20) {
                let v = m.view(CGPoint(x: x, y: y))
                dots.addEllipse(in: CGRect(x: v.x - r, y: v.y - r, width: 2 * r, height: 2 * r))
            }
        }
        gc.fill(dots, with: .color(Theme.boardGrid))
    }

    /// Idle arrows first, then live ones, then the selected one on top.
    private func drawArrows(_ gc: GraphicsContext, _ m: BoardTransform, t: Double) {
        let k = m.k
        func rank(_ e: InteractionGraph.Edge) -> Int { selEdge == e ? 2 : (liveEdges.contains(e) ? 1 : 0) }
        let period = 12 * m.s
        let phase = -(t * 30 * Double(m.s)).truncatingRemainder(dividingBy: Double(period))
        for e in g.edges.sorted(by: { rank($0) < rank($1) }) {
            guard let geo = g.geometry(e) else { continue }
            // The line stops inside the head, so round caps never poke past the tip.
            let base = CGPoint(x: (geo.left.x + geo.right.x) / 2, y: (geo.left.y + geo.right.y) / 2)
            let stop = CGPoint(x: base.x + 0.4 * (geo.end.x - base.x), y: base.y + 0.4 * (geo.end.y - base.y))
            var line = Path()
            line.move(to: m.view(geo.start))
            line.addQuadCurve(to: m.view(stop), control: m.view(geo.control))
            var head = Path()
            head.move(to: m.view(geo.end))
            head.addLine(to: m.view(geo.left))
            head.addLine(to: m.view(geo.right))
            head.closeSubpath()
            let selected = selEdge == e
            if selected {
                gc.stroke(line, with: .color(Theme.chalk.opacity(0.12)), style: StrokeStyle(lineWidth: 6 * k, lineCap: .round))
            }
            if liveEdges.contains(e) {
                let c = e.to.chalk
                gc.stroke(line, with: .color(c),
                          style: StrokeStyle(lineWidth: 2.25 * k, lineCap: .round, dash: [7 * m.s, 5 * m.s], dashPhase: phase))
                gc.fill(head, with: .color(c))
            } else if selected {
                gc.stroke(line, with: .color(Theme.chalk), style: StrokeStyle(lineWidth: 2.5 * k, lineCap: .round))
                gc.fill(head, with: .color(Theme.chalk))
            } else {
                // The 55% is set on the outer context, so it applies to the composited layer as
                // a whole and the line and head do not double up where they meet. (Set inside
                // the layer, it would apply to each drawing call separately.)
                var faint = gc
                faint.opacity = 0.55
                faint.drawLayer { layer in
                    layer.stroke(line, with: .color(Theme.chalk), style: StrokeStyle(lineWidth: 1.5 * k, lineCap: .round))
                    layer.fill(head, with: .color(Theme.chalk))
                }
            }
        }
    }

    // MARK: Blocks

    private func block(_ n: InteractionGraph.Node, _ m: BoardTransform, p: CGFloat, reachable: Bool) -> some View {
        let s = n.who
        let tint = s.chalk
        let working = status[s] != nil
        let selected = selNode == s
        let lit = selected || blockHover.contains(s)
        let r = 9 * m.s
        let dim = reachable ? 1.0 : 0.42
        return ZStack {
            if working {
                RoundedRectangle(cornerRadius: 12 * m.s, style: .continuous)
                    .stroke(tint, lineWidth: (3 + 3 * p) * m.s)
                    .padding(-4 * m.s)
                    .opacity(0.18 + 0.22 * p)
                    .blur(radius: 3 * m.s)
            }
            // Opaque base: the tint fill composites over navy as specified, while arrows and
            // grid dots underneath stay hidden.
            RoundedRectangle(cornerRadius: r, style: .continuous).fill(Theme.boardSurface)
            ZStack {
                RoundedRectangle(cornerRadius: r, style: .continuous)
                    .fill(tint.opacity(working ? 0.16 : 0.10))
                RoundedRectangle(cornerRadius: r, style: .continuous)
                    .strokeBorder(tint.opacity(lit ? 1 : 0.9),
                                  style: StrokeStyle(lineWidth: 1.25, dash: reachable ? [] : [4 * m.s, 3 * m.s]))
                RoundedRectangle(cornerRadius: r, style: .continuous)
                    .inset(by: 2.5)
                    .stroke(tint.opacity(0.25), lineWidth: 0.75)
                Text(g.label(s))
                    .font(.system(size: m.font(13, 10.5, 20), weight: .semibold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 6 * m.s)
            }
            .opacity(dim)
            if selected {
                RoundedRectangle(cornerRadius: 12 * m.s, style: .continuous)
                    .stroke(Theme.chalk, lineWidth: 2)
                    .padding(-3 * m.s)
            }
        }
        .frame(width: Self.box.width * m.s, height: Self.box.height * m.s)
        .contentShape(Rectangle())
        // Before the port overlay, so the block's hover area is the block alone.
        .onHover { inside in
            if inside { blockHover.insert(s) } else { blockHover.remove(s) }
        }
        .overlay(alignment: .topLeading) {
            if g.editor == s { editorTag(m).opacity(dim) }
        }
        .overlay(alignment: .trailing) {
            port(s, m).opacity(dim).offset(x: 11)
        }
        .onDisappear {
            blockHover.remove(s)
            portHover.remove(s)
        }
        .onTapGesture { select(s) }
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
                .updating($blockDragging) { _, on, _ in on = true }
                .onChanged { v in
                    if dragOrigin == nil {
                        dragOrigin = CGPoint(x: n.x, y: n.y)
                        select(s)
                    }
                    if let d = dragOrigin {
                        g.move(s, to: CGPoint(x: d.x + v.translation.width / m.s, y: d.y + v.translation.height / m.s))
                    }
                }
                .onEnded { _ in dragOrigin = nil }
        )
        .help(status[s] ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(s, reachable: reachable))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { select(s) }
        .position(m.view(CGPoint(x: n.x, y: n.y)))
    }

    private func select(_ s: Speaker) {
        selNode = s
        selEdge = nil
        hint = nil
        takeFocus()
    }

    /// Focuses the board after a click. The first click only makes the board focusable; the
    /// onChange of focusArmed then asks for focus, once `.focusable(true)` has been applied.
    private func takeFocus() {
        if focusArmed { focused = true } else { focusArmed = true }
    }

    // MARK: Cursor

    /// The board's cursor, from what is under the pointer and what is being dragged.
    private enum BoardCursor: Equatable {
        case none, openHand, closedHand, crosshair

        var ns: NSCursor? {
            switch self {
            case .none: nil
            case .openHand: .openHand
            case .closedHand: .closedHand
            case .crosshair: .crosshair
            }
        }
    }

    private var cursor: BoardCursor {
        if blockDragging { return .closedHand }
        if portDragging || !portHover.isEmpty { return .crosshair }
        return blockHover.isEmpty ? .none : .openHand
    }

    /// Pops the cursor the board pushed, if any, and pushes `c`. The board keeps at most one
    /// cursor on the stack, so its top is always the one wanted, whatever order the hover
    /// events of a block and its port arrive in.
    private func setCursor(_ c: BoardCursor) {
        if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
        if let ns = c.ns {
            ns.push()
            cursorPushed = true
        }
    }

    /// "Claude, working, reading main.tex", "Qwen, next", "Gemini, may edit files",
    /// "Mistral, not connected to You".
    private func accessibilityText(_ s: Speaker, reachable: Bool) -> String {
        var parts = [g.label(s)]
        if let st = status[s] { parts += ["working", st] } else if queued.contains(s) { parts.append("next") }
        if g.editor == s { parts.append("may edit files") }
        if !reachable { parts.append("not connected to You") }
        return parts.joined(separator: ", ")
    }

    /// Chalk capsule straddling the block's top edge: the block that may edit files.
    private func editorTag(_ m: BoardTransform) -> some View {
        let h = max(13, 14 * m.s)
        let f = m.font(9.5, 9, 13)
        return HStack(spacing: max(2, 2.5 * m.s)) {
            Image(systemName: "pencil").font(.system(size: f * 0.9, weight: .semibold))
            Text("edits").font(.system(size: f, weight: .semibold))
        }
        .foregroundStyle(Theme.boardNavyText)
        .padding(.horizontal, max(4, 5 * m.s))
        .frame(height: h)
        .background(Capsule().fill(Theme.chalk))
        .fixedSize()
        .offset(x: 8 * m.s, y: -h / 2)
        .allowsHitTesting(false)
    }

    /// The dot on a block's trailing edge: drag from it to another block to draw an arrow.
    private func port(_ s: Speaker, _ m: BoardTransform) -> some View {
        let d = min(max(11 * m.s, 8), 16)
        return ZStack {
            Circle().fill(Theme.boardSurface).frame(width: d + 4, height: d + 4)
            Circle().fill(s.chalk).frame(width: d, height: d)
        }
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { portHover.insert(s) } else { portHover.remove(s) }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
                .updating($portDragging) { _, on, _ in on = true }
                .onChanged { v in
                    // Escape cancelled this arrow; ignore the rest of the drag.
                    guard !linkCancelled else { return }
                    if linkFrom == nil {
                        linkFrom = s
                        takeFocus()
                    }
                    linkTo = v.location
                    // Pointing at You shows why the arrow cannot go there.
                    let into = intoYouHint(from: s)
                    if g.hit(m.logical(v.location)) == .human, s != .human {
                        if hint != into { hint = into }
                    } else if hint != nil, hint == into {
                        hint = nil
                    }
                }
                .onEnded { v in
                    defer {
                        linkFrom = nil
                        linkCancelled = false
                    }
                    guard !linkCancelled, linkFrom == s,
                          let target = g.hit(m.logical(v.location)), target != s else { return }
                    let why = g.connect(s, target)
                    hint = why
                    if why == nil {
                        selEdge = InteractionGraph.Edge(from: s, to: target)
                        selNode = nil
                    }
                }
        )
        .help("Drag to another block to draw an arrow")
    }

    /// The graph's own explanation for an arrow into You (kept in one place: Graph.connect).
    private func intoYouHint(from s: Speaker) -> String? {
        var copy = g
        return copy.connect(s, .human)
    }

    // MARK: Live state

    /// The status pill under a working block, or "next" under a queued one. PillPlacement
    /// keeps it inside the canvas (see BoardTransform.pillFrame).
    @ViewBuilder
    private func pill(_ n: InteractionGraph.Node, _ m: BoardTransform) -> some View {
        let s = n.who
        if let text = status[s] ?? (queued.contains(s) ? "next" : nil) {
            let working = status[s] != nil
            let f = m.font(11, 9.5, 14)
            let v = m.view(CGPoint(x: n.x, y: n.y))
            let half = Self.box.height / 2 * m.s
            let gap = 6 * m.s
            let tag = g.editor == s ? max(13, 14 * m.s) / 2 : 0
            PillPlacement(centerX: v.x, below: v.y + half + gap, above: v.y - half - tag - gap,
                          maxWidth: 190 * m.s) {
                pillBody(text, s, working: working, font: f, m)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func pillBody(_ text: String, _ s: Speaker, working: Bool, font f: CGFloat, _ m: BoardTransform) -> some View {
        Text(text)
            .font(.system(size: f))
            .foregroundStyle(working ? Theme.chalk.opacity(0.9) : Theme.chalk2)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 7 * m.s)
            .padding(.vertical, 2 * m.s)
            .background(Capsule().fill(Theme.boardPill))
            .overlay {
                if working {
                    Capsule().strokeBorder(s.chalk.opacity(0.6), lineWidth: 0.5)
                } else {
                    Capsule().strokeBorder(Theme.chalk.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                }
            }
    }

    /// The arrow being drawn and the ring on the block under the pointer.
    @ViewBuilder
    private func drawing(_ m: BoardTransform) -> some View {
        if let f = linkFrom, let n = g.node(f) {
            let from = m.view(CGPoint(x: n.x + Self.box.width / 2, y: n.y))
            Path { p in
                p.move(to: from)
                p.addLine(to: linkTo)
            }
            .stroke(Theme.chalk.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            .allowsHitTesting(false)
            if let target = g.hit(m.logical(linkTo)), target != f, let tn = g.node(target) {
                RoundedRectangle(cornerRadius: 12 * m.s, style: .continuous)
                    .stroke(target == .human ? Theme.boardDanger : Theme.chalk.opacity(0.6), lineWidth: 1.5)
                    .frame(width: (Self.box.width + 6) * m.s, height: (Self.box.height + 6) * m.s)
                    .position(m.view(CGPoint(x: tn.x, y: tn.y)))
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Lays out one status pill over the whole canvas: it measures the pill at no more than
/// `maxWidth` and places it with BoardTransform.pillFrame, so the pill stays centred under its
/// block when it can and never leaves the canvas.
private struct PillPlacement: Layout {
    let centerX: CGFloat    // the block's centre, view x
    let below: CGFloat      // top of the pill when it goes under the block
    let above: CGFloat      // bottom of the pill when it goes over the block
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let pill = subviews.first else { return }
        let w = max(0, min(maxWidth, bounds.width - 2 * BoardTransform.pillMargin))
        let size = pill.sizeThatFits(ProposedViewSize(width: w, height: nil))
        let r = BoardTransform.pillFrame(size: size, centerX: centerX, below: below, above: above, canvas: bounds.size)
        pill.place(at: CGPoint(x: bounds.minX + r.minX, y: bounds.minY + r.minY), anchor: .topLeading,
                   proposal: ProposedViewSize(width: r.width, height: r.height))
    }
}

/// The board's drop target for Add-strip chips (location in the board's local coordinates).
private struct BoardDrop: ViewModifier {
    let enabled: Bool
    @Binding var targeted: Bool
    let action: ([String], CGPoint) -> Bool

    func body(content: Content) -> some View {
        if enabled {
            content.dropDestination(for: String.self, action: action, isTargeted: { targeted = $0 })
        } else {
            content
        }
    }
}
