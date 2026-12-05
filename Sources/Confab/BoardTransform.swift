import Foundation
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
}

// MARK: Column layout

extension BoardTransform {
    static let inset: CGFloat = 12
    static let stripHeight: CGFloat = 30       // Add strip under the canvas
    static let paperRowHeight: CGFloat = 34
    static let detailsMinHeight: CGFloat = 140
    static let canvasMinHeight: CGFloat = 200

    /// Canvas height for a graph column of width `w` in a pane of height `h`: tall enough that
    /// the width sets the scale, so widening the column keeps enlarging the graph, while the
    /// details pane keeps its minimum. The 200 pt floor wins if the two bounds conflict.
    static func canvasHeight(width w: CGFloat, paneHeight h: CGFloat) -> CGFloat {
        let ideal = (w - 2 * inset) * logicalSize.height / logicalSize.width + 2 * inset
        let hi = h - Theme.headerHeight - paperRowHeight - stripHeight - detailsMinHeight
        return max(canvasMinHeight, min(ideal, hi))
    }
}

// MARK: Status pill

extension BoardTransform {
    /// How far a status pill stays inside the canvas edges.
    static let pillMargin: CGFloat = 2

    /// Where a status pill of `size` goes (view points) for a block centred at x = `centerX`:
    /// its top at `below` under the block, or its bottom at `above` over the block when the
    /// pill would leave the bottom of the canvas. It is centred on the block unless that
    /// would cross the left or right edge, in which case it is moved in to `pillMargin`.
    static func pillFrame(size: CGSize, centerX: CGFloat, below: CGFloat, above: CGFloat, canvas: CGSize) -> CGRect {
        let x = min(max(centerX - size.width / 2, pillMargin), canvas.width - pillMargin - size.width)
        let fits = below + size.height <= canvas.height - pillMargin
        return CGRect(x: x, y: fits ? below : above - size.height, width: size.width, height: size.height)
    }
}

// MARK: Arrow picking

extension BoardTransform {
    /// What InteractionGraph.geometry(_:) returns, in logical units.
    typealias ArrowGeometry = (start: CGPoint, control: CGPoint, end: CGPoint, left: CGPoint, right: CGPoint)

    /// Points along an arrow's quadratic curve, mapped to view points.
    func samples(_ geo: ArrowGeometry, count: Int = 24) -> [CGPoint] {
        (0..<count).map { (i: Int) -> CGPoint in
            let t: CGFloat = CGFloat(i) / CGFloat(count - 1)
            let u: CGFloat = 1 - t
            let a: CGFloat = u * u, b: CGFloat = 2 * u * t, c: CGFloat = t * t
            let x: CGFloat = a * geo.start.x + b * geo.control.x + c * geo.end.x
            let y: CGFloat = a * geo.start.y + b * geo.control.y + c * geo.end.y
            return view(CGPoint(x: x, y: y))
        }
    }

    /// Distance from q to the polyline through `pts`.
    static func distance(_ q: CGPoint, toPolyline pts: [CGPoint]) -> CGFloat {
        guard var a = pts.first else { return .infinity }
        var best = hypot(q.x - a.x, q.y - a.y)
        for b in pts.dropFirst() {
            let dx = b.x - a.x, dy = b.y - a.y
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? min(max(((q.x - a.x) * dx + (q.y - a.y) * dy) / len2, 0), 1) : 0
            best = min(best, hypot(q.x - (a.x + t * dx), q.y - (a.y + t * dy)))
            a = b
        }
        return best
    }

    /// The arrow nearest to view point q, if one passes within `tolerance` view points
    /// (measured to the polyline through 24 samples of its mapped curve).
    func nearestEdge(in g: InteractionGraph, to q: CGPoint, tolerance: CGFloat = 7) -> InteractionGraph.Edge? {
        var best: (InteractionGraph.Edge, CGFloat)?
        for e in g.edges {
            guard let geo = g.geometry(e) else { continue }
            let d = Self.distance(q, toPolyline: samples(geo))
            if d <= tolerance && d < (best?.1 ?? .infinity) { best = (e, d) }
        }
        return best?.0
    }
}

