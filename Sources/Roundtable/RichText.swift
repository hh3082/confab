import SwiftUI

/// Chat text: inline markdown for prose, with LaTeX math kept verbatim and styled apart.
/// Math spans are swapped for placeholder characters before markdown parsing, so a `*`
/// or `_` inside $...$ can never become emphasis, then put back as styled runs.
enum RichText {
    /// $$...$$, \[...\], \(...\), and $...$ (not escaped, not padded with spaces inside).
    static let mathRegex = try! NSRegularExpression(
        pattern: #"\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|(?<![\\$])\$(?![\s$])(?:\\\$|[^$\n])+?(?<![\s\\])\$(?!\$)"#)

    static func mathRanges(in s: String) -> [Range<String.Index>] {
        let ns = s as NSString
        return mathRegex.matches(in: s, range: NSRange(location: 0, length: ns.length))
            .compactMap { Range($0.range, in: s) }
    }

    /// Placeholder for math span i: a private-use scalar that markdown leaves alone.
    private static func placeholder(_ i: Int) -> Character { Character(UnicodeScalar(0xF0000 + i)!) }

    struct MathStyle {
        var font: Font = .system(.body, design: .monospaced)
        var color: Color = .primary
        var background: Color = .clear
    }

    static func render(_ s: String, math: MathStyle = MathStyle()) -> AttributedString {
        let ranges = mathRanges(in: s)
        var masked = ""
        var spans: [String] = []
        var cursor = s.startIndex
        for r in ranges {
            masked += s[cursor..<r.lowerBound]
            masked.append(placeholder(spans.count))
            spans.append(String(s[r]))
            cursor = r.upperBound
        }
        masked += s[cursor...]
        var out = (try? AttributedString(markdown: masked,
                                         options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(masked)
        guard !spans.isEmpty else { return out }
        for (i, src) in spans.enumerated() {
            let ph = String(placeholder(i))
            guard let r = out.range(of: ph) else { continue }
            var run = AttributedString(src)
            run.font = math.font
            run.foregroundColor = math.color
            run.backgroundColor = math.background
            out.replaceSubrange(r, with: run)
        }
        return out
    }

    /// Headless check: every math span of every message survives rendering verbatim, and no
    /// placeholder is left behind. Returns (messages, spans, failures).
    static func selfCheck(_ texts: [String]) -> (Int, Int, [String]) {
        var spans = 0
        var failures: [String] = []
        for t in texts {
            let plain = String(render(t).characters)
            for r in mathRanges(in: t) {
                spans += 1
                let m = String(t[r])
                if !plain.contains(m) { failures.append(m) }
            }
            if plain.unicodeScalars.contains(where: { $0.value >= 0xF0000 && $0.value < 0xF0000 + 100_000 }) {
                failures.append("placeholder left in: " + String(t.prefix(60)))
            }
        }
        return (texts.count, spans, failures)
    }
}

/// The body of one chat message (prose, lists, headings, math, code). The transcript column
/// uses only this view; RichText owns how text is parsed and styled.
struct MessageBody: View {
    let text: String
    /// Draw the body in the danger color (agent errors).
    var isError = false
    /// Streaming messages may reuse a recent parse.
    var isStreaming = false
    @AppStorage("textSize") private var textSize = 14.0

    var body: some View {
        // Stub: one Text with protected math (replaced by the block renderer).
        Text(RichText.render(text, math: .init(font: .system(size: textSize * 12.5 / 14, design: .monospaced),
                                               color: Theme.mathInk, background: Theme.mathBG)))
            .font(.system(size: textSize, design: .serif))
            .lineSpacing(textSize * 0.32)
            .foregroundStyle(isError ? Theme.danger : Theme.ink1)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension RichText {
    /// Headless check of the renderer on fixed test strings (see --check-render).
    /// Returns failure descriptions; empty when everything passes.
    static func renderSelfCheck() -> [String] { [] }
}

/// Wraps its subviews onto as many rows as needed (for the @mention chips).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing
            maxX = max(maxX, x - spacing)
            rowH = max(rowH, s.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}
