import CoreGraphics

/// Maps the graph's logical 560x380 coordinates to board view points and back. The board is
/// drawn in view coordinates (never scaleEffect), so text stays sharp and gestures are exact.
struct BoardTransform {
    static let logicalSize = InteractionGraph.canvas
    let s: CGFloat
    let o: CGPoint

    init(size: CGSize, inset: CGFloat = 12) {
        let raw = min((size.width - 2 * inset) / Self.logicalSize.width,
                      (size.height - 2 * inset) / Self.logicalSize.height)
        s = min(max(raw, 0.6), 2.2)
        o = CGPoint(x: (size.width - Self.logicalSize.width * s) / 2,
                    y: (size.height - Self.logicalSize.height * s) / 2)
    }

    func view(_ p: CGPoint) -> CGPoint { CGPoint(x: o.x + s * p.x, y: o.y + s * p.y) }
    func logical(_ q: CGPoint) -> CGPoint { CGPoint(x: (q.x - o.x) / s, y: (q.y - o.y) / s) }
    /// A font size scaled with the board and clamped.
    func font(_ base: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { min(max(base * s, lo), hi) }
    /// Stroke-width factor.
    var k: CGFloat { min(max(s, 0.85), 1.6) }

    /// Headless check: round trips and hit tests at the extreme and middle scales.
    /// Returns failure descriptions (empty when everything passes).
    static func selfCheck(_ g: InteractionGraph) -> [String] {
        var fails: [String] = []
        // Board sizes that give s = 0.6 (clamped), 1 and 2.2 (clamped).
        let sizes = [CGSize(width: 300, height: 200), CGSize(width: 584, height: 404), CGSize(width: 1500, height: 1000)]
        for size in sizes {
            let m = BoardTransform(size: size)
            for q in [CGPoint(x: 0, y: 0), CGPoint(x: 123.5, y: 77.25), CGPoint(x: size.width, y: size.height)] {
                let r = m.view(m.logical(q))
                if abs(r.x - q.x) > 1e-6 || abs(r.y - q.y) > 1e-6 { fails.append("round trip at s=\(m.s): \(q) -> \(r)") }
            }
            for n in g.nodes {
                let v = m.view(CGPoint(x: n.x, y: n.y))
                if g.hit(m.logical(v)) != n.who { fails.append("hit at s=\(m.s) misses \(n.who)") }
            }
        }
        return fails
    }
}