// MARK: Self-check

extension BoardTransform {
    /// Headless check: round trips, hit tests and arrow picking at the extreme and middle
    /// scales, plus the column's height rule and the status pill placement. Returns failure
    /// descriptions (empty when everything passes).
    static func selfCheck(_ g: InteractionGraph) -> [String] {
        var fails: [String] = []
        // Board sizes that give s = 0.6 (clamped), 1 and 2.2 (clamped).
        let sizes = [CGSize(width: 300, height: 200), CGSize(width: 584, height: 404), CGSize(width: 1500, height: 1000)]
        let expectedScales: [CGFloat] = [0.6, 1, 2.2]
        for (size, want) in zip(sizes, expectedScales) {
            let m = BoardTransform(size: size)
            if abs(m.s - want) > 1e-9 { fails.append("scale for \(size) is \(m.s), expected \(want)") }
            for q in [CGPoint(x: 0, y: 0), CGPoint(x: 123.5, y: 77.25), CGPoint(x: size.width, y: size.height)] {
                let r = m.view(m.logical(q))
                if abs(r.x - q.x) > 1e-6 || abs(r.y - q.y) > 1e-6 { fails.append("round trip at s=\(m.s): \(q) -> \(r)") }
            }
            for n in g.nodes {
                let v = m.view(CGPoint(x: n.x, y: n.y))
                if g.hit(m.logical(v)) != n.who { fails.append("hit at s=\(m.s) misses \(n.who)") }
            }
            fails += pickCheck(g, m)
        }
        // Font and stroke clamps at the two ends.
        let lo = BoardTransform(size: sizes[0]), hi = BoardTransform(size: sizes[2])
        if lo.font(13, 10.5, 20) != 10.5 || hi.font(13, 10.5, 20) != 20 { fails.append("font clamp") }
        if abs(lo.k - 0.85) > 1e-9 || abs(hi.k - 1.6) > 1e-9 { fails.append("stroke factor clamp") }
        // Column height rule: in a tall pane the width alone sets the scale and the logical
        // rect fits inside the 12 pt inset; in a short pane the details minimum caps the height.
        for w in [CGFloat(360), 440, 700, 1100] {
            let h = canvasHeight(width: w, paneHeight: 2000)
            let m = BoardTransform(size: CGSize(width: w, height: h), inset: inset)
            let want = min(max((w - 2 * inset) / logicalSize.width, 0.6), 2.2)
            if abs(m.s - want) > 1e-9 { fails.append("column \(w): s=\(m.s), expected \(want)") }
            let a = m.view(.zero), b = m.view(CGPoint(x: logicalSize.width, y: logicalSize.height))
            if a.x < inset - 1e-6 || a.y < inset - 1e-6 || b.x > w - inset + 1e-6 || b.y > h - inset + 1e-6 {
                fails.append("column \(w): logical rect \(a)-\(b) leaves the inset in \(w)x\(h)")
            }
        }
        let shortH = canvasHeight(width: 1100, paneHeight: 848)
        if abs(shortH - (848 - Theme.headerHeight - paperRowHeight - stripHeight - detailsMinHeight)) > 1e-9 {
            fails.append("short pane: canvas height \(shortH) ignores the details minimum")
        }
        if canvasHeight(width: 360, paneHeight: 300) != canvasMinHeight { fails.append("canvas floor") }
        fails += pillCheck()
        return fails
    }

