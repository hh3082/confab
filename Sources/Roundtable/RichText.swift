import SwiftUI
import AppKit

/// Chat text: block structure (paragraphs, lists, headings, display math, code), inline
/// markdown for prose, and LaTeX kept verbatim. Protected spans (math, code, commands, "~")
/// are swapped for placeholder characters before markdown parsing, so a `*`, `_` or `~` in
/// them can never become emphasis or strikethrough, then put back as styled runs.
/// Math is never transformed: no Unicode conversion, no reflow.
enum RichText {
    // MARK: Inline protection (spec 7c, step 2)

    /// Inline code; $$...$$; \(...\); \[...\]; $...$ under Pandoc rules (no space after the
    /// opening $, none before the closing $, no digit after it, no blank line inside); bare
    /// commands; backslash-punctuation (so \{ \} \* \\ survive); and every "~" (GFM single-tilde
    /// strikethrough would otherwise strike "3 and Lemma" in "Fig.~3 and Lemma~2").
    static let protectPattern =
        #"`[^`\n]+`|\$\$(?:[^$]|\$(?!\$))+?\$\$|\\\((?:[^\\]|\\(?!\)))+?\\\)|\\\[(?:[^\\]|\\(?!\]))+?\\\]|(?<![\\$])\$(?=[^\s$])(?:\\.|[^$\\\n]|\n(?![ \t]*\n))+?(?<![\s\\])\$(?![$\d])|\\[A-Za-z]+\*?|\\[^A-Za-z\s]|~"#
    static let protectRegex = try! NSRegularExpression(pattern: protectPattern)

    enum Kind: Equatable { case math, code, command, tilde }

    /// One protected span: its source text, what it is, and whether it sat inside strong emphasis.
    struct Token: Equatable {
        let src: String
        let kind: Kind
        var strong = false
    }

    static func kind(of tok: String) -> Kind {
        if tok.first == "`" { return .code }
        if tok == "~" { return .tilde }
        if tok.first == "$" || tok.hasPrefix("\\(") || tok.hasPrefix("\\[") { return .math }
        return .command
    }

    /// Protected spans of `s` in order. A $$ match that contains a blank line is skipped, and
    /// scanning resumes one character later, so text inside it is still protected piecewise.
    static func tokens(in s: String) -> [(range: NSRange, src: String)] {
        let ns = s as NSString
        var out: [(range: NSRange, src: String)] = []
        var loc = 0
        while loc < ns.length,
              let m = protectRegex.firstMatch(in: s, options: [.withTransparentBounds],
                                              range: NSRange(location: loc, length: ns.length - loc)) {
            let tok = ns.substring(with: m.range)
            if tok.hasPrefix("$$") && tok.range(of: #"\n[ \t]*\n"#, options: .regularExpression) != nil {
                loc = m.range.location + 1
                continue
            }
            out.append((m.range, tok))
            loc = m.range.location + max(m.range.length, 1)
        }
        return out
    }

    /// Ranges of the math spans in `s` ($...$, $$...$$, \(...\), \[...\]).
    static func mathRanges(in s: String) -> [Range<String.Index>] {
        tokens(in: s).filter { kind(of: $0.src) == .math }.compactMap { Range($0.range, in: s) }
    }

    /// Placeholder for protected span i: a private-use scalar that markdown leaves alone.
    private static func placeholder(_ i: Int) -> Character { Character(UnicodeScalar(0xF0000 + i)!) }
    private static func isPlaceholderRange(_ u: Unicode.Scalar) -> Bool { u.value >= 0xF0000 }

    // MARK: Inline rendering (steps 3 and 4)

    /// How protected spans are drawn.
    struct MathStyle {
        /// Math and code font.
        var font: Font = .system(.body, design: .monospaced)
        /// Math and code font inside strong emphasis (defaults to `font`).
        var strongFont: Font? = nil
        /// Math color.
        var color: Color = .primary
        /// Math and code background.
        var background: Color = .clear
        /// Color of $, $$, \( \), \[ \] (defaults to `color`).
        var delimiter: Color? = nil
    }

    /// An inline-rendered string and the spans that were protected in it.
    struct Inline {
        var attr: AttributedString
        var tokens: [Token]
    }

    static func render(_ s: String, math: MathStyle = MathStyle()) -> AttributedString {
        inline(s, style: math).attr
    }

