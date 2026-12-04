import SwiftUI
import AppKit

/// Chat text: block structure (paragraphs, lists, headings, quotes, rules, display math, code),
/// inline markdown for prose, and LaTeX kept verbatim. Protected spans (math, code, commands,
/// "~") are swapped for placeholder characters before markdown parsing, so a `*`, `_` or `~`
/// in them can never become emphasis or strikethrough, then put back as styled runs.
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
    private static let blankLine = try! NSRegularExpression(pattern: #"\n[ \t]*\n"#)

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
        if tok.first == "$" { return .math }
        // A lone "\(" or "\[" (no closer, matched as backslash-punctuation) is not math.
        if (tok.hasPrefix("\\(") || tok.hasPrefix("\\[")) && tok.count >= 4 { return .math }
        return .command
    }

    private static func hasBlankLine(_ s: String) -> Bool {
        s.contains("\n") && blankLine.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    /// Protected spans of `s` in order. Math with a blank line inside is not math (LaTeX allows
    /// none): a $$ match that holds one is skipped and scanning resumes one character later,
    /// and a \( or \[ match that holds one keeps only its opener, as backslash-punctuation.
    /// The block split never hands a blank line to the inline renderer outside a quote, so
    /// this matters for the whole-text scans (the split and `selfCheck`).
    static func tokens(in s: String) -> [(range: NSRange, src: String)] {
        let ns = s as NSString
        var out: [(range: NSRange, src: String)] = []
        var loc = 0
        while loc < ns.length,
              let m = protectRegex.firstMatch(in: s, options: [.withTransparentBounds],
                                              range: NSRange(location: loc, length: ns.length - loc)) {
            let tok = ns.substring(with: m.range)
            if kind(of: tok) == .math && hasBlankLine(tok) {
                if tok.hasPrefix("$$") {
                    loc = m.range.location + 1
                } else {
                    let opener = NSRange(location: m.range.location, length: 2)
                    out.append((opener, ns.substring(with: opener)))
                    loc = m.range.location + 2
                }
                continue
            }
            out.append((m.range, tok))
            loc = m.range.location + max(m.range.length, 1)
        }
        return out
    }

    /// `tokens(in:)` plus each lone backslash at the end of a line, which markdown would read
    /// as a hard line break and drop. (The spec pattern leaves backslash-whitespace alone.)
    static func protectedSpans(in s: String) -> [(range: NSRange, src: String)] {
        let toks = tokens(in: s)
        let ns = s as NSString
        var breaks: [(range: NSRange, src: String)] = []
        var from = 0
        while from < ns.length {
            let r = ns.range(of: "\\\n", options: .literal, range: NSRange(location: from, length: ns.length - from))
            if r.location == NSNotFound { break }
            if !toks.contains(where: { NSLocationInRange(r.location, $0.range) }) {
                breaks.append((NSRange(location: r.location, length: 1), "\\"))
            }
            from = r.location + 1
        }
        if breaks.isEmpty { return toks }
        return (toks + breaks).sorted { $0.range.location < $1.range.location }
    }

    /// Ranges of the math spans in `s` ($...$, $$...$$, \(...\), \[...\]).
    static func mathRanges(in s: String) -> [Range<String.Index>] {
        tokens(in: s).filter { kind(of: $0.src) == .math }.compactMap { Range($0.range, in: s) }
    }

    /// Placeholder for protected span i: a private-use scalar (planes 15 and 16) that markdown
    /// leaves alone. Only the scalars [base, base + count) are in use for a given string, so
    /// other private-use characters in a message (SF Symbols sit at U+100000 and up) are safe.
    ///
    /// Known limit: a placeholder is not punctuation to CommonMark, whereas `$` and `\` are, so
    /// emphasis that closes right before math loses its flanking. "**Proof.**$x$" keeps its
    /// asterisks, whereas unprotected markdown would bold "Proof.". The pattern is rare, and the
    /// text stays verbatim either way, so it is accepted.
    private static let placeholderBase: UInt32 = 0xF0000
    /// The most spans one string can mask (planes 15 and 16 hold 0x20000 scalars).
    static let maxTokens = Int(0x10FFFF - placeholderBase) + 1
    private static func placeholder(_ i: Int) -> Character {
        Character(Unicode.Scalar(placeholderBase + UInt32(i)) ?? "\u{FFFD}")
    }
    /// The token index that `u` stands for, if it is one of the `count` placeholders in use.
    private static func placeholderIndex(_ u: Unicode.Scalar, count: Int) -> Int? {
        let i = Int(u.value) - Int(placeholderBase)
        return i >= 0 && i < count ? i : nil
    }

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
        let spans = protectedSpans(in: s)
        // Too many spans to mask, or text that already holds a placeholder scalar in use: draw it raw.
        guard spans.count <= maxTokens,
              !s.unicodeScalars.contains(where: { placeholderIndex($0, count: spans.count) != nil }) else {
            return Inline(attr: AttributedString(s), tokens: [])
        }
        let ns = s as NSString
        var masked = ""
        var toks: [Token] = []
        var cur = 0
        for t in spans {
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
            // Markdown swallowed a placeholder somewhere other than a link target: fall through.
        }
        var t = toks
        let (out, found) = restore(AttributedString(masked), &t, style)
        return found == toks.count ? Inline(attr: out, tokens: t) : Inline(attr: AttributedString(s), tokens: [])
    }

    /// Rebuild `a` with every placeholder replaced by its styled span, in the text and in link
    /// targets. Returns the number of distinct placeholders found, so a caller can detect one
    /// lost in parsing.
    private static func restore(_ a: AttributedString, _ toks: inout [Token], _ st: MathStyle) -> (AttributedString, Int) {
        var out = AttributedString()
        var seen = Set<Int>()
        for run in a.runs {
            var attrs = run.attributes
            if let url = run.link, let fixed = restoreURL(url, toks, &seen) { attrs.link = fixed }
            let strong = run.inlinePresentationIntent?.contains(.stronglyEmphasized) ?? false
            var buf = String.UnicodeScalarView()
            for u in String(a[run.range].characters).unicodeScalars {
                if let i = placeholderIndex(u, count: toks.count) {
                    if !buf.isEmpty { out.append(AttributedString(String(buf), attributes: attrs)); buf = .init() }
                    toks[i].strong = strong
                    out.append(styled(toks[i], id: i, strong: strong, base: attrs, st))
                    seen.insert(i)
                } else {
                    buf.append(u)
                }
            }
            if !buf.isEmpty { out.append(AttributedString(String(buf), attributes: attrs)) }
        }
        return (out, seen.count)
    }

    /// A 4-byte UTF-8 sequence for a scalar in planes 15 or 16, percent-encoded.
    private static let encodedPlaceholder = try! NSRegularExpression(pattern: "%[Ff][34](?:%[89ABab][0-9A-Fa-f]){3}")
    private static let urlAllowed = CharacterSet.urlPathAllowed.union(.urlQueryAllowed).union(.urlFragmentAllowed)

    /// `url` with each placeholder in it (the markdown parser percent-encodes them, in bare
    /// autolinks and in "[text](target)" alike) replaced by its span's source, so that
    /// "https://x.edu/~u" keeps its "~". Marks the placeholders found in `seen`. Returns nil
    /// when the URL holds none.
    private static func restoreURL(_ url: URL, _ toks: [Token], _ seen: inout Set<Int>) -> URL? {
        let s = url.absoluteString
        let ns = s as NSString
        var out = ""
        var cur = 0
        for m in encodedPlaceholder.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let bytes = ns.substring(with: m.range).split(separator: "%").compactMap { UInt8($0, radix: 16) }
            guard let u = String(decoding: bytes, as: UTF8.self).unicodeScalars.first,
                  let i = placeholderIndex(u, count: toks.count) else { continue }
            out += ns.substring(with: NSRange(location: cur, length: m.range.location - cur))
            out += urlText(toks[i])
            seen.insert(i)
            cur = m.range.location + m.range.length
        }
        // Raw placeholder scalars, in case a URL keeps them unencoded.
        var tail = ""
        for u in ns.substring(from: cur).unicodeScalars {
            if let i = placeholderIndex(u, count: toks.count) { tail += urlText(toks[i]); seen.insert(i) } else { tail.unicodeScalars.append(u) }
        }
        let rebuilt = out + tail
        guard rebuilt != s else { return nil }
        return URL(string: rebuilt) ?? url
    }

    /// A span's source as it belongs in a URL. A backslash escape stands for the character
    /// after it, as in a markdown link target ("a\_b" is "a_b"); anything not allowed in a URL
    /// is percent-encoded.
    private static func urlText(_ t: Token) -> String {
        var src = t.src
        if t.kind == .command, src.count == 2, let c = src.last, c.isASCII, c.isPunctuation || c.isSymbol {
            src = String(c)
        }
        return src.addingPercentEncoding(withAllowedCharacters: urlAllowed) ?? src
    }

    private static func styled(_ t: Token, id: Int, strong: Bool, base: AttributeContainer, _ st: MathStyle) -> AttributedString {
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
            // Marks the whole span (delimiters too), so a view can draw it typeset instead.
            c[MathRefAttribute.self] = MathRef(id: id, src: t.src)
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
        /// A line that is only "---", "***" or "* * *" (three or more of one of - * _).
        case rule
        /// Consecutive "> " lines, markers removed, joined with "\n".
        case quote(String)
    }

    private static let listRegex = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+•]|\d+[.)])[ \t]+"#)
    // "####" is accepted too: DiscussionFile.append demotes a "### " line in a reply to "#### ",
    // so a stored "####" line was a level-3 heading when it was written.
    private static let headingRegex = try! NSRegularExpression(pattern: #"^ {0,3}(#{1,4})[ \t]+"#)
    private static let quoteRegex = try! NSRegularExpression(pattern: #"^ {0,3}>(?:[ \t]|$)"#)
    private static let beginRegex =
        try! NSRegularExpression(pattern: #"^\\begin\{(equation|align|gather|multline|eqnarray)(\*?)\}"#)

    private static func match(_ re: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))
    }

    /// Width of the leading whitespace in columns. A tab counts 2, one list level.
    private static func leadingWidth<S: StringProtocol>(_ s: S) -> Int {
        var n = 0
        for ch in s {
            if ch == " " { n += 1 } else if ch == "\t" { n += 2 } else { break }
        }
        return n
    }

    private static func dropLeading(_ s: String) -> String {
        String(s.drop(while: { $0 == " " || $0 == "\t" }))
    }

    /// Remove up to `n` columns of leading whitespace (a tab counts 2, as in `leadingWidth`).
    private static func dedent(_ s: String, _ n: Int) -> String {
        var w = 0
        var idx = s.startIndex
        while idx < s.endIndex, w < n, s[idx] == " " || s[idx] == "\t" {
            w += s[idx] == "\t" ? 2 : 1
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

    /// A thematic break: three or more of one of "-", "*", "_", spaces allowed between them.
    private static func isRule(_ t: String, indent: Int) -> Bool {
        guard indent <= 3 else { return false }
        let marks = t.filter { $0 != " " && $0 != "\t" }
        guard marks.count >= 3, let c = marks.first, "-*_".contains(c) else { return false }
        return marks.allSatisfy { $0 == c }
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
    /// The closer search stops at a blank line, since LaTeX allows none in display math.
    /// A bare opener ("$$", "\[", "\begin{align}") with no closer runs to that blank line or to
    /// the end of the text (a streaming tail); an opener with content on its line needs a closer.
    private static func displayEnd(_ lines: [String], _ i: Int, _ t: String) -> Int? {
        func search(_ closes: (String) -> Bool, bare: Bool) -> Int? {
            var j = i + 1
            while j < lines.count {
                let tj = trim(lines[j])
                if tj.isEmpty {
                    // A blank line, or the empty tail after a final newline.
                    if !bare { return nil }
                    var e = j - 1
                    while e > i && trim(lines[e]).isEmpty { e -= 1 }
                    return e
                }
                if closes(tj) { return j }
                j += 1
            }
            return bare ? lines.count - 1 : nil
        }
        if t.hasPrefix("$$") {
            let rest = t.dropFirst(2)
            if trim(String(rest)).isEmpty { return search(closesDollars, bare: true) }
            if let r = rest.range(of: "$$") {
                // "$$...$$" with no other text on the line.
                return nothingAfter(rest[r.upperBound...]) && r.lowerBound > rest.startIndex ? i : nil
            }
            return search(closesDollars, bare: false)
        }
        if t.hasPrefix("\\[") {
            let rest = t.dropFirst(2)
            if trim(String(rest)).isEmpty { return search({ $0.contains("\\]") }, bare: true) }
            if let r = rest.range(of: "\\]") { return nothingAfter(rest[r.upperBound...]) ? i : nil }
            return search({ $0.contains("\\]") }, bare: false)
        }
        if let m = match(beginRegex, t) {
            let ns = t as NSString
            let endTag = "\\end{" + ns.substring(with: m.range(at: 1)) + ns.substring(with: m.range(at: 2)) + "}"
            let rest = ns.substring(from: m.range.location + m.range.length)
            // "\begin{...} ... \end{...}" on one line, with no other text after it.
            if let r = rest.range(of: endTag) { return nothingAfter(rest[r.upperBound...]) ? i : nil }
            return search({ $0.contains(endTag) }, bare: trim(rest).isEmpty)
        }
        return nil
    }

    /// Split a message into blocks, line by line.
    static func split(_ text: String) -> [RawBlock] {
        let norm = text.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = norm.components(separatedBy: "\n")
        // Multi-line inline math in the whole text (UTF-16 ranges). A line that starts inside
        // one continues the open block verbatim, so no block rule can cut the span and expose
        // its "*" or "_" to markdown.
        let multiLineMath = tokens(in: norm).filter { kind(of: $0.src) == .math && $0.src.contains("\n") }.map(\.range)
        var lineStart: [Int] = []
        var offset = 0
        for l in lines { lineStart.append(offset); offset += (l as NSString).length + 1 }

        var out: [RawBlock] = []
        var para: [String]? = nil
        var item: (lines: [String], level: Int, marker: String?, numbered: Bool)? = nil
        var quote: [String]? = nil
        // Where the open paragraph, item or quote starts (UTF-16 offset of its first line).
        var blockStart = 0
        // The most recent list item, so an indented paragraph after a blank line stays in the list.
        var lastItem: (level: Int, numbered: Bool)? = nil

        func flush() {
            if let p = para { out.append(.paragraph(p.joined(separator: "\n"))); para = nil }
            if let it = item {
                out.append(.item(it.lines.joined(separator: "\n"), level: it.level, marker: it.marker, numbered: it.numbered))
                item = nil
            }
            if let q = quote { out.append(.quote(q.joined(separator: "\n"))); quote = nil }
        }

        var i = 0
        while i < lines.count {
            let line = lines[i]
            let t = trim(line)
            let indent = leadingWidth(line)
            let start = lineStart[i]
            if t.isEmpty { flush(); i += 1; continue }

            // Inside multi-line inline math that began in the open block: keep the line whole,
            // leading whitespace included (it is math source). A fence line still opens a fence,
            // since math never holds one and "costs $5" before a fence would otherwise eat it.
            // A "> " line in an open quote goes to the quote branch, which strips the marker.
            if para != nil || item != nil || quote != nil, !t.hasPrefix("```"),
               quote == nil || match(quoteRegex, line) == nil,
               multiLineMath.contains(where: { $0.location >= blockStart && $0.location < start && start < NSMaxRange($0) }) {
                if para != nil { para!.append(line) } else if item != nil { item!.lines.append(line) } else { quote!.append(line) }
                i += 1
                continue
            }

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

            // Rules: "---", "***", "* * *" (before list items, so "* * *" is not a bullet).
            if isRule(t, indent: indent) {
                flush()
                lastItem = nil
                out.append(.rule)
                i += 1
                continue
            }

            // Quotes: consecutive "> " lines form one block.
            if let m = match(quoteRegex, line) {
                let content = (line as NSString).substring(from: m.range.location + m.range.length)
                if quote != nil {
                    quote!.append(content)
                } else {
                    flush()
                    lastItem = nil
                    quote = [content]
                    blockStart = start
                }
                i += 1
                continue
            }

            // List items: level = min(3, leading columns / 2), a tab being one level.
            if let m = match(listRegex, line) {
                flush()
                let ns = line as NSString
                let lvl = level(leadingWidth(ns.substring(with: m.range(at: 1))))
                let marker = ns.substring(with: m.range(at: 2))
                let numbered = marker.first?.isNumber ?? false
                item = ([ns.substring(from: m.range.location + m.range.length)], lvl, marker, numbered)
                blockStart = start
                lastItem = (lvl, numbered)
                i += 1
                continue
            }

            // An indented line joins the open item; after a blank line it continues the item
            // as a paragraph of its own.
            if indent > 0, item != nil { item!.lines.append(dropLeading(line)); i += 1; continue }
            if indent >= 2, para == nil, quote == nil, let li = lastItem {
                item = ([dropLeading(line)], li.level, nil, li.numbered)
                blockStart = start
                i += 1
                continue
            }
            if para != nil { para!.append(dropLeading(line)); i += 1; continue }

            // A plain line starts a paragraph (and ends any open item or quote).
            flush()
            lastItem = nil
            para = [dropLeading(line)]
            blockStart = start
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
            /// `lead` is the leading inset: the text column of the list item the box sits under.
            case math(String, lead: CGFloat)
            case code(String, lead: CGFloat)
            case rule
            case quote(Inline)
        }
        let id: Int
        let kind: Kind
        let top: CGFloat
    }

    static func clampedSize(_ s: Double) -> Double { min(18, max(12, s)) }

    /// Gap between a list marker column and the item text.
    static let markerGap: CGFloat = 6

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
        // The list a nested display-math or code box belongs to: its last item's level and marker width.
        var list: (level: Int, width: CGFloat)? = nil
        func lead(_ indent: Int) -> CGFloat {
            guard indent > 0 else { list = nil; return 0 }
            guard let l = list else { return 16 * CGFloat(indent) }
            // Under the item one level up (or the last item, if that is shallower): its text column.
            return 16 * CGFloat(min(l.level, indent - 1)) + l.width + markerGap
        }
        for (n, raw) in split(text).enumerated() {
            var top: CGFloat = 0
            if let p = prev {
                if case .item = p, case .item(_, _, let marker, _) = raw { top = marker == nil ? 6 : 3 } else { top = 8 }
            }
            let kind: Block.Kind
            switch raw {
            case .paragraph(let s):
                list = nil
                let bold = isBoldLine(s)
                if bold && prev != nil { top += 6 }
                kind = .paragraph(inline(s, style: body), boldLine: bold)
            case .heading(let s, let level):
                list = nil
                if prev != nil { top += 6 }
                kind = .heading(inline(s, style: head), level: level)
            case .item(let s, let level, let marker, let numbered):
                let shown = marker.map { numbered ? $0 : ["•", "◦", "▪"][min(level, 2)] } ?? ""
                let width = (numbered ? 22 : 14) * scale
                list = (level, width)
                kind = .item(inline(s, style: body), level: level, marker: shown, markerWidth: width)
            case .math(let s, let indent):
                kind = .math(s, lead: lead(indent))
            case .code(let s, let indent):
                kind = .code(s, lead: lead(indent))
            case .rule:
                list = nil
                kind = .rule
            case .quote(let s):
                list = nil
                kind = .quote(inline(s, style: body))
            }
            out.append(Block(id: n, kind: kind, top: top))
            prev = raw
        }
        return out
    }

    /// The characters a block puts on screen (list markers included), for the self-checks.
    static func plainText(_ b: Block) -> String {
        switch b.kind {
        case .paragraph(let t, _), .heading(let t, _), .quote(let t): return String(t.attr.characters)
        case .item(let t, _, let marker, _): return marker + " " + String(t.attr.characters)
        case .math(let s, _), .code(let s, _): return s
        case .rule: return ""
        }
    }

    // MARK: Prose and box metrics

    /// Prose metrics for the "messageFont" setting. "serif" (the default) is New York at the
    /// text size with lineSpacing 0.32×size; "sans" is SF Pro at size×13.5/14 with lineSpacing
    /// 4×size/14. Math and code stay SF Mono either way.
    struct ProseStyle: Equatable {
        let sans: Bool
        let size: Double
        let lineSpacing: Double

        init(size: Double, messageFont: String) {
            sans = messageFont == "sans"
            self.size = sans ? size * 13.5 / 14 : size
            lineSpacing = sans ? 4 * size / 14 : size * 0.32
        }

        func font(_ weight: Font.Weight = .regular, plus: Double = 0) -> Font {
            .system(size: size + plus, weight: weight, design: sans ? .default : .serif)
        }

        /// Scale from 10 pt TeX output to this prose, matching x-heights (Computer Modern's is
        /// smaller than New York's and SF Pro's).
        var mathScale: CGFloat { RichText.mathScale(size: size, sans: sans) }
    }

    static func mathScale(size: Double, sans: Bool) -> CGFloat { CGFloat(size / 10) * (sans ? 1.18 : 1.09) }

    /// `attr` as Text, each math span drawn from its typeset image when `tex` has one (and it
    /// is not too wide to sit in a line), otherwise as its styled source. With `tex` nil this
    /// is `Text(attr)`.
    @MainActor static func text(_ attr: AttributedString, tex: MathTeX?, scale: CGFloat, ink: Color,
                                maxWidth: CGFloat = MathTeX.maxInlineWidth) -> Text {
        guard let tex else { return Text(attr) }
        var pieces: [Text] = []
        var typeset = false
        let limit = min(maxWidth, MathTeX.maxInlineWidth)
        for (ref, range) in attr.runs[MathRefAttribute.self] {
            if let ref, let (t, key) = tex.typeset(ref.src), t.size.width * scale <= limit {
                let img = tex.image(t, key: key, scale: scale)
                // Invisible tags around the image let a copied selection be turned back into
                // LaTeX (MathCopy).
                let tag = MathCopy.tag(ref.src)
                pieces.append(Text(verbatim: tag))
                pieces.append(Text(Image(nsImage: img).renderingMode(.template))
                    .baselineOffset(-t.depth * scale)
                    .foregroundStyle(ink)
                    .accessibilityLabel(ref.src))
                // A word joiner, so a line cannot break between the formula and what follows it
                // without a space ("$\sigma$-algebra"); a following space still allows a break.
                pieces.append(Text(verbatim: "\u{2060}" + tag))
                typeset = true
            } else {
                pieces.append(Text(AttributedString(attr[range])))
            }
        }
        guard typeset, let first = pieces.first else { return Text(attr) }
        return pieces.dropFirst().reduce(first) { Text("\($0)\($1)") }
    }

    /// Bottom padding of a display-math or code box: 8 pt, plus the height of a horizontal
    /// scroller when scroll bars take space (legacy style, as with "Show scroll bars: Always"),
    /// so the scroller never covers the last line.
    /// On current macOS the legacy scroller already sits below the text, so both styles get 8.
    static func boxBottomInset(legacyScrollers: Bool) -> CGFloat { 8 }

    // MARK: Self-checks

    private static let lineQuoteMarker = try! NSRegularExpression(pattern: #"\n[ \t]{0,3}>[ \t]?"#)

    /// Whitespace runs collapsed, and a "> " at the start of a line dropped (a quote block
    /// strips it from math that spans quoted lines). Applied to both sides of a comparison.
    private static func squash(_ s: String) -> String {
        let t = lineQuoteMarker.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length),
                                                          withTemplate: "\n")
        return t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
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
                case .paragraph(let i, _), .heading(let i, _), .item(let i, _, _, _), .quote(let i):
                    mathText += i.tokens.filter { $0.kind == .math }.map(\.src)
                case .math(let s, _), .code(let s, _):
                    mathText.append(s)
                case .rule:
                    break
                }
            }
            let pool = squash(mathText.joined(separator: "\u{1}"))
            for tok in tokens(in: t) where kind(of: tok.src) == .math {
                spans += 1
                if !pool.contains(squash(tok.src)) { failures.append(tok.src) }
            }
            // A private-use scalar on screen that the message itself does not hold is a
            // placeholder that was never restored.
            let own = Set(t.unicodeScalars.filter { $0.value >= placeholderBase })
            if bs.map(plainText).joined().unicodeScalars.contains(where: { $0.value >= placeholderBase && !own.contains($0) }) {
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
    /// Parses done so far (for the self-check).
    private(set) var parses = 0

    func blocks(_ text: String, size: Double, streaming: Bool, owner: UUID) -> [RichText.Block] {
        let key = Key(hash: text.hashValue, length: text.utf8.count, size: size)
        if let b = finished[key] {
            if !streaming { live[owner] = nil }
            return b
        }
        let now = ProcessInfo.processInfo.systemUptime
        if streaming, let l = live[owner], l.size == size, now - l.time < Self.streamInterval { return l.blocks }
        let b = RichText.blocks(text, size: size)
        parses += 1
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

/// The body of one chat message (prose, lists, headings, quotes, math, code). The transcript
/// column uses only this view; RichText owns how text is parsed and styled.
struct MessageBody: View {
    let text: String
    /// Draw the body in the danger color (agent errors).
    var isError = false
    /// Streaming messages may reuse a parse from the last 100 ms.
    var isStreaming = false
    @AppStorage("textSize") private var textSize = 14.0
    /// "serif" (New York, the default) or "sans" (SF Pro), from Settings > Reading.
    @AppStorage("messageFont") private var messageFont = "serif"
    @State private var owner = UUID()
    /// Bumped 100 ms after the last streamed change, so a throttled parse never goes stale.
    @State private var refresh = 0
    /// Scroll bars take space (legacy style), so display boxes leave room for their scroller.
    @State private var legacyScrollers = NSScroller.preferredScrollerStyle == .legacy
    /// View > Typeset Math: draw math with TeX instead of as source.
    @AppStorage("typesetMath") private var typesetMath = true
    @ObservedObject private var tex = MathTeX.shared

    var body: some View {
        let size = RichText.clampedSize(textSize)
        let _ = refresh
        let blocks = RenderCache.shared.blocks(text, size: size, streaming: isStreaming, owner: owner)
        let prose = RichText.ProseStyle(size: size, messageFont: messageFont)
        let boxBottom = RichText.boxBottomInset(legacyScrollers: legacyScrollers)
        // A streaming message keeps its source until it is complete (partial spans would each
        // be sent to TeX), and so does an error.
        let typesetter = typesetMath && !isStreaming && !isError && tex.available ? tex : nil
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks) { b in
                RichBlockView(block: b, size: size, prose: prose, boxBottom: boxBottom, isError: isError,
                              tex: typesetter, messageText: text, texGeneration: tex.generation)
                    .padding(.top, b.top)
            }
        }
        .task(id: isStreaming ? text.utf8.count : -1) {
            guard isStreaming else { return }
            try? await Task.sleep(nanoseconds: UInt64(RenderCache.streamInterval * 1.2 * 1e9))
            if !Task.isCancelled { refresh &+= 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
            legacyScrollers = NSScroller.preferredScrollerStyle == .legacy
        }
    }
}

/// One block: Paragraph, Heading, ListItem, Quote, Rule, DisplayMath or CodeBlock.
private struct RichBlockView: View {
    let block: RichText.Block
    let size: Double
    let prose: RichText.ProseStyle
    let boxBottom: CGFloat
    let isError: Bool
    /// Typesets math when set; nil draws math as source.
    let tex: MathTeX?
    /// The whole message, for Copy Message Source in a display equation's menu.
    let messageText: String
    /// MathTeX's batch count. SwiftUI redraws a block only when an input changes, and `tex` is
    /// the same object before and after a batch, so this input carries the change.
    let texGeneration: Int

    private var mono: Font { .system(size: size * 12.5 / 14, design: .monospaced) }
    private var color: Color { isError ? Theme.danger : Theme.ink1 }

    var body: some View {
        switch block.kind {
        case .paragraph(let t, _):
            text(t.attr, font: prose.font(), color: color)
        case .heading(let t, let level):
            text(t.attr, font: prose.font(.semibold, plus: level <= 2 ? 1 : 0), color: color)
        case .item(let t, let level, let marker, let width):
            HStack(alignment: .firstTextBaseline, spacing: RichText.markerGap) {
                Text(verbatim: marker)
                    .font(.system(size: size))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize()
                    .frame(minWidth: width, alignment: .leading)
                text(t.attr, font: prose.font(), color: color)
            }
            .padding(.leading, 16 * CGFloat(level))
        case .quote(let t):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Theme.ink3)
                    .frame(width: 2)
                text(t.attr, font: prose.font(), color: isError ? Theme.danger : Theme.ink2)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .rule:
            Rectangle()
                .fill(Theme.hairline)
                .frame(maxWidth: .infinity)
                .frame(height: 1)
                .padding(.vertical, 4)
                .accessibilityHidden(true)
        case .math(let raw, let lead):
            Group {
                if let tex, let (t, key) = tex.typeset(raw) {
                    typesetBox(tex.image(t, key: key, scale: prose.mathScale), source: raw)
                } else {
                    verbatimBox(raw, ink: Theme.mathInk)
                }
            }
            .background(Theme.mathBG, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .padding(.leading, lead)
        case .code(let raw, let lead):
            verbatimBox(raw, ink: Theme.ink1)
                .background(Theme.paperSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
                .padding(.leading, lead)
        }
    }

    private func text(_ a: AttributedString, font: Font, color: Color) -> some View {
        MathText(attr: a, tex: tex, texGeneration: texGeneration, scale: prose.mathScale, ink: color)
            .font(font)
            .lineSpacing(prose.lineSpacing)
            .foregroundStyle(color)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Raw text in SF Mono that scrolls sideways instead of wrapping (math is never reflowed).
    /// A box whose text fits is drawn without a scroll view. Otherwise the text sits in a
    /// horizontal scroll view with no vertical axis that does not bounce, so a vertical wheel
    /// or trackpad scroll over it goes on to the transcript, and its bottom inset leaves room
    /// for a legacy (always visible) horizontal scroller.
    private func verbatimBox(_ raw: String, ink: Color) -> some View {
        ViewThatFits(in: .horizontal) {
            boxText(raw, ink: ink, bottom: 8)
            ScrollView(.horizontal) {
                boxText(raw, ink: ink, bottom: boxBottom)
            }
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Typeset display math, centered in its box; it scrolls sideways when wider than the
    /// column, like the source box. The context menu copies the LaTeX source.
    private func typesetBox(_ img: NSImage, source: String) -> some View {
        func content(bottom: CGFloat) -> some View {
            Image(nsImage: img)
                .renderingMode(.template)
                .foregroundStyle(Theme.ink1)
                .fixedSize()
                .padding(.top, 10)
                .padding(.bottom, bottom + 2)
                .padding(.horizontal, 12)
        }
        return ViewThatFits(in: .horizontal) {
            content(bottom: 8)
                .frame(maxWidth: .infinity)
            ScrollView(.horizontal) {
                content(bottom: boxBottom)
            }
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(source)
        .contextMenu {
            // This menu replaces the row's, so it repeats the row's item.
            Button("Copy LaTeX") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(source, forType: .string)
            }
            Button("Copy Message Source") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(messageText, forType: .string)
            }
        }
        .accessibilityLabel(source)
    }

    private func boxText(_ raw: String, ink: Color, bottom: CGFloat) -> some View {
        Text(verbatim: raw)
            .font(mono)
            .lineSpacing(3 * size / 14)
            .foregroundStyle(ink)
            .textSelection(.enabled)
            .fixedSize()
            .padding(.top, 8)
            .padding(.bottom, bottom)
            .padding(.horizontal, 10)
    }
}

/// A paragraph with typeset math that knows its width: an inline formula wider than the
/// line it would sit in keeps its source, which wraps, so nothing is cut off at the edge.
struct MathText: View {
    let attr: AttributedString
    let tex: MathTeX?
    /// MathTeX's batch count, so this view redraws after a batch (see RichBlockView).
    let texGeneration: Int
    let scale: CGFloat
    let ink: Color
    @State private var width: CGFloat = 0

    var body: some View {
        RichText.text(attr, tex: tex, scale: scale, ink: ink, maxWidth: width > 0 ? width - 2 : MathTeX.maxInlineWidth)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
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
            // Review 12: a backslash before a newline is kept (markdown would drop it as a hard break).
            Case(src: "ends in a backslash \\\nnext **b**", math: [], others: ["\\"]),
            Case(src: "two \\\\\nthree \\\\\\\nfour", math: [], others: ["\\\\", "\\\\", "\\"]),
            // Review 2: multi-line inline math whose next line looks like a list item, a heading,
            // a table row or a display opener stays one span, with its "*" and indentation intact.
            Case(src: "we bound $\\sum_i a_i\n- b*c*$ by", math: ["$\\sum_i a_i\n- b*c*$"], others: []),
            Case(src: "so $a\n+ b_1*c_2*d$ holds", math: ["$a\n+ b_1*c_2*d$"], others: []),
            Case(src: "inline $$a\n+ b*c*$$ display", math: ["$$a\n+ b*c*$$"], others: []),
            Case(src: "paren \\(a\n+ b*c*\\) form", math: ["\\(a\n+ b*c*\\)"], others: []),
            Case(src: "the set $\\{x\n| x*y* > 0\\}$ here", math: ["$\\{x\n| x*y* > 0\\}$"]),
            Case(src: "level $a\n# b*c*$ ok", math: ["$a\n# b*c*$"], others: []),
            Case(src: "keep $x+\n   y*z*$ spaces", math: ["$x+\n   y*z*$"], others: []),
            // Review 7: other private-use characters (SF Symbols at U+100000 and up) do not turn styling off.
            Case(src: "symbol \u{100000} with $a*b*$ and **bold**", math: ["$a*b*$"], others: []),
            // \[ ... \] across a blank line is not math, and its opener stays protected.
            Case(src: "\\[ a\n\nb \\]", math: [], others: ["\\[", "\\]"]),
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
                let own = Set(c.src.unicodeScalars)
                if plain.unicodeScalars.contains(where: { $0.value >= placeholderBase && !own.contains($0) }) {
                    fails.append("\(name)\(path): placeholder left")
                }
            }
            // Through the block renderer: no character lost or added (whitespace aside), and
            // every expected math span reaches the screen whole.
            let toks = inline(c.src, style: style).tokens
            let bs = blocks(c.src, size: 14)
            let shown = bs.map(plainText).joined(separator: "\n")
            if noSpace(shown) != noSpace(expected(c, toks)) {
                fails.append("\(name): blocks show \(shown.debugDescription)")
            }
            let (_, _, blockFails) = selfCheck([c.src])
            if !blockFails.isEmpty { fails.append("\(name): selfCheck \(blockFails)") }
        }

        // Review 1: a "~" (or a backslash escape) in a link target is put back into the URL, the
        // paragraph keeps its markdown, and nothing falls back to raw text.
        let links: [(src: String, shown: String, url: String)] = [
            ("see https://www.cs.x.edu/~name/ for **more**", "see https://www.cs.x.edu/~name/ for more", "https://www.cs.x.edu/~name/"),
            ("[home](https://x.edu/~u) and **more**", "home and more", "https://x.edu/~u"),
            ("[a](https://x.edu/~u/~v?q=1) **b**", "a b", "https://x.edu/~u/~v?q=1"),
            ("[t](https://x.edu/a\\_b) **b**", "t b", "https://x.edu/a_b"),
            ("<https://x.edu/~u> and **more**", "https://x.edu/~u and more", "https://x.edu/~u"),
        ]
        for l in links {
            let r = inline(l.src, style: style)
            let plain = String(r.attr.characters)
            let urls = Set(r.attr.runs.compactMap { $0.link?.absoluteString })
            let bold = r.attr.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) ?? false }
            if plain != l.shown || urls != [l.url] || !bold {
                fails.append("link \(l.src.debugDescription): shown \(plain.debugDescription), urls \(urls), bold \(bold)")
            }
        }

        // Review 7: a placeholder collision falls back to raw text, and too many spans to mask do too.
        let clash = "clash \u{F0000} with $x$"
        if String(inline(clash, style: style).attr.characters) != clash { fails.append("placeholder collision not drawn raw") }
        let many = String(repeating: "~", count: maxTokens + 1)
        let manyR = inline(many, style: style)
        if !manyR.tokens.isEmpty || String(manyR.attr.characters) != many { fails.append("over \(maxTokens) spans not drawn raw") }
        if selfCheck(["symbol \u{100000} with $x$"]).2.count != 0 { fails.append("selfCheck: false failure on U+100000") }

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
            ("\\begin{equation} x \\end{equation}.", [.math("\\begin{equation} x \\end{equation}.", indent: 0)]),
            ("streaming\n$$\n\\int_0^1", [.paragraph("streaming"), .math("$$\n\\int_0^1", indent: 0)]),
            ("streaming\n\\begin{align}\na&=b", [.paragraph("streaming"), .math("\\begin{align}\na&=b", indent: 0)]),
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
            // Review 2: a line that starts inside multi-line inline math continues the open block verbatim.
            ("we bound $\\sum_i a_i\n- b*c*$ by", [.paragraph("we bound $\\sum_i a_i\n- b*c*$ by")]),
            ("so $a\n+ b_1*c_2*d$", [.paragraph("so $a\n+ b_1*c_2*d$")]),
            ("x $$a\n+ b$$ y", [.paragraph("x $$a\n+ b$$ y")]),
            ("x \\(a\n+ b\\) y", [.paragraph("x \\(a\n+ b\\) y")]),
            ("x $$a\n$$\nb$$ y", [.paragraph("x $$a\n$$\nb$$ y")]),
            ("- item $x\n  - y*z*$ end\n- next", [
                .item("item $x\n  - y*z*$ end", level: 0, marker: "-", numbered: false),
                .item("next", level: 0, marker: "-", numbered: false)]),
            ("a $x+\n   y$ b", [.paragraph("a $x+\n   y$ b")]),
            ("cost $5\n```\nx$y\n```", [.paragraph("cost $5"), .code("x$y", indent: 0)]),
            // Review 3: the display-math closer search stops at a blank line.
            ("$$a + b\n\ntext paragraph\n\n$$y$$",
             [.paragraph("$$a + b"), .paragraph("text paragraph"), .math("$$y$$", indent: 0)]),
            ("\\[ a + b\nprose\n\nlater \\(x\\) and \\[y\\] inline",
             [.paragraph("\\[ a + b\nprose"), .paragraph("later \\(x\\) and \\[y\\] inline")]),
            ("\\begin{equation} x = 1\nwhere x is", [.paragraph("\\begin{equation} x = 1\nwhere x is")]),
            ("$$\nx^2\n\nafter", [.math("$$\nx^2", indent: 0), .paragraph("after")]),
            ("\\begin{align}\na&=b\n\nafter", [.math("\\begin{align}\na&=b", indent: 0), .paragraph("after")]),
            ("$$\nx^2\n", [.math("$$\nx^2", indent: 0)]),
            // Review 4: "\begin{...} ... \end{...}" followed by prose is not display math.
            ("\\begin{equation} x \\end{equation} and more", [.paragraph("\\begin{equation} x \\end{equation} and more")]),
            // Review 9: a tab is one list level.
            ("- a\n\t- b\n\t\t- c", [
                .item("a", level: 0, marker: "-", numbered: false), .item("b", level: 1, marker: "-", numbered: false),
                .item("c", level: 2, marker: "-", numbered: false)]),
            ("- a\n\t```\n\t\tcode\n\t```", [.item("a", level: 0, marker: "-", numbered: false), .code("\tcode", indent: 1)]),
            // Review 12: rules and quotes.
            ("a\n\n---\n\n* * *\n***\nb", [.paragraph("a"), .rule, .rule, .rule, .paragraph("b")]),
            ("- a\n- - -\n___", [.item("a", level: 0, marker: "-", numbered: false), .rule, .rule]),
            ("-- not a rule\n**bold**", [.paragraph("-- not a rule\n**bold**")]),
            ("> one $a*b*$\n> two\nafter", [.quote("one $a*b*$\ntwo"), .paragraph("after")]),
            ("Intro\n> quoted\n>\n> more", [.paragraph("Intro"), .quote("quoted\n\nmore")]),
            ("x >= 3\n>= 4", [.paragraph("x >= 3\n>= 4")]),
            ("> we have $a\n> + b*c*$ ok\n> $x\n+ y$ lazy", [.quote("we have $a\n+ b*c*$ ok\n$x\n+ y$ lazy")]),
            ("we have $a\n> b$ here", [.paragraph("we have $a\n> b$ here")]),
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

        // Quote blocks render inline markdown and math as usual.
        if case .quote(let q) = blocks("> **b** and $a*b*$", size: 14).first?.kind {
            if String(q.attr.characters) != "b and $a*b*$" || q.tokens.map(\.src) != ["$a*b*$"] {
                fails.append("quote inline: \(String(q.attr.characters).debugDescription)")
            }
        } else { fails.append("quote block missing") }
        let quoted = selfCheck(["> we have $a\n> + b*c*$ ok\n> $x\n+ y$ lazy"])
        if quoted.1 != 2 || !quoted.2.isEmpty { fails.append("selfCheck on quoted multi-line math: \(quoted)") }

        // Review 8: a box under a list item lines up with the item's text column
        // (16 × level + marker column + 6).
        func leads(_ s: String, size: Double = 14) -> [CGFloat] {
            blocks(s, size: size).compactMap {
                switch $0.kind {
                case .math(_, let l), .code(_, let l): return l
                default: return nil
                }
            }
        }
        let leadCases: [(String, Double, [CGFloat])] = [
            ("- a\n  $$\n  x\n  $$", 14, [20]),
            ("1. a\n   $$x$$", 14, [28]),
            ("- a\n  - b\n    ```\n    code\n    ```", 14, [36]),
            ("- a\n  - b\n  $$x$$", 14, [20]),
            ("- a\n  $$x$$", 18, [14 * 18 / 14 + 6]),
            ("$$x$$", 14, [0]),
            ("text\n\n    ```\n    code\n    ```", 14, [32]),
        ]
        for (src, size, want) in leadCases where leads(src, size: size) != want {
            fails.append("box lead \(src.debugDescription) at \(size): \(leads(src, size: size)) != \(want)")
        }

        // Review 11: the "messageFont" setting.
        let sans = ProseStyle(size: 14, messageFont: "sans"), serif = ProseStyle(size: 14, messageFont: "serif")
        if !sans.sans || sans.size != 13.5 || sans.lineSpacing != 4 { fails.append("sans prose style \(sans)") }
        if serif.sans || serif.size != 14 || abs(serif.lineSpacing - 4.48) > 1e-9 { fails.append("serif prose style \(serif)") }
        if ProseStyle(size: 18, messageFont: "sans").lineSpacing != 4 * 18.0 / 14 { fails.append("sans line spacing does not scale") }
        if ProseStyle(size: 14, messageFont: "other") != serif { fails.append("unknown messageFont is not serif") }

        // Review 10: a legacy scroller gets its own room below the last line.
        if boxBottomInset(legacyScrollers: false) != 8 || boxBottomInset(legacyScrollers: true) != 8 {
            fails.append("box bottom inset")
        }

        // Render cache: a streaming parse under 100 ms old is reused; the final text is parsed
        // once; another text size is a separate entry (review 6: count the parses).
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
                let n = cache.parses
                _ = cache.blocks("first second", size: 14, streaming: false, owner: owner)
                if cache.parses != n { fails.append("cache: finished text parsed again") }
                _ = cache.blocks("first second", size: 16, streaming: false, owner: owner)
                if cache.parses != n + 1 { fails.append("cache: text size not part of the key") }
                _ = cache.blocks("first second", size: 16, streaming: false, owner: owner)
                if cache.parses != n + 1 { fails.append("cache: size-16 entry not reused") }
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
