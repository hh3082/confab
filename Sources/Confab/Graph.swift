import Foundation
import CoreGraphics

/// Who talks to whom. An arrow A → B means A may brief B, and B's reply goes back to A.
/// Arrows both ways mean the two share a conversation: each sees the other's messages, and an
/// @mention gives the other a turn. The human ("You") is where every message starts.
struct InteractionGraph: Codable, Equatable {
    struct Node: Codable, Equatable { var who: Speaker; var x: Double; var y: Double }
    struct Edge: Codable, Hashable { var from: Speaker; var to: Speaker }

    var nodes: [Node]
    var edges: [Edge]
    /// The one model that may edit files in Edit mode.
    var editor: Speaker?
    /// A name shown for the local model instead of its saved one (setup shows the name typed
    /// there before it is saved). Display only: never saved, and ignored when comparing graphs.
    var localLabel: String? = nil

    private enum CodingKeys: String, CodingKey { case nodes, edges, editor }
    static func == (a: InteractionGraph, b: InteractionGraph) -> Bool {
        a.nodes == b.nodes && a.edges == b.edges && a.editor == b.editor
    }

    static let canvas = CGSize(width: 560, height: 380)
    static let box = CGSize(width: 96, height: 40)

    // MARK: Queries

    func contains(_ s: Speaker) -> Bool { nodes.contains { $0.who == s } }
    func node(_ s: Speaker) -> Node? { nodes.first { $0.who == s } }
    func has(_ a: Speaker, _ b: Speaker) -> Bool { edges.contains(Edge(from: a, to: b)) }
    func mutual(_ a: Speaker, _ b: Speaker) -> Bool { has(a, b) && has(b, a) }
    var models: [Speaker] { ordered(nodes.map(\.who).filter(\.isAgent)) }

    /// Turn order: top to bottom, then left to right.
    func ordered(_ s: [Speaker]) -> [Speaker] {
        s.sorted { a, b in
            let p = node(a), q = node(b)
            let ay = p?.y ?? 0, by = q?.y ?? 0
            if abs(ay - by) > 1 { return ay < by }
            return (p?.x ?? 0) < (q?.x ?? 0)
        }
    }

    /// Models that get the human's messages.
    var youChildren: [Speaker] { ordered(edges.filter { $0.from == .human && $0.to.isAgent }.map(\.to)) }
    /// Models x briefs one way: they work for x and reply to x.
    func helpers(of x: Speaker) -> [Speaker] {
        ordered(edges.filter { $0.from == x && $0.to.isAgent && !has($0.to, x) }.map(\.to))
    }
    /// Models x shares a conversation with (arrows both ways).
    func peers(of x: Speaker) -> [Speaker] {
        ordered(edges.filter { $0.from == x && $0.to.isAgent && has($0.to, x) }.map(\.to))
    }
    /// Models that brief x one way.
    func briefers(of x: Speaker) -> [Speaker] {
        ordered(edges.filter { $0.to == x && $0.from.isAgent && !has(x, $0.from) }.map(\.from))
    }
    /// Whom x answers to when it is not obvious from the run (used by Continue).
    func origin(of x: Speaker) -> Speaker {
        if youChildren.contains(x) { return .human }
        return briefers(of: x).first ?? .human
    }

    /// Everything that can take part: reachable from You along arrows.
    var reachable: Set<Speaker> {
        var seen: Set<Speaker> = [.human]
        var frontier: [Speaker] = [.human]
        while let a = frontier.popLast() {
            for e in edges where e.from == a && !seen.contains(e.to) {
                seen.insert(e.to)
                frontier.append(e.to)
            }
        }
        return seen
    }

    /// Split `members` into groups joined by two-way arrows, each in turn order.
    func groups(_ members: [Speaker]) -> [[Speaker]] {
        var left = ordered(members)
        var out: [[Speaker]] = []
        while !left.isEmpty {
            var comp = [left.removeFirst()]
            var frontier = comp
            while let a = frontier.popLast() {
                let joined = left.filter { mutual(a, $0) }
                comp += joined
                frontier += joined
                left.removeAll { joined.contains($0) }
            }
            out.append(ordered(comp))
        }
        return out
    }