    /// Protect, parse inline markdown, restore. `markdown: false` exercises the fallback path
    /// (raw text with math styling only), which is also used when parsing throws.
    static func inline(_ s: String, style: MathStyle, markdown: Bool = true) -> Inline {
        // Text that already holds our placeholder scalars cannot be masked safely.
        if s.unicodeScalars.contains(where: isPlaceholderRange) { return Inline(attr: AttributedString(s), tokens: []) }
        let ns = s as NSString
        var masked = ""
        var toks: [Token] = []
        var cur = 0
        for t in tokens(in: s) {
            masked += ns.substring(with: NSRange(location: cur, length: t.range.location - cur))
            masked.append(placeholder(toks.count))
            toks.append(Token(src: t.src, kind: kind(of: t.src)))
            cur = t.range.location + t.range.length
        }
        masked += ns.substring(from: cur)

        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        if markdown, let parsed = try? AttributedString(markdown: masked, options: options) {
            var t = toks
            let (out, found) = restore(parsed, &t, style)
            if found == toks.count { return Inline(attr: out, tokens: t) }
            // Markdown swallowed a placeholder (say, into a link target): fall through.
        }
        var t = toks
        let (out, found) = restore(AttributedString(masked), &t, style)
        return found == toks.count ? Inline(attr: out, tokens: t) : Inline(attr: AttributedString(s), tokens: [])
    }

    /// Rebuild `a` with every placeholder replaced by its styled span. Returns the number of
    /// placeholders found, so a caller can detect one lost in parsing.
    private static func restore(_ a: AttributedString, _ toks: inout [Token], _ st: MathStyle) -> (AttributedString, Int) {
        var out = AttributedString()
        var found = 0
        for run in a.runs {
            let attrs = run.attributes
            let strong = run.inlinePresentationIntent?.contains(.stronglyEmphasized) ?? false
            var buf = String.UnicodeScalarView()
            for u in String(a[run.range].characters).unicodeScalars {
                let i = Int(u.value) - 0xF0000
                if i >= 0 && i < toks.count {
                    if !buf.isEmpty { out.append(AttributedString(String(buf), attributes: attrs)); buf = .init() }
                    toks[i].strong = strong
                    out.append(styled(toks[i], strong: strong, base: attrs, st))
                    found += 1
                } else {
                    buf.append(u)
                }
            }
            if !buf.isEmpty { out.append(AttributedString(String(buf), attributes: attrs)) }
        }
        return (out, found)
    }

    private static func styled(_ t: Token, strong: Bool, base: AttributeContainer, _ st: MathStyle) -> AttributedString {
        switch t.kind {
        case .command, .tilde:
            // Verbatim, in the body font (keeps any surrounding emphasis).
            return AttributedString(t.src, attributes: base)
        case .code:
            var c = base
            c.inlinePresentationIntent = nil
            c.font = strong ? (st.strongFont ?? st.font) : st.font
            c.backgroundColor = st.background
            return AttributedString(String(t.src.dropFirst().dropLast()), attributes: c)
        case .math:
            var c = base
            c.inlinePresentationIntent = nil
            c.font = strong ? (st.strongFont ?? st.font) : st.font
            c.backgroundColor = st.background
            let (open, body, close) = delimiters(t.src)
            var d = c
            d.foregroundColor = st.delimiter ?? st.color
            var m = c
            m.foregroundColor = st.color
            return AttributedString(open, attributes: d) + AttributedString(body, attributes: m)
                + AttributedString(close, attributes: d)
        }
    }

    /// Split a math span into its opening delimiter, body and closing delimiter.
    static func delimiters(_ s: String) -> (String, String, String) {
        for (o, c) in [("$$", "$$"), ("\\(", "\\)"), ("\\[", "\\]"), ("$", "$")]
        where s.count >= o.count + c.count && s.hasPrefix(o) && s.hasSuffix(c) {
            return (o, String(s.dropFirst(o.count).dropLast(c.count)), c)
        }
        return ("", s, "")
    }

    // MARK: Block split (spec 7c, step 1)

    /// One block of a message body, before styling.
    enum RawBlock: Equatable {
        /// Lines joined with "\n", so line breaks are kept.
        case paragraph(String)
        case heading(String, level: Int)
        /// `marker` is the source marker ("-", "1." ...); nil for an indented paragraph that
        /// continues the list item above it after a blank line.
        case item(String, level: Int, marker: String?, numbered: Bool)
        /// Display math, raw, delimiters included.
        case math(String, indent: Int)
        /// Fenced code (without the fence lines) or a pipe table.
        case code(String, indent: Int)
    }