    /// Status pills: at every column width and for blocks at the clamped extremes of the
    /// logical rect, a full-width pill and a short one stay inside the canvas, a short pill
    /// under a block away from the edges is centred on it, and a pill goes under its block
    /// whenever it fits there.
    private static func pillCheck() -> [String] {
        var fails: [String] = []
        let box = InteractionGraph.box
        let lo = InteractionGraph.clamp(.zero)
        let hi = InteractionGraph.clamp(CGPoint(x: logicalSize.width, y: logicalSize.height))
        for w in [CGFloat(360), 440, 700, 1100] {
            let canvas = CGSize(width: w, height: canvasHeight(width: w, paneHeight: 2000))
            let m = BoardTransform(size: canvas, inset: inset)
            let h = 16 * m.s
            let sizes = [CGSize(width: min(190 * m.s, w - 2 * pillMargin), height: h), CGSize(width: 40, height: h)]
            for x in [lo.x, logicalSize.width / 2, hi.x] {
                for y in [lo.y, logicalSize.height / 2, hi.y] {
                    let v = m.view(CGPoint(x: x, y: y))
                    let below = v.y + box.height / 2 * m.s + 6 * m.s
                    let above = v.y - box.height / 2 * m.s - 6 * m.s
                    for size in sizes {
                        let r = pillFrame(size: size, centerX: v.x, below: below, above: above, canvas: canvas)
                        let at = "column \(w), block (\(x), \(y)), pill \(size.width)"
                        if r.minX < pillMargin - 1e-9 || r.maxX > w - pillMargin + 1e-9 || r.minY < 0 || r.maxY > canvas.height - pillMargin + 1e-9 {
                            fails.append("\(at): pill \(r) leaves the \(w)x\(canvas.height) canvas")
                        }
                        let fitsBelow = below + size.height <= canvas.height - pillMargin
                        if fitsBelow && abs(r.minY - below) > 1e-9 { fails.append("\(at): pill not under the block") }
                        if size.width == 40 && x == logicalSize.width / 2 && abs(r.midX - v.x) > 1e-9 {
                            fails.append("\(at): short pill not centred on the block")
                        }
                    }
                }
            }
        }
        return fails
    }

    /// Arrow picking: an arrow's own midpoint picks it (or another arrow through the same
    /// point), and the 7 pt tolerance agrees with a dense 400-sample distance.
    private static func pickCheck(_ g: InteractionGraph, _ m: BoardTransform) -> [String] {
        var fails: [String] = []
        func dense(_ q: CGPoint, _ e: InteractionGraph.Edge) -> CGFloat {
            guard let geo = g.geometry(e) else { return .infinity }
            return distance(q, toPolyline: m.samples(geo, count: 400))
        }
        for e in g.edges {
            guard let geo = g.geometry(e) else { fails.append("no geometry for \(e)"); continue }
            let pts = m.samples(geo, count: 3)
            let mid = pts[1]
            if let picked = m.nearestEdge(in: g, to: mid) {
                if picked != e && dense(mid, picked) > 0.5 {
                    fails.append("s=\(m.s): midpoint of \(e.from)->\(e.to) picks \(picked.from)->\(picked.to)")
                }
            } else {
                fails.append("s=\(m.s): midpoint of \(e.from)->\(e.to) picks nothing")
            }
            // Unit normal of the mapped curve at its midpoint (the tangent is end - start there).
            let tx = pts[2].x - pts[0].x, ty = pts[2].y - pts[0].y
            let tl = max(hypot(tx, ty), 1e-9)
            let n = CGPoint(x: -ty / tl, y: tx / tl)
            for d in [CGFloat(6), 8, -6, -8] {
                let q = CGPoint(x: mid.x + d * n.x, y: mid.y + d * n.y)
                let nearest = g.edges.map { dense(q, $0) }.min() ?? .infinity
                let picked = m.nearestEdge(in: g, to: q)
                if nearest < 6.75 && picked == nil { fails.append("s=\(m.s): \(d) pt off \(e.from)->\(e.to) picks nothing") }
                if nearest > 7.25 && picked != nil { fails.append("s=\(m.s): \(d) pt off \(e.from)->\(e.to) picks an arrow") }
            }
        }
        return fails
    }
}