    // MARK: Editing

    static func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, box.width / 2 + 4), canvas.width - box.width / 2 - 10),
                y: min(max(p.y, box.height / 2 + 4), canvas.height - box.height / 2 - 4))
    }

    mutating func move(_ s: Speaker, to p: CGPoint) {
        guard let i = nodes.firstIndex(where: { $0.who == s }) else { return }
        let c = InteractionGraph.clamp(p)
        nodes[i].x = c.x
        nodes[i].y = c.y
    }

    mutating func add(_ s: Speaker, at p: CGPoint) {
        guard !contains(s) else { return }
        let c = InteractionGraph.clamp(p)
        nodes.append(Node(who: s, x: c.x, y: c.y))
    }

    mutating func remove(_ s: Speaker) {
        guard s != .human else { return }
        nodes.removeAll { $0.who == s }
        edges.removeAll { $0.from == s || $0.to == s }
        if editor == s { editor = nil }
    }

    /// Adds an arrow; returns why not when it is not allowed.
    mutating func connect(_ a: Speaker, _ b: Speaker) -> String? {
        if a == b { return nil }
        if b == .human { return "Arrows cannot point into You: every message starts from you." }
        if has(a, b) { return nil }
        edges.append(Edge(from: a, to: b))
        return nil
    }

    mutating func disconnect(_ e: Edge) { edges.removeAll { $0 == e } }

    /// Node under a canvas point.
    func hit(_ p: CGPoint) -> Speaker? {
        let hw = Double(InteractionGraph.box.width) / 2 + 4
        let hh = Double(InteractionGraph.box.height) / 2 + 4
        let px = Double(p.x), py = Double(p.y)
        for n in nodes.reversed() {
            let dx: Double = abs(n.x - px)
            let dy: Double = abs(n.y - py)
            if dx <= hw && dy <= hh { return n.who }
        }
        return nil
    }

    /// A free place for a new block.
    func freeSpot() -> CGPoint {
        for y in stride(from: 60.0, through: 330.0, by: 60) {
            for x in stride(from: 240.0, through: 480.0, by: 120) {
                if !nodes.contains(where: { abs($0.x - x) < 100 && abs($0.y - y) < 50 }) { return CGPoint(x: x, y: y) }
            }
        }
        return CGPoint(x: 300, y: 190)
    }

    /// The same graph shifted so its blocks sit in the middle of the canvas (the editor tag
    /// above a block and the port dot to its right count as part of the block). Relative
    /// positions, and so the turn order, do not change.
    func centered() -> InteractionGraph {
        guard !nodes.isEmpty else { return self }
        let hw = Double(InteractionGraph.box.width) / 2, hh = Double(InteractionGraph.box.height) / 2
        let minX = nodes.map { $0.x - hw }.min()!
        let maxX = nodes.map { $0.x + hw + 6 }.max()!
        let minY = nodes.map { $0.y - hh - ($0.who == editor ? 12 : 0) }.min()!
        let maxY = nodes.map { $0.y + hh }.max()!
        let dx = Double(InteractionGraph.canvas.width) / 2 - (minX + maxX) / 2
        let dy = Double(InteractionGraph.canvas.height) / 2 - (minY + maxY) / 2
        guard abs(dx) > 0.5 || abs(dy) > 0.5 else { return self }
        var g = self
        for i in g.nodes.indices {
            g.nodes[i].x += dx
            g.nodes[i].y += dy
        }
        return g
    }

    /// Drops arrows that point at missing blocks or into You, and keeps You on the canvas.
    func normalized() -> InteractionGraph {
        var g = self
        var seen: Set<Speaker> = []
        g.nodes = g.nodes.filter { ($0.who.isAgent || $0.who == .human) && seen.insert($0.who).inserted }
        if !g.contains(.human) { g.nodes.insert(Node(who: .human, x: 70, y: 190), at: 0) }
        var es: [Edge] = []
        for e in g.edges where e.from != e.to && e.to != .human && g.contains(e.from) && g.contains(e.to) && !es.contains(e) {
            es.append(e)
        }
        g.edges = es
        if let e = g.editor, !g.contains(e) || !e.canEdit { g.editor = nil }
        return g
    }

    // MARK: Presets

    enum Preset: Equatable {
        case round, lead(Speaker), review
        var label: String {
            switch self {
            case .round: return "Round"
            case .lead(let s): return "Lead: \(s.agentName)"
            case .review: return "Lead and reviewer"
            }
        }
    }

    /// Builds a preset over `models` (in Speaker.agents order).
    static func make(_ p: Preset, models raw: [Speaker]) -> InteractionGraph {
        let ms = Speaker.agents.filter { raw.contains($0) }
        var g = InteractionGraph(nodes: [Node(who: .human, x: 70, y: 190)], edges: [], editor: nil)
        func column(_ xs: [Speaker], x: Double, center: Double, gap: Double = 90) {
            let top = center - gap * Double(xs.count - 1) / 2
            for (i, s) in xs.enumerated() { g.add(s, at: CGPoint(x: x, y: top + gap * Double(i))) }
        }
        switch p {
        case .round:
            // Spots in turn order (top to bottom, then left to right), placed so that no
            // arrow from You runs through another block.
            let spots: [[CGPoint]] = [
                [CGPoint(x: 300, y: 190)],
                [CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 280)],
                [CGPoint(x: 260, y: 80), CGPoint(x: 460, y: 190), CGPoint(x: 260, y: 300)],
                [CGPoint(x: 260, y: 80), CGPoint(x: 460, y: 80), CGPoint(x: 260, y: 300), CGPoint(x: 460, y: 300)],
                // Five: two rows of two and one block at the right edge (x 502 is the canvas
                // limit), with the right column far enough left that the arrows between its
                // two blocks clear it. Rows read left to right, so the turn order is the seat order.
                [CGPoint(x: 230, y: 45), CGPoint(x: 430, y: 45), CGPoint(x: 502, y: 190),
                 CGPoint(x: 230, y: 335), CGPoint(x: 430, y: 335)],
            ]
            for (i, s) in ms.enumerated() { g.add(s, at: spots[max(0, ms.count - 1)][i]) }
            for a in ms {
                _ = g.connect(.human, a)
                for b in ms where b != a { _ = g.connect(a, b) }
            }
            g.editor = ms.first { $0.canEdit }
        case .lead(let lead):
            let workers = ms.filter { $0 != lead }
            g.add(lead, at: CGPoint(x: 230, y: 190))
            column(workers, x: 430, center: 190)
            _ = g.connect(.human, lead)
            for w in workers { _ = g.connect(lead, w) }
            g.editor = lead.canEdit ? lead : nil
        case .review:
            guard let lead = ms.first, let reviewer = ms.contains(.mistral) && lead != .mistral ? .mistral : ms.dropFirst().last else { return make(.lead(ms.first ?? .claude), models: ms) }
            let helpers = ms.filter { $0 != lead && $0 != reviewer }
            g.move(.human, to: CGPoint(x: 70, y: 170))
            g.add(lead, at: CGPoint(x: 230, y: 110))
            g.add(reviewer, at: CGPoint(x: 230, y: 290))
            column(helpers, x: 440, center: 110, gap: 80)
            _ = g.connect(.human, lead)
            _ = g.connect(.human, reviewer)
            _ = g.connect(lead, reviewer)
            _ = g.connect(reviewer, lead)
            for h in helpers { _ = g.connect(lead, h) }
            g.editor = lead.canEdit ? lead : nil
        }
        return g.centered()
    }

    /// The preset this graph matches (ignoring where the blocks sit), if any.
    var preset: Preset? {
        let ms = Speaker.agents.filter { contains($0) }
        guard !ms.isEmpty else { return nil }
        var candidates: [Preset] = [.round] + ms.map { .lead($0) }
        if ms.count >= 2 { candidates.append(.review) }
        return candidates.first { c in
            let g = InteractionGraph.make(c, models: ms)
            return Set(g.edges) == Set(edges) && g.editor == editor
        }
    }
    var presetLabel: String { preset?.label ?? "Custom graph" }

    // MARK: Load and save

    static let defaultsKey = "graph"

    /// The graph for a project: its own saved graph, else the graph used last (in any project),
    /// else one built from the old Round/Lead choice.
    static func load(for repo: URL? = nil) -> InteractionGraph {
        if let repo, let g = decode(UserDefaults.standard.data(forKey: "\(defaultsKey).\(repo.path)")) { return g }
        if let g = decode(UserDefaults.standard.data(forKey: defaultsKey)) { return g }
        // First run with graphs: carry over the old Round/Lead choice and the enabled models.
        let on = Speaker.agents.filter { Prefs.enabled($0) }
        let ms = on.isEmpty ? [Speaker.claude] : on
        if Prefs.conversationMode == "lead" {
            return make(.lead(ms.contains(Prefs.leadAgent) ? Prefs.leadAgent : ms[0]), models: ms)
        }
        return make(.round, models: ms)
    }

    /// The project's own saved graph, without falling back to the graph used last.
    static func saved(for repo: URL) -> InteractionGraph? {
        decode(UserDefaults.standard.data(forKey: "\(defaultsKey).\(repo.path)"))
    }

    private static func decode(_ data: Data?) -> InteractionGraph? {
        guard let data, let g = try? JSONDecoder().decode(InteractionGraph.self, from: data) else { return nil }
        return g.normalized().centered()
    }

    /// Saves the graph for the project and as the graph used last (the starting graph of a
    /// project that has none yet).
    func save(for repo: URL? = nil) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        if let repo { UserDefaults.standard.set(data, forKey: "\(InteractionGraph.defaultsKey).\(repo.path)") }
        UserDefaults.standard.set(data, forKey: InteractionGraph.defaultsKey)
    }

    /// Parses a headless --graph argument: a preset name ("round", "lead", "lead:gemini", "review") or a JSON file.
    static func parse(_ arg: String, models: [Speaker]) -> InteractionGraph? {
        if FileManager.default.fileExists(atPath: arg),
           let data = FileManager.default.contents(atPath: arg),
           let g = try? JSONDecoder().decode(InteractionGraph.self, from: data) { return g.normalized() }
        let parts = arg.lowercased().split(separator: ":").map(String.init)
        switch parts.first {
        case "round": return make(.round, models: models)
        case "review": return make(.review, models: models)
        case "lead":
            let lead = parts.count > 1 ? Speaker.from(name: parts[1]) : (models.first ?? .claude)
            return make(.lead(lead.isAgent ? lead : .claude), models: models)
        default: return nil
        }
    }

    // MARK: Plain-language plan

    func label(_ s: Speaker) -> String {
        s == .human ? "You" : (s == .local ? (localLabel ?? s.agentName) : s.agentName)
    }

    func describe(_ e: Edge) -> String {
        let a = label(e.from), b = label(e.to)
        if e.from == .human { return "Your messages go to \(b)." }
        if has(e.to, e.from) {
            return "\(a) and \(b) share a conversation: each sees the other's messages, and an @mention from one gives the other a turn."
        }
        return "\(a) may brief \(b). \(b) sees your messages and \(a)'s briefs to it, works on them, and replies to \(a)."
    }

    /// What happens to a message, in the order the app runs it.
    func plan(rounds: Int?) -> [String] {
        let kids = youChildren
        guard !kids.isEmpty else {
            return ["No model gets your messages yet. Drag from the dot on You's right edge onto a model."]
        }
        var out: [String] = []
        let reach = reachable
        let gs = groups(kids)
        if gs.count == 1 {
            let g = gs[0]
            out.append(g.count == 1
                ? "\(label(g[0])) gets your message."
                : "\(names(g)) get your message and reply in that order (top to bottom); each sees the replies before theirs.")
        } else {
            let parts = gs.map { $0.count == 1 ? label($0[0]) : "\(names($0)) (in that order)" }
            out.append("Your message goes to \(joinNames(parts)) at the same time; they do not see each other's replies.")
        }
        var anyHelpers = false
        for x in ordered(reach.filter(\.isAgent)) {
            let h = helpers(of: x)
            guard !h.isEmpty else { continue }
            anyHelpers = true
            let hg = groups(h)
            var s = "\(label(x)) can brief \(names(h))"
            if h.count == 1 {
                s += ", who replies to \(label(x))."
            } else if hg.count == 1 {
                s += ", who take turns, see each other's replies, and reply to \(label(x))."
            } else {
                s += ", who reply to \(label(x)). "
                s += joinNames(hg.map { $0.count == 1 ? label($0[0]) : "\(names($0)) (taking turns)" }) + " work at the same time."
            }
            s += " \(label(x)) then combines the replies."
            out.append(s)
        }
        for g in groups(reach.filter(\.isAgent)) where g.count > 1 {
            out.append("\(names(g)) share a conversation: when one @mentions another, that one takes a turn next.")
        }
        if anyHelpers {
            out.append("Each model sees your messages, everything from the models it has arrows to, and only the briefs from models that brief it one way.")
        }
        if let r = rounds {
            out.append("Loops stop after \(r) round\(r == 1 ? "" : "s"): at most \(r) round\(r == 1 ? "" : "s") of briefs per model, and \(r) extra turn\(r == 1 ? "" : "s") from @mentions per conversation.")
        } else {
            out.append("Loops have no round limit. A message stops when no one briefs or @mentions anyone, when you press Stop, or after \(Orchestrator.maxTurnsPerRun) turns.")
        }
        if let e = editor, reach.contains(e) {
            out.append("In Edit mode only \(label(e)) may edit files; the others read.")
        } else if let e = editor {
            out.append("\(label(e)) may edit files but is not connected to You, so Edit mode runs as Discuss.")
        } else {
            out.append("No model may edit files, so Edit mode runs as Discuss. Select a block and tick May edit files.")
        }
        let lost = models.filter { !reach.contains($0) }
        if !lost.isEmpty {
            out.append("\(names(lost)) \(lost.count == 1 ? "is" : "are") not connected to You and will not take part.")
        }
        return out
    }

    private func names(_ s: [Speaker]) -> String { joinNames(s.map(label)) }

    // MARK: Drawing

    /// Where an arrow starts, bends and ends, plus the two back corners of its head.
    func geometry(_ e: Edge) -> (start: CGPoint, control: CGPoint, end: CGPoint, left: CGPoint, right: CGPoint)? {
        guard let a = node(e.from), let b = node(e.to) else { return nil }
        let pa = CGPoint(x: a.x, y: a.y), pb = CGPoint(x: b.x, y: b.y)
        let dx = pb.x - pa.x, dy = pb.y - pa.y
        let len = max(hypot(dx, dy), 1)
        let ux = dx / len, uy = dy / len
        let nx = -uy, ny = ux
        // Two-way arrows bow to opposite sides so both stay visible.
        let bend: CGFloat = has(e.to, e.from) ? 12 : 0
        func exit(_ p: CGPoint, _ sx: CGFloat, _ sy: CGFloat, gap: CGFloat) -> CGPoint {
            let hw = InteractionGraph.box.width / 2 + gap, hh = InteractionGraph.box.height / 2 + gap
            let t = min(abs(sx) > 1e-6 ? hw / abs(sx) : .infinity, abs(sy) > 1e-6 ? hh / abs(sy) : .infinity)
            return CGPoint(x: p.x + sx * t + nx * bend * 0.5, y: p.y + sy * t + ny * bend * 0.5)
        }
        let start = exit(pa, ux, uy, gap: 2)
        let end = exit(pb, -ux, -uy, gap: 4)
        let control = CGPoint(x: (start.x + end.x) / 2 + nx * bend * 1.6, y: (start.y + end.y) / 2 + ny * bend * 1.6)
        let hx = end.x - control.x, hy = end.y - control.y
        let hl = max(hypot(hx, hy), 1)
        let dxu = hx / hl, dyu = hy / hl
        let left = CGPoint(x: end.x - dxu * 10 - dyu * 5, y: end.y - dyu * 10 + dxu * 5)
        let right = CGPoint(x: end.x - dxu * 10 + dyu * 5, y: end.y - dyu * 10 - dxu * 5)
        return (start, control, end, left, right)
    }
}

/// "A", "A and B", "A, B and C".
func joinNames(_ xs: [String]) -> String {
    switch xs.count {
    case 0: return ""
    case 1: return xs[0]
    default: return xs.dropLast().joined(separator: ", ") + " and " + xs.last!
    }
}