    private static let listRegex = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+•]|\d+[.)])[ \t]+"#)
    // "####" is accepted too: DiscussionFile.append demotes a "### " line in a reply to "#### ",
    // so a stored "####" line was a level-3 heading when it was written.
    private static let headingRegex = try! NSRegularExpression(pattern: #"^ {0,3}(#{1,4})[ \t]+"#)
    private static let beginRegex =
        try! NSRegularExpression(pattern: #"^\\begin\{(equation|align|gather|multline|eqnarray)(\*?)\}"#)

    private static func match(_ re: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))
    }

    /// Width of the leading whitespace (a tab counts 4).
    private static func leadingWidth<S: StringProtocol>(_ s: S) -> Int {
        var n = 0
        for ch in s {
            if ch == " " { n += 1 } else if ch == "\t" { n += 4 } else { break }
        }
        return n
    }

    private static func dropLeading(_ s: String) -> String {
        String(s.drop(while: { $0 == " " || $0 == "\t" }))
    }

    /// Remove up to `n` columns of leading whitespace.
    private static func dedent(_ s: String, _ n: Int) -> String {
        var w = 0
        var idx = s.startIndex
        while idx < s.endIndex, w < n, s[idx] == " " || s[idx] == "\t" {
            w += s[idx] == "\t" ? 4 : 1
            idx = s.index(after: idx)
        }
        return String(s[idx...])
    }

    private static func level(_ indent: Int) -> Int { min(3, indent / 2) }

    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

    private static func isFenceClose(_ line: String) -> Bool {
        let t = trim(line)
        return t.count >= 3 && t.allSatisfy { $0 == "`" }
    }

    /// Nothing, or a single punctuation mark, after a closing delimiter.
    private static func nothingAfter<S: StringProtocol>(_ s: S) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || (t.count == 1 && ".,;:".contains(t))
    }

    private static func closesDollars(_ t: String) -> Bool {
        t.hasSuffix("$$") || (t.count >= 3 && ".,;:".contains(t.last!) && t.dropLast().hasSuffix("$$"))
    }

    /// If line `i` (trimmed `t`) opens display math, the index of its last line.
    /// A bare opener ("$$", "\[", "\begin{align}") with no closer runs to the end of the text
    /// (a streaming tail); an opener with content on its line needs a closer.
    private static func displayEnd(_ lines: [String], _ i: Int, _ t: String) -> Int? {
        func search(_ closes: (String) -> Bool, toEnd: Bool) -> Int? {
            var j = i + 1
            while j < lines.count {
                if closes(trim(lines[j])) { return j }
                j += 1
            }
            return toEnd ? lines.count - 1 : nil
        }
        if t.hasPrefix("$$") {
            let rest = t.dropFirst(2)
            if trim(String(rest)).isEmpty { return search(closesDollars, toEnd: true) }
            if let r = rest.range(of: "$$") {
                // "$$...$$" with no other text on the line.
                return nothingAfter(rest[r.upperBound...]) && r.lowerBound > rest.startIndex ? i : nil
            }
            return search(closesDollars, toEnd: false)
        }
        if t.hasPrefix("\\[") {
            let rest = t.dropFirst(2)
            if trim(String(rest)).isEmpty { return search({ $0.contains("\\]") }, toEnd: true) }
            if let r = rest.range(of: "\\]") { return nothingAfter(rest[r.upperBound...]) ? i : nil }
            return search({ $0.contains("\\]") }, toEnd: false)
        }
        if let m = match(beginRegex, t) {
            let ns = t as NSString
            let endTag = "\\end{" + ns.substring(with: m.range(at: 1)) + ns.substring(with: m.range(at: 2)) + "}"
            if t.contains(endTag) { return i }
            return search({ $0.contains(endTag) }, toEnd: true)
        }
        return nil
    }

    /// Split a message into blocks, line by line.
    static func split(_ text: String) -> [RawBlock] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out: [RawBlock] = []
        var para: [String]? = nil
        var item: (lines: [String], level: Int, marker: String?, numbered: Bool)? = nil
        // The most recent list item, so an indented paragraph after a blank line stays in the list.
        var lastItem: (level: Int, numbered: Bool)? = nil

        func flush() {
            if let p = para { out.append(.paragraph(p.joined(separator: "\n"))); para = nil }
            if let it = item {
                out.append(.item(it.lines.joined(separator: "\n"), level: it.level, marker: it.marker, numbered: it.numbered))
                item = nil
            }
        }

        var i = 0
        while i < lines.count {
            let line = lines[i]
            let t = trim(line)
            let indent = leadingWidth(line)
            if t.isEmpty { flush(); i += 1; continue }

            // ``` fences
            if t.hasPrefix("```") {
                flush()
                if indent < 2 { lastItem = nil }
                var body: [String] = []
                var j = i + 1
                while j < lines.count, !isFenceClose(lines[j]) { body.append(dedent(lines[j], indent)); j += 1 }
                out.append(.code(body.joined(separator: "\n"), indent: level(indent)))
                i = j + 1          // past the closing fence (or the end, while streaming)
                continue
            }

            // Display math: $$ ... $$, \[ ... \], \begin{equation|align|gather|multline|eqnarray}[*]
            if let end = displayEnd(lines, i, t) {
                flush()
                if indent < 2 { lastItem = nil }
                out.append(.math(lines[i...end].map { dedent($0, indent) }.joined(separator: "\n"), indent: level(indent)))
                i = end + 1
                continue
            }

            // Pipe tables: consecutive lines starting with "|" (a lone "|" line must also end
            // with "|", so prose such as "|S| is the size of S" stays a paragraph).
            if t.hasPrefix("|") {
                var j = i
                while j < lines.count, trim(lines[j]).hasPrefix("|") { j += 1 }
                if j - i >= 2 || t.hasSuffix("|") {
                    flush()
                    if indent < 2 { lastItem = nil }
                    out.append(.code(lines[i..<j].map { dedent($0, indent) }.joined(separator: "\n"), indent: level(indent)))
                    i = j
                    continue
                }
            }

            // Headings
            if let m = match(headingRegex, line) {
                flush()
                lastItem = nil
                var h = trim((line as NSString).substring(from: m.range.location + m.range.length))
                if let r = h.range(of: #"(^|[ \t]+)#+$"#, options: .regularExpression) { h = trim(String(h[..<r.lowerBound])) }
                out.append(.heading(h, level: min(3, m.range(at: 1).length)))
                i += 1
                continue
            }

            // List items: level = min(3, leading spaces / 2)
            if let m = match(listRegex, line) {
                flush()
                let ns = line as NSString
                let lvl = level(leadingWidth(ns.substring(with: m.range(at: 1))))
                let marker = ns.substring(with: m.range(at: 2))
                let numbered = marker.first?.isNumber ?? false
                item = ([ns.substring(from: m.range.location + m.range.length)], lvl, marker, numbered)
                lastItem = (lvl, numbered)
                i += 1
                continue
            }

            // An indented line joins the open item; after a blank line it continues the item
            // as a paragraph of its own.
            if indent > 0, item != nil { item!.lines.append(dropLeading(line)); i += 1; continue }
            if indent >= 2, para == nil, let li = lastItem {
                item = ([dropLeading(line)], li.level, nil, li.numbered)
                i += 1
                continue
            }
            if para != nil { para!.append(dropLeading(line)); i += 1; continue }

            // A plain line starts a paragraph (and ends any open item).
            flush()
            lastItem = nil
            para = [dropLeading(line)]
            i += 1
        }
        flush()
        return out
    }

    /// A paragraph that is one fully bold line ("**Checks that pass**").
    static func isBoldLine(_ s: String) -> Bool {
        guard !s.contains("\n") else { return false }
        let t = trim(s)
        for d in ["**", "__"] where t.count > 4 && t.hasPrefix(d) && t.hasSuffix(d) {
            let inner = t.dropFirst(2).dropLast(2)
            if !inner.contains(d), let f = inner.first, let l = inner.last, !f.isWhitespace, !l.isWhitespace { return true }
        }
        return false
    }

    // MARK: Styled blocks

    /// A styled block of a message body, with the space above it.
    struct Block: Identifiable {
        enum Kind {
            case paragraph(Inline, boldLine: Bool)
            case heading(Inline, level: Int)
            /// `marker` is "" for a continuation paragraph; `markerWidth` is the marker column.
            case item(Inline, level: Int, marker: String, markerWidth: CGFloat)
            case math(String, indent: Int)
            case code(String, indent: Int)
        }
        let id: Int
        let kind: Kind
        let top: CGFloat
    }

    static func clampedSize(_ s: Double) -> Double { min(18, max(12, s)) }

    /// Inline styles at text size `size`: SF Mono at size×12.5/14 (medium inside strong
    /// emphasis and in headings), math.ink on math.bg, delimiters in ink3.
    static func mathStyle(size: Double, heading: Bool = false) -> MathStyle {
        let mono = size * 12.5 / 14
        let medium = Font.system(size: mono, weight: .medium, design: .monospaced)
        return MathStyle(font: heading ? medium : .system(size: mono, design: .monospaced), strongFont: medium,
                         color: Theme.mathInk, background: Theme.mathBG, delimiter: Theme.ink3)
    }

    static func blocks(_ text: String, size: Double) -> [Block] {
        let body = mathStyle(size: size)
        let head = mathStyle(size: size, heading: true)
        let scale = CGFloat(size / 14)
        var out: [Block] = []
        var prev: RawBlock? = nil
        for (n, raw) in split(text).enumerated() {
            var top: CGFloat = 0
            if let p = prev {
                if case .item = p, case .item(_, _, let marker, _) = raw { top = marker == nil ? 6 : 3 } else { top = 8 }
            }
            let kind: Block.Kind
            switch raw {
            case .paragraph(let s):
                let bold = isBoldLine(s)
                if bold && prev != nil { top += 6 }
                kind = .paragraph(inline(s, style: body), boldLine: bold)
            case .heading(let s, let level):
                if prev != nil { top += 6 }
                kind = .heading(inline(s, style: head), level: level)
            case .item(let s, let level, let marker, let numbered):
                let shown = marker.map { numbered ? $0 : ["•", "◦", "▪"][min(level, 2)] } ?? ""
                kind = .item(inline(s, style: body), level: level, marker: shown, markerWidth: (numbered ? 22 : 14) * scale)
            case .math(let s, let indent):
                kind = .math(s, indent: indent)
            case .code(let s, let indent):
                kind = .code(s, indent: indent)
            }
            out.append(Block(id: n, kind: kind, top: top))
            prev = raw
        }
        return out
    }

    /// The characters a block puts on screen (list markers included), for the self-checks.
    static func plainText(_ b: Block) -> String {
        switch b.kind {
        case .paragraph(let t, _), .heading(let t, _): return String(t.attr.characters)
        case .item(let t, _, let marker, _): return marker + " " + String(t.attr.characters)
        case .math(let s, _), .code(let s, _): return s
        }
    }

    // MARK: Self-checks

    private static func squash(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Headless check: every math span of every message reaches the screen verbatim (up to
    /// whitespace between lines) as inline math, display math or code, and no placeholder is
    /// left behind. Returns (messages, math spans, failures).
    static func selfCheck(_ texts: [String]) -> (Int, Int, [String]) {
        var spans = 0
        var failures: [String] = []
        for t in texts {
            let bs = blocks(t, size: 14)
            var mathText: [String] = []
            for b in bs {
                switch b.kind {
                case .paragraph(let i, _), .heading(let i, _), .item(let i, _, _, _):
                    mathText += i.tokens.filter { $0.kind == .math }.map(\.src)
                case .math(let s, _), .code(let s, _):
                    mathText.append(s)
                }
            }
            let pool = squash(mathText.joined(separator: "\u{1}"))
            for tok in tokens(in: t) where kind(of: tok.src) == .math {
                spans += 1
                if !pool.contains(squash(tok.src)) { failures.append(tok.src) }
            }
            if bs.map(plainText).joined().unicodeScalars.contains(where: isPlaceholderRange) {
                failures.append("placeholder left in: " + String(t.prefix(60)))
            }
        }
        return (texts.count, spans, failures)
    }
}

// MARK: - Render cache

/// Parsed blocks keyed by text hash and text size. While a message streams, the last parse is
/// reused if it is under 100 ms old; the final text is parsed when streaming stops. `owner`
/// identifies the message row (a MessageBody instance), standing in for the message id.
@MainActor final class RenderCache {
    static let shared = RenderCache()
    static let streamInterval: TimeInterval = 0.1

    private struct Key: Hashable {
        let hash: Int
        let length: Int
        let size: Double
    }
    private var finished: [Key: [RichText.Block]] = [:]
    private var order: [Key] = []
    private let capacity = 500
    private var live: [UUID: (time: TimeInterval, size: Double, blocks: [RichText.Block])] = [:]

    func blocks(_ text: String, size: Double, streaming: Bool, owner: UUID) -> [RichText.Block] {
        let key = Key(hash: text.hashValue, length: text.utf8.count, size: size)
        if let b = finished[key] {
            if !streaming { live[owner] = nil }
            return b
        }
        let now = ProcessInfo.processInfo.systemUptime
        if streaming, let l = live[owner], l.size == size, now - l.time < Self.streamInterval { return l.blocks }
        let b = RichText.blocks(text, size: size)
        if streaming {
            if live.count > 64 { live.removeAll() }
            live[owner] = (now, size, b)
        } else {
            live[owner] = nil
            finished[key] = b
            order.append(key)
            if order.count > capacity {
                let drop = order.count - capacity
                for k in order.prefix(drop) { finished[k] = nil }
                order.removeFirst(drop)
            }
        }
        return b
    }
}

// MARK: - Views

/// The body of one chat message (prose, lists, headings, math, code). The transcript column
/// uses only this view; RichText owns how text is parsed and styled.
struct MessageBody: View {
    let text: String
    /// Draw the body in the danger color (agent errors).
    var isError = false
    /// Streaming messages may reuse a parse from the last 100 ms.
    var isStreaming = false
    @AppStorage("textSize") private var textSize = 14.0
    @State private var owner = UUID()
    /// Bumped 100 ms after the last streamed change, so a throttled parse never goes stale.
    @State private var refresh = 0

    var body: some View {
        let size = RichText.clampedSize(textSize)
        let _ = refresh
        let blocks = RenderCache.shared.blocks(text, size: size, streaming: isStreaming, owner: owner)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks) { b in
                RichBlockView(block: b, size: size, color: isError ? Theme.danger : Theme.ink1)
                    .padding(.top, b.top)
            }
        }
        .task(id: isStreaming ? text.utf8.count : -1) {
            guard isStreaming else { return }
            try? await Task.sleep(nanoseconds: UInt64(RenderCache.streamInterval * 1.2 * 1e9))
            if !Task.isCancelled { refresh &+= 1 }
        }
    }
}

/// One block: Paragraph, Heading, ListItem, DisplayMath or CodeBlock.
private struct RichBlockView: View {
    let block: RichText.Block
    let size: Double
    let color: Color

    private var mono: Font { .system(size: size * 12.5 / 14, design: .monospaced) }

    var body: some View {
        switch block.kind {
        case .paragraph(let t, _):
            prose(t.attr, font: .system(size: size, design: .serif))
        case .heading(let t, let level):
            prose(t.attr, font: .system(size: level <= 2 ? size + 1 : size, weight: .semibold, design: .serif))
        case .item(let t, let level, let marker, let width):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: marker)
                    .font(.system(size: size))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize()
                    .frame(minWidth: width, alignment: .leading)
                prose(t.attr, font: .system(size: size, design: .serif))
            }
            .padding(.leading, 16 * CGFloat(level))
        case .math(let raw, let indent):
            verbatimBox(raw, ink: Theme.mathInk)
                .background(Theme.mathBG, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(.leading, 16 * CGFloat(indent))
        case .code(let raw, let indent):
            verbatimBox(raw, ink: Theme.ink1)
                .background(Theme.paperSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
                .padding(.leading, 16 * CGFloat(indent))
        }
    }

    private func prose(_ a: AttributedString, font: Font) -> some View {
        Text(a)
            .font(font)
            .lineSpacing(size * 0.32)
            .foregroundStyle(color)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Raw text in SF Mono that scrolls sideways instead of wrapping (math is never reflowed).
    private func verbatimBox(_ raw: String, ink: Color) -> some View {
        ScrollView(.horizontal) {
            Text(verbatim: raw)
                .font(mono)
                .lineSpacing(3 * size / 14)
                .foregroundStyle(ink)
                .textSelection(.enabled)
                .fixedSize()
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
        }
        .scrollIndicators(.automatic)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Render self-check

extension RichText {
    /// Headless check of the renderer on fixed test strings (see --check-render).
    /// Returns failure descriptions; empty when everything passes.
    static func renderSelfCheck() -> [String] {
        var fails: [String] = []
        struct Case {
            let src: String
            /// Expected math spans, in order.
            let math: [String]
            /// Expected non-math spans (code, commands, "~") in order, when given.
            var others: [String]? = nil
            /// Math expected inside strong emphasis.
            var strong = false
        }
        let cases: [Case] = [
            // Section 7c test strings.
            Case(src: #"$\mathbb P(U<V)=q+\mathbb P(U<V\le M)$"#,
                 math: [#"$\mathbb P(U<V)=q+\mathbb P(U<V\le M)$"#], others: []),
            Case(src: #"$Y_s=Y^{(1)}_{s\wedge\sigma}+Y^{(2)}_s-Y^{(2)}_\sigma$"#,
                 math: [#"$Y_s=Y^{(1)}_{s\wedge\sigma}+Y^{(2)}_s-Y^{(2)}_\sigma$"#], others: []),
            Case(src: #"$a*b*c$, $X^*_t$, $Y^*$"#, math: ["$a*b*c$", "$X^*_t$", "$Y^*$"], others: []),
            Case(src: #"Fig.~3 and Lemma~2 and ~\cite{key}"#, math: [], others: ["~", "~", "~", #"\cite"#]),
            Case(src: #"\{a,b\} and a \* b \* c"#, math: [], others: [#"\{"#, #"\}"#, #"\*"#, #"\*"#]),
            Case(src: "costs $5 and $10", math: [], others: []),
            Case(src: #"$2.15\le M\le3.80$"#, math: [#"$2.15\le M\le3.80$"#], others: []),
            Case(src: #"**holds for $\sigma>M$**"#, math: [#"$\sigma>M$"#], others: [], strong: true),
            Case(src: #"${U<V}$"#, math: [#"${U<V}$"#], others: []),
            Case(src: #"`x_1*y` and \(a_b*c\)"#, math: [#"\(a_b*c\)"#], others: ["`x_1*y`"]),
            Case(src: "a tail ending in $\\mathbb E[", math: [], others: [#"\mathbb"#]),
            Case(src: "$a+\nb$", math: ["$a+\nb$"], others: []),
            Case(src: "$a\n\nb$", math: [], others: []),
            // The same strings in context (protect.swift).
            Case(src: #"Therefore $\mathbb P(U<V)=q+\mathbb P(U<V\le M)$, and"#,
                 math: [#"$\mathbb P(U<V)=q+\mathbb P(U<V\le M)$"#]),
            Case(src: #"Under (2), $Y_s=Y^{(1)}_{s\wedge\sigma}+Y^{(2)}_s-Y^{(2)}_\sigma$ for $s\ge\sigma$ (eq. 5)."#,
                 math: [#"$Y_s=Y^{(1)}_{s\wedge\sigma}+Y^{(2)}_s-Y^{(2)}_\sigma$"#, #"$s\ge\sigma$"#]),
            Case(src: #"See Fig.~3 and Lemma~2 and ~\cite{key}."#, math: []),
            Case(src: #"the set \{a,b\} outside math, and a \* b \* c"#, math: []),
            Case(src: "it costs $5 and $10 today", math: [], others: []),
            Case(src: #"which gives $2.15\le M\le3.80$. With $\sigma\sim\mathrm{Gamma}(2,1)$ (eq. 4), $q=e^{-2M}\le0.014$."#,
                 math: [#"$2.15\le M\le3.80$"#, #"$\sigma\sim\mathrm{Gamma}(2,1)$"#, #"$q=e^{-2M}\le0.014$"#], others: []),
            Case(src: #"**holds for $\sigma>M$** and *italic* text"#, math: [#"$\sigma>M$"#], strong: true),
            Case(src: #"counts in ${U<V}$. Therefore"#, math: [#"${U<V}$"#]),
            Case(src: #"inline `x_1*y` code and \(a_b*c\) and \[ x \]"#, math: [#"\(a_b*c\)"#, #"\[ x \]"#],
                 others: ["`x_1*y`"]),
            Case(src: "streaming tail ending in $\\mathbb E[", math: [], others: [#"\mathbb"#]),
            Case(src: "two lines $a+\nb$ joined, but $a\n\nb$ not", math: ["$a+\nb$"]),
            Case(src: "$$\\sum_{n=0}^{4}4^n = 341$$ inline display, and \\[a*b*c\\] too",
                 math: ["$$\\sum_{n=0}^{4}4^n = 341$$", "\\[a*b*c\\]"]),
        ]
        let style = mathStyle(size: 14)
        func expected(_ c: Case, _ toks: [Token]) -> String {
            var e = c.src.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "*italic*", with: "italic")
            for t in toks where t.kind == .code { e = e.replacingOccurrences(of: t.src, with: String(t.src.dropFirst().dropLast())) }
            return e
        }
        func noSpace(_ s: String) -> String { String(s.filter { !$0.isWhitespace }) }

        for c in cases {
            let name = c.src.debugDescription
            for useMarkdown in [true, false] {
                let r = inline(c.src, style: style, markdown: useMarkdown)
                let path = useMarkdown ? "" : " (fallback)"
                let math = r.tokens.filter { $0.kind == .math }
                if math.map(\.src) != c.math {
                    fails.append("\(name)\(path): math spans \(math.map(\.src)) != \(c.math)")
                }
                if let o = c.others, r.tokens.filter({ $0.kind != .math }).map(\.src) != o {
                    fails.append("\(name)\(path): other spans \(r.tokens.filter { $0.kind != .math }.map(\.src)) != \(o)")
                }
                let plain = String(r.attr.characters)
                let want = useMarkdown ? expected(c, r.tokens)
                    : r.tokens.filter { $0.kind == .code }.reduce(c.src) {
                        $0.replacingOccurrences(of: $1.src, with: String($1.src.dropFirst().dropLast()))
                    }
                if plain != want { fails.append("\(name)\(path): rendered \(plain.debugDescription), want \(want.debugDescription)") }
                if useMarkdown && c.strong && !math.allSatisfy(\.strong) {
                    fails.append("\(name): math inside ** not marked strong")
                }
                // Exactly the math and code characters carry the math background.
                var shaded = ""
                for run in r.attr.runs {
                    let bg: Color? = run.backgroundColor
                    if bg != nil { shaded += String(r.attr[run.range].characters) }
                }
                let wantShaded = r.tokens.map { t -> String in
                    t.kind == .math ? t.src : t.kind == .code ? String(t.src.dropFirst().dropLast()) : ""
                }.joined()
                if shaded != wantShaded {
                    fails.append("\(name)\(path): shaded \(shaded.debugDescription), want \(wantShaded.debugDescription)")
                }
                if plain.unicodeScalars.contains(where: isPlaceholderRange) { fails.append("\(name)\(path): placeholder left") }
            }
            // Through the block renderer: no character lost or added (whitespace aside).
            let toks = inline(c.src, style: style).tokens
            let shown = blocks(c.src, size: 14).map(plainText).joined(separator: "\n")
            if noSpace(shown) != noSpace(expected(c, toks)) {
                fails.append("\(name): blocks show \(shown.debugDescription)")
            }
        }

        // Block structure.
        typealias B = RawBlock
        let structure: [(String, [B])] = [
            ("one\ntwo\n\nthree", [.paragraph("one\ntwo"), .paragraph("three")]),
            ("Intro\n$$\nx^2\n$$\nafter", [.paragraph("Intro"), .math("$$\nx^2\n$$", indent: 0), .paragraph("after")]),
            ("$$x = y$$", [.math("$$x = y$$", indent: 0)]),
            ("$$a$$ and $$b$$", [.paragraph("$$a$$ and $$b$$")]),
            ("$$\\begin{aligned}\na&=b\n\\end{aligned}$$", [.math("$$\\begin{aligned}\na&=b\n\\end{aligned}$$", indent: 0)]),
            ("\\[\na+b\n\\]", [.math("\\[\na+b\n\\]", indent: 0)]),
            ("\\[ a+b \\]", [.math("\\[ a+b \\]", indent: 0)]),
            ("\\begin{align*}\na&=b\\\\\nc&=d\n\\end{align*}\ntext",
             [.math("\\begin{align*}\na&=b\\\\\nc&=d\n\\end{align*}", indent: 0), .paragraph("text")]),
            ("\\begin{equation}x\\end{equation}", [.math("\\begin{equation}x\\end{equation}", indent: 0)]),
            ("streaming\n$$\n\\int_0^1", [.paragraph("streaming"), .math("$$\n\\int_0^1", indent: 0)]),
            ("```swift\nlet a = 1\n  let b = 2\n```\nafter", [.code("let a = 1\n  let b = 2", indent: 0), .paragraph("after")]),
            ("| a | b |\n|---|---|\n| 1 | 2 |\nafter", [.code("| a | b |\n|---|---|\n| 1 | 2 |", indent: 0), .paragraph("after")]),
            ("|S| is the size of S", [.paragraph("|S| is the size of S")]),
            ("# One\n## Two\n### Three\n#### Four\n##### Five",
             [.heading("One", level: 1), .heading("Two", level: 2), .heading("Three", level: 3),
              .heading("Four", level: 3), .paragraph("##### Five")]),
            ("Text:\n- a\n  more a\n  - b\n    - c\n      - d\n        - e\nplain",
             [.paragraph("Text:"), .item("a\nmore a", level: 0, marker: "-", numbered: false),
              .item("b", level: 1, marker: "-", numbered: false), .item("c", level: 2, marker: "-", numbered: false),
              .item("d", level: 3, marker: "-", numbered: false), .item("e", level: 3, marker: "-", numbered: false),
              .paragraph("plain")]),
            ("1. one\n2) two\n* star\n+ plus\n• dot", [
                .item("one", level: 0, marker: "1.", numbered: true), .item("two", level: 0, marker: "2)", numbered: true),
                .item("star", level: 0, marker: "*", numbered: false), .item("plus", level: 0, marker: "+", numbered: false),
                .item("dot", level: 0, marker: "•", numbered: false)]),
            ("1. Item\n\n   continued\n\nAfter", [
                .item("Item", level: 0, marker: "1.", numbered: true), .item("continued", level: 0, marker: nil, numbered: true),
                .paragraph("After")]),
            ("- a\n   - Suggested fix: $x$\n     and more", [
                .item("a", level: 0, marker: "-", numbered: false),
                .item("Suggested fix: $x$\nand more", level: 1, marker: "-", numbered: false)]),
            ("**Bold line**\n- item", [.paragraph("**Bold line**"), .item("item", level: 0, marker: "-", numbered: false)]),
        ]
        for (src, want) in structure {
            let got = split(src)
            if got != want { fails.append("split \(src.debugDescription): \(got) != \(want)") }
        }
        if !isBoldLine("**Checks that pass**") || isBoldLine("**a** and **b**") || isBoldLine("**two\nlines**") {
            fails.append("bold-line detection")
        }
        // Spacing: the bold line gets 6 pt extra; items are 3 pt apart.
        let spaced = blocks("Intro\n\n**Checks**\n- a\n- b", size: 14).map(\.top)
        if spaced != [0, 14, 8, 3] { fails.append("block spacing \(spaced) != [0, 14, 8, 3]") }

        // Render cache: a streaming parse under 100 ms old is reused; the final text is parsed.
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                let cache = RenderCache()
                let owner = UUID()
                let a = cache.blocks("first", size: 14, streaming: true, owner: owner)
                let b = cache.blocks("first second", size: 14, streaming: true, owner: owner)
                let c = cache.blocks("first second", size: 14, streaming: false, owner: owner)
                if a.map(plainText) != ["first"] || b.map(plainText) != ["first"] {
                    fails.append("cache: streaming parse not throttled")
                }
                if c.map(plainText) != ["first second"] { fails.append("cache: final text not parsed") }
                if cache.blocks("first second", size: 16, streaming: false, owner: owner).isEmpty {
                    fails.append("cache: text size not part of the key")
                }
            }
        }
        return fails
    }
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
