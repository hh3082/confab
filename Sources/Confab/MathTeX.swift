import SwiftUI
import AppKit

/// A math span typeset by the local TeX installation: one PDF page, cropped to the formula.
struct TypesetMath {
    /// Keeps the page's document alive (a CGPDFPage does not retain it).
    let document: CGPDFDocument
    let page: CGPDFPage
    /// The part of the page drawn: TeX's box for the formula with a hairline margin, widened to
    /// any ink that overhangs it, in PDF points (1/72 in) for 10 pt TeX fonts.
    let crop: CGRect
    /// Distance from the formula's baseline to the bottom of `crop`, in PDF points.
    let depth: CGFloat
    var size: CGSize { crop.size }
}

/// Marks the characters of one math span in a rendered string (its delimiters and body), so
/// the view can swap the span for its typeset image.
struct MathRef: Hashable {
    let id: Int
    let src: String
}

enum MathRefAttribute: AttributedStringKey {
    typealias Value = MathRef
    static let name = "roundtable.mathRef"
}

/// Typesets math spans with pdflatex in the background, batching what the visible messages
/// ask for. A span that TeX rejects, that uses a command outside the math whitelist, or that
/// is still being streamed keeps its source display. Results live in memory for the session.
@MainActor final class MathTeX: ObservableObject {
    static let shared = MathTeX()

    /// Bumped after each batch, so views showing math redraw.
    @Published private(set) var generation = 0

    struct Key: Hashable {
        /// The TeX source placed inside `$\displaystyle ...$` or `$...$`.
        let body: String
        let display: Bool
    }

    private var done: [Key: TypesetMath] = [:]
    private var failed: Set<Key> = []
    /// Spans refused before TeX saw them (for the self-check's report).
    private(set) var refused = 0
    private var pending: [Key] = []
    private var pendingSet: Set<Key> = []
    private var running = false
    private var scheduled = false
    private struct ImageKey: Hashable { let key: Key; let scale: Int }
    private var images: [ImageKey: NSImage] = [:]
    /// The pdflatex run in progress, stopped when the app quits.
    private var process: StreamingProcess?
    private var quitObserver: NSObjectProtocol?

    /// pdflatex is installed.
    let installed = Shell.which("pdflatex") != nil
    /// Why TeX was turned off for the session (a run that could not load its preamble, for
    /// example a TeX install without the preview package). Nil while TeX works.
    private(set) var broken: String?
    var available: Bool { installed && broken == nil }

    /// Most spans one pdflatex run takes.
    static let batchLimit = 300
    /// Inline images wider than this many points keep their source, whatever the column width.
    nonisolated static let maxInlineWidth: CGFloat = 520

    var isIdle: Bool { pending.isEmpty && !running && !scheduled }
    /// ROUNDTABLE_TEX_LOG: print each batch's size to stderr (layout checks).
    static let log = ProcessInfo.processInfo.environment["ROUNDTABLE_TEX_LOG"] != nil

    private init() {
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                              object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MathTeX.shared.process?.terminateNow() }
        }
    }

    /// The typeset form of a math span (delimiters included), or nil while it is queued, when
    /// TeX failed on it, or when it is not plain math. Queues the span the first time.
    func typeset(_ src: String) -> (TypesetMath, Key)? {
        guard available, let key = Self.key(for: src) else { return nil }
        if let t = done[key] { return (t, key) }
        if failed.contains(key) || pendingSet.contains(key) { return nil }
        guard Self.allowed(key.body) else {
            failed.insert(key)
            refused += 1
            return nil
        }
        pending.append(key)
        pendingSet.insert(key)
        schedule()
        return nil
    }

    /// Forgets failures (and a broken TeX), so they are tried again: View > Typeset Math was
    /// turned back on, perhaps after the TeX install was fixed.
    func reset() {
        failed.removeAll()
        broken = nil
        refused = 0
        generation &+= 1
    }

    /// An image of `t` at `scale` × its 10 pt size, drawn as a template (it takes the text color).
    func image(_ t: TypesetMath, key: Key, scale: CGFloat) -> NSImage {
        let ik = ImageKey(key: key, scale: Int((scale * 100).rounded()))
        if let img = images[ik] { return img }
        let size = CGSize(width: (t.size.width * scale * 2).rounded(.up) / 2,
                          height: (t.size.height * scale * 2).rounded(.up) / 2)
        let page = t.page, doc = t.document, box = t.crop
        let img = NSImage(size: size, flipped: false) { rect in
            _ = doc
            guard let ctx = NSGraphicsContext.current?.cgContext, box.width > 0, box.height > 0 else { return false }
            ctx.saveGState()
            ctx.clip(to: rect)
            ctx.scaleBy(x: rect.width / box.width, y: rect.height / box.height)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.drawPDFPage(page)
            ctx.restoreGState()
            return true
        }
        img.isTemplate = true
        if images.count > 4000 { images.removeAll() }
        images[ik] = img
        return img
    }

    // MARK: Source to key

    private static let envRegex = try! NSRegularExpression(
        pattern: #"^\\begin\{(equation|align|gather|multline|eqnarray)(\*?)\}([\s\S]*)\\end\{\1\2\}$"#)
    private static let dropRegex = try! NSRegularExpression(pattern: #"\\(label|tag\*?)\{[^{}]*\}|\\(nonumber|notag)(?![a-zA-Z])"#)
    /// Punctuation after a display closer ("$$x=1$$." or "\end{equation},"), which the block
    /// splitter accepts as part of the block.
    private static let trailingRegex = try! NSRegularExpression(pattern: #"^([\s\S]*?(?:\$\$|\\\]|\\end\{[a-z]+\*?\}))\s*([.,;:])$"#)

    /// The key for a span: its body without delimiters, and whether it is display math.
    /// Display environments become the matching inner environment (align → aligned, split →
    /// aligned); labels, tags and \nonumber are dropped; punctuation after a display closer is
    /// set at the end of the formula. Nil for an unclosed span (a streaming tail).
    static func key(for src: String) -> Key? {
        var s = src.trimmingCharacters(in: .whitespacesAndNewlines)
        var punctuation = ""
        if let m = trailingRegex.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) {
            let ns = s as NSString
            punctuation = ns.substring(with: m.range(at: 2))
            s = ns.substring(with: m.range(at: 1))
        }
        let ns = s as NSString
        if let m = envRegex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) {
            let env = ns.substring(with: m.range(at: 1))
            var body = ns.substring(with: m.range(at: 3))
            switch env {
            case "equation": break
            case "align": body = "\\begin{aligned}" + body + "\\end{aligned}"
            case "gather": body = "\\begin{gathered}" + body + "\\end{gathered}"
            case "multline": body = "\\begin{multlined}" + body + "\\end{multlined}"
            default: return nil   // eqnarray: no math-mode equivalent
            }
            return display(body, punctuation)
        }
        let (open, body, close) = RichText.delimiters(s)
        guard !open.isEmpty, !close.isEmpty else { return nil }
        if open == "$$" || open == "\\[" { return display(body, punctuation) }
        guard punctuation.isEmpty else { return nil }
        return clean(body).map { Key(body: $0, display: false) }
    }

    private static func display(_ body: String, _ punctuation: String) -> Key? {
        var b = dropRegex.stringByReplacingMatches(in: body, range: NSRange(location: 0, length: (body as NSString).length), withTemplate: "")
        // split needs a display environment around it; inside $\displaystyle ...$ it errors.
        b = b.replacingOccurrences(of: "\\begin{split}", with: "\\begin{aligned}")
            .replacingOccurrences(of: "\\end{split}", with: "\\end{aligned}")
        return clean(b).map { Key(body: $0 + punctuation, display: true) }
    }

    private static func clean(_ body: String) -> String? {
        let t = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    // MARK: What TeX may see

    /// Control words a formula may use: math symbols, operators, fonts, accents, spacing and
    /// text inside \text{...}. Anything else (definitions, file access, hooks, primitives that
    /// change TeX's state for later formulas in the same run) keeps the span as source.
    static let allowedWords: Set<String> = {
        let words = """
        alpha beta gamma delta epsilon varepsilon zeta eta theta vartheta iota kappa varkappa lambda mu nu xi
        omicron pi varpi rho varrho sigma varsigma tau upsilon phi varphi chi psi omega digamma
        Gamma Delta Theta Lambda Xi Pi Sigma Upsilon Phi Psi Omega
        varGamma varDelta varTheta varLambda varXi varPi varSigma varUpsilon varPhi varPsi varOmega
        leq geq le ge ll gg lll ggg neq ne approx approxeq sim simeq cong equiv propto prec succ preceq succeq
        precsim succsim subset supset subseteq supseteq subsetneq supsetneq subseteqq supseteqq varsubsetneq
        varsupsetneq sqsubset sqsupset sqsubseteq sqsupseteq in ni notin owns mid nmid parallel nparallel perp
        vdash dashv vDash Vdash models smile frown asymp doteq doteqdot bowtie lesssim gtrsim lessapprox
        gtrapprox leqslant geqslant leqq geqq eqslantless eqslantgtr lessgtr gtrless ltimes rtimes lhd rhd
        unlhd unrhd triangleleft triangleright trianglelefteq trianglerighteq vartriangleleft vartriangleright
        ntriangleleft ntriangleright nleq ngeq nless ngtr nsim ncong nsubseteq nsupseteq nprec nsucc
        coloneqq eqqcolon Coloneqq vcentcolon colon thicksim thickapprox backsim backsimeq circeq triangleq
        risingdotseq fallingdotseq eqcirc between pitchfork therefore because
        pm mp times div cdot cdotp ldotp ast star circ bullet oplus ominus otimes oslash odot bigcirc dagger
        ddagger amalg cap cup uplus sqcap sqcup vee wedge lor land setminus smallsetminus wr diamond
        bigtriangleup bigtriangledown boxplus boxminus boxtimes boxdot dotplus divideontimes centerdot
        intercal barwedge veebar curlyvee curlywedge Cap Cup
        sum prod coprod int iint iiint iiiint idotsint oint bigcap bigcup bigsqcup bigvee bigwedge bigodot
        bigotimes bigoplus biguplus
        leftarrow rightarrow to gets leftrightarrow Leftarrow Rightarrow Leftrightarrow longleftarrow
        longrightarrow longleftrightarrow Longleftarrow Longrightarrow Longleftrightarrow mapsto longmapsto
        hookleftarrow hookrightarrow leftharpoonup rightharpoonup leftharpoondown rightharpoondown
        rightleftharpoons leftrightharpoons uparrow downarrow updownarrow Uparrow Downarrow Updownarrow
        nearrow searrow swarrow nwarrow implies impliedby iff rightsquigarrow leadsto twoheadrightarrow
        twoheadleftarrow rightarrowtail leftarrowtail circlearrowleft circlearrowright curvearrowleft
        curvearrowright upharpoonleft upharpoonright downharpoonleft downharpoonright nrightarrow nleftarrow
        nRightarrow nLeftarrow nleftrightarrow nLeftrightarrow dashrightarrow dashleftarrow leftleftarrows
        rightrightarrows leftrightarrows rightleftarrows Lsh Rsh multimap
        xrightarrow xleftarrow xmapsto xRightarrow xLeftarrow xleftrightarrow xLeftrightarrow
        xhookrightarrow xhookleftarrow
        infty partial nabla forall exists nexists emptyset varnothing neg lnot top bot ell hbar hslash Re Im
        aleph beth gimel daleth wp prime backprime angle measuredangle sphericalangle triangle square
        blacksquare lozenge blacklozenge Box Diamond clubsuit diamondsuit heartsuit spadesuit flat natural
        sharp surd checkmark complement mho eth Finv Game circledS imath jmath dag ddag S P
        dots ldots cdots vdots ddots dotsc dotsb dotsm dotsi dotso
        vert Vert lvert rvert lVert rVert langle rangle lfloor rfloor lceil rceil lbrace rbrace lbrack rbrack
        backslash ulcorner urcorner llcorner lrcorner
        hat widehat check tilde widetilde acute grave dot ddot dddot ddddot breve bar vec mathring overline
        underline overbrace underbrace overleftarrow overrightarrow overleftrightarrow underleftarrow
        underrightarrow underleftrightarrow
        mathbb mathcal mathfrak mathrm mathbf mathit mathsf mathtt mathnormal boldsymbol bm pmb
        text textbf textit textrm textsf texttt textup textnormal textsc emph mbox rm bf it sf tt cal
        frac dfrac tfrac cfrac binom dbinom tbinom genfrac sqrt root of over atop choose brace brack
        quad qquad hspace kern mkern mskip hskip thinspace medspace thickspace negthinspace negmedspace
        negthickspace enspace enskip phantom hphantom vphantom smash mathstrut strut nobreak relax
        left right middle big Big bigg Bigg bigl bigr Bigl Bigr biggl biggr Biggl Biggr bigm Bigm biggm Biggm
        mathop mathbin mathrel mathord mathopen mathclose mathpunct mathinner operatorname limits nolimits
        displaystyle textstyle scriptstyle scriptscriptstyle
        lim liminf limsup varliminf varlimsup varinjlim varprojlim arg deg det dim exp gcd hom inf ker lg ln
        log max min Pr sec sin sinh sup tan tanh cos cosh cot coth csc arcsin arccos arctan
        pmod bmod pod mod not
        overset underset stackrel sideset substack boxed fbox
        mathrlap mathllap mathclap smashoperator prescript adjustlimits
        hline cline multicolumn
        """
        return Set(words.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
    }()

    /// Environments allowed inside a formula (all of them work in math mode).
    static let allowedEnvironments: Set<String> = [
        "aligned", "alignedat", "gathered", "split", "multlined", "cases", "dcases", "rcases",
        "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix",
        "matrix*", "pmatrix*", "bmatrix*", "Bmatrix*", "vmatrix*", "Vmatrix*", "dcases*",
        "array", "subarray",
    ]

    /// Control symbols (a backslash and one non-letter) allowed in a formula.
    private static let allowedSymbols: Set<Character> = Set(",;:!{}|_&%#$\\ '\"^`~-/@.=\n")

    /// The body is plain math TeX may see: every control word on the whitelist, \begin and
    /// \end only for math environments, no macro parameter (#), comment (%), unescaped $, ^^
    /// notation or blank line, balanced braces, and not too long.
    static func allowed(_ body: String) -> Bool {
        guard body.utf16.count <= 4000, !body.contains("\n\n"), !body.contains("^^") else { return false }
        let chars = Array(body)
        var depth = 0
        var i = 0
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "\\":
                guard i + 1 < chars.count else { return false }
                let next = chars[i + 1]
                if next.isASCII && next.isLetter {
                    var j = i + 1
                    while j < chars.count, chars[j].isASCII, chars[j].isLetter { j += 1 }
                    let word = String(chars[(i + 1)..<j])
                    if word == "begin" || word == "end" {
                        // \begin{name} or \end{name}, name on the environment list.
                        var k = j
                        while k < chars.count, chars[k] == " " { k += 1 }
                        guard k < chars.count, chars[k] == "{",
                              let close = chars[(k + 1)...].firstIndex(of: "}") else { return false }
                        let name = String(chars[(k + 1)..<close])
                        guard allowedEnvironments.contains(name) else { return false }
                        // The braces of \begin{...} are balanced and need not be counted.
                        i = close + 1
                        continue
                    }
                    guard allowedWords.contains(word) else { return false }
                    i = j
                    continue
                }
                guard allowedSymbols.contains(next) else { return false }
                i += 2
                continue
            case "%", "#", "$":
                return false
            case "{":
                depth += 1
            case "}":
                depth -= 1
                if depth < 0 { return false }
            default:
                break
            }
            i += 1
        }
        return depth == 0
    }

    // MARK: Batches

    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.runBatch()
        }
    }

    private func runBatch() {
        guard !running, !pending.isEmpty, available else {
            if broken != nil { pending.removeAll(); pendingSet.removeAll() }
            return
        }
        let batch = Array(pending.prefix(Self.batchLimit))
        pending.removeFirst(batch.count)
        running = true
        Task { @MainActor in
            let results = await self.render(batch)
            for (k, r) in zip(batch, results) {
                pendingSet.remove(k)
                switch r {
                case .typeset(let t): done[k] = t
                case .failed: failed.insert(k)
                case .notRun: break   // TeX broke: not cached, tried again after reset()
                }
            }
            running = false
            if Self.log {
                let n = results.filter { if case .typeset = $0 { return true } else { return false } }.count
                FileHandle.standardError.write("MathTeX batch: \(batch.count) spans, \(n) typeset\(broken.map { "; TeX off: \($0)" } ?? "")\n".data(using: .utf8)!)
            }
            generation &+= 1
            if !pending.isEmpty { runBatch() }
        }
    }

    enum Outcome {
        case typeset(TypesetMath)
        /// TeX reported an error in this span (or it alone timed out): kept as source.
        case failed
        /// TeX could not run at all; nothing is known about the span.
        case notRun
    }

    /// Typesets `keys` in one pdflatex run. When the run times out, leaves an error outside
    /// any span, or its pages do not match the spans one to one, the batch is split in half and
    /// each half is run again, so one bad span cannot take the others with it. When the run
    /// never reached the first span (the preamble failed), TeX is turned off for the session.
    private func render(_ keys: [Key]) async -> [Outcome] {
        switch await renderOnce(keys) {
        case .results(let r):
            return r
        case .preambleFailed(let why):
            broken = why
            return Array(repeating: .notRun, count: keys.count)
        case .runFailed:
            guard broken == nil else { return Array(repeating: .notRun, count: keys.count) }
            guard keys.count > 1 else { return [.failed] }
            let mid = keys.count / 2
            let a = await render(Array(keys[..<mid]))
            return a + (await render(Array(keys[mid...])))
        }
    }

    /// Margin preview leaves around each formula, in PDF points. With a zero border, every page
    /// after the first is shifted left and loses its start; the margin also leaves room for ink
    /// that overhangs TeX's box (italic letters, wide accents).
    static let border: CGFloat = 3
    /// Margin kept around TeX's box when drawing. The rest of the border is cropped unless ink
    /// reaches into it, so inline math does not loosen the line spacing.
    static let keep: CGFloat = 0.3

    /// The document for `keys`. Each span is set in a box between log markers that carry
    /// `nonce`, so text a formula prints cannot pass for a marker.
    static func document(_ keys: [Key], nonce: String) -> String {
        var tex = """
        \\documentclass{article}
        \\usepackage{amsmath,amssymb,amsfonts,mathtools,bm}
        \\usepackage[active,tightpage]{preview}
        \\setlength\\PreviewBorder{\(Int(border))bp}
        \\begin{document}

        """
        for (i, k) in keys.enumerated() {
            // The body sits on its own lines, so the closing "$}" is never part of a body line.
            tex += "\\begin{preview}\\typeout{\(nonce):B:\(i)}\\sbox0{$\(k.display ? "\\displaystyle" : "")\n\(k.body)\n$}"
            tex += "\\typeout{\(nonce):M:\(i):\\the\\wd0:\\the\\ht0:\\the\\dp0}\\usebox0\\end{preview}\\typeout{\(nonce):E:\(i)}\n"
        }
        return tex + "\\end{document}\n"
    }

    enum RunResult {
        case results([Outcome])
        case runFailed
        case preambleFailed(String)
    }

    /// One pdflatex run over `keys`.
    private func renderOnce(_ keys: [Key]) async -> RunResult {
        guard let pdflatex = Shell.which("pdflatex") else { return .preambleFailed("pdflatex not found") }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("roundtable-math-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let nonce = "RTM" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Self.document(keys, nonce: nonce).write(to: dir.appendingPathComponent("m.tex"), atomically: true, encoding: .utf8)
        } catch { return .runFailed }
        // Paranoid file access (no absolute or parent paths, no dot files), no shell escape,
        // batch mode (nothing on the terminal), unwrapped log lines, and a CPU-time cap so a run
        // left behind by a crash cannot spin forever.
        let env = Shell.environment(adding: ["openin_any": "p", "openout_any": "p", "shell_escape": "f",
                                             "max_print_line": "100000", "TEXMFOUTPUT": ""])
        let timeout = 2 + 0.03 * Double(keys.count)
        let p = StreamingProcess()
        process = p
        let r = await p.run(executable: URL(fileURLWithPath: "/bin/sh"),
                            arguments: ["-c", "ulimit -t \(Int(timeout) + 5); exec \"$0\" \"$@\"", pdflatex.path,
                                        "-no-shell-escape", "-interaction=batchmode", "-no-file-line-error", "m.tex"],
                            cwd: dir, env: env, timeout: timeout, onLine: { _ in })
        process = nil
        guard r.status != -1 else { return .preambleFailed("could not start pdflatex") }
        let log = (try? String(contentsOf: dir.appendingPathComponent("m.log"), encoding: .isoLatin1)) ?? ""

        var errors = Set<Int>()
        var metrics: [Int: (wd: Double, ht: Double, dp: Double)] = [:]
        var current = -1        // inside span `current` (between its B and E markers)
        var started = false     // a B marker was seen
        var strayError = false  // an error outside any span after the first one began
        var firstError: String?
        for line in log.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix(nonce + ":B:") {
                current = Int(line.dropFirst(nonce.count + 3)) ?? -1
                started = true
            } else if line.hasPrefix(nonce + ":E:") {
                current = -1
            } else if line.hasPrefix(nonce + ":M:") {
                let parts = line.dropFirst(nonce.count + 3).split(separator: ":")
                func pt(_ s: Substring) -> Double? { Double(s.replacingOccurrences(of: "pt", with: "")) }
                if parts.count == 4, let i = Int(parts[0]), i == current,
                   let wd = pt(parts[1]), let ht = pt(parts[2]), let dp = pt(parts[3]),
                   [wd, ht, dp].allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 2000 }) {
                    metrics[i] = (wd, ht, dp)
                }
            } else if line.hasPrefix("! ") || line.range(of: #"^[^ ]+\.tex:\d+: "#, options: .regularExpression) != nil {
                if firstError == nil { firstError = String(line.prefix(120)) }
                if current >= 0 { errors.insert(current) } else if started { strayError = true }
            }
        }
        // The run never reached the first span: the preamble (or TeX itself) is broken, and every
        // later run would fail the same way.
        if !started { return .preambleFailed(firstError ?? (r.wasCancelledOrSignalled ? "pdflatex timed out" : "pdflatex produced no output")) }
        guard !strayError, !p.wasCancelled,
              let pdfData = try? Data(contentsOf: dir.appendingPathComponent("m.pdf")),
              let provider = CGDataProvider(data: pdfData as CFData),
              let doc = CGPDFDocument(provider), doc.numberOfPages == keys.count else { return .runFailed }

        var out: [Outcome] = []
        for i in 0..<keys.count {
            guard !errors.contains(i) else { out.append(.failed); continue }
            guard let m = metrics[i], let page = doc.page(at: i + 1) else { return .runFailed }
            let media = page.getBoxRect(.mediaBox)
            // Each page must be its own span's box (TeX points to PDF points), or the pages
            // and spans have come apart.
            let w = m.wd * 72 / 72.27, h = (m.ht + m.dp) * 72 / 72.27
            guard abs(Double(media.width) - w - 2 * Double(Self.border)) < 0.2,
                  abs(Double(media.height) - h - 2 * Double(Self.border)) < 0.2 else { return .runFailed }
            let tbox = media.insetBy(dx: Self.border, dy: Self.border)
            var crop = tbox.insetBy(dx: -Self.keep, dy: -Self.keep)
            if let ink = Self.inkBounds(page, media: media) { crop = crop.union(ink.insetBy(dx: -0.15, dy: -0.15)) }
            crop = crop.intersection(media)
            guard crop.width > 0.5, crop.height > 0.5 else { out.append(.failed); continue }
            let baseline = tbox.minY + CGFloat(m.dp * 72 / 72.27)
            out.append(.typeset(TypesetMath(document: doc, page: page, crop: crop, depth: baseline - crop.minY)))
        }
        return .results(out)
    }

    /// The bounding box of the page's ink, in page coordinates, from an 8 px/pt alpha raster.
    static func inkBounds(_ page: CGPDFPage, media: CGRect) -> CGRect? {
        let s: CGFloat = 8
        let w = Int((media.width * s).rounded(.up)), h = Int((media.height * s).rounded(.up))
        guard w > 0, h > 0, w * h < 40_000_000,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
              let data = ctx.data else { return nil }
        ctx.scaleBy(x: s, y: s)
        ctx.translateBy(x: -media.minX, y: -media.minY)
        ctx.drawPDFPage(page)
        let px = data.bindMemory(to: UInt8.self, capacity: w * h)
        var minX = w, maxX = -1, minY = h, maxY = -1
        for y in 0..<h {
            let row = px + y * w
            for x in 0..<w where row[x] > 8 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= 0 else { return nil }
        // Row 0 of the buffer is the top of the page.
        return CGRect(x: media.minX + CGFloat(minX) / s, y: media.minY + CGFloat(h - 1 - maxY) / s,
                      width: CGFloat(maxX - minX + 1) / s, height: CGFloat(maxY - minY + 1) / s)
    }
}

private extension ProcessResult {
    /// Killed by a signal (the timeout) rather than exiting.
    var wasCancelledOrSignalled: Bool { status > 128 || status == 15 || status == 2 }
}

// MARK: - Copying typeset math as LaTeX

/// A typeset formula is an image in the text, so a selection copies only U+FFFC for it. Each
/// formula is therefore drawn between two invisible tags that carry an id, and after every
/// Copy the pasteboard text is rewritten with each tagged formula replaced by its LaTeX source.
/// The tags are variation selectors 17-256 (U+E0100-U+E01EF): SwiftUI draws them with no width
/// and no ink, and they select variants of CJK ideographs only, so the character before a
/// formula keeps its shape. (Unicode tag characters were tried first and are drawn as boxes.)
@MainActor enum MathCopy {
    private static var ids: [String: Int] = [:]
    private static var sources: [Int: String] = [:]
    private static let open: UInt32 = 0xE01EF, close: UInt32 = 0xE01EE, digit0: UInt32 = 0xE0100, base = 200

    /// The invisible tag for a span's source: an opener, the id in base-200 digits, a closer.
    static func tag(_ src: String) -> String {
        let id: Int
        if let known = ids[src] { id = known } else { id = ids.count + 1; ids[src] = id; sources[id] = src }
        var digits: [UInt32] = []
        var n = id
        repeat { digits.append(UInt32(n % base)); n /= base } while n > 0
        var out = String.UnicodeScalarView()
        out.append(Unicode.Scalar(open)!)
        for d in digits.reversed() { out.append(Unicode.Scalar(digit0 + d)!) }
        out.append(Unicode.Scalar(close)!)
        return String(out)
    }

    /// `s` with every tagged formula (tag, U+FFFC, word joiner, tag, in any part) replaced by
    /// its source, and stray tags and word joiners removed. Nil when `s` holds no tag.
    static func restore(_ s: String) -> String? {
        let u = Array(s.unicodeScalars)
        guard u.contains(where: { $0.value == open }) else { return nil }
        func tagAt(_ i: Int) -> (id: Int, end: Int)? {
            guard i < u.count, u[i].value == open else { return nil }
            var j = i + 1, id = 0, n = 0
            while j < u.count, u[j].value >= digit0, u[j].value < digit0 + UInt32(base) {
                id = id * base + Int(u[j].value - digit0)
                j += 1; n += 1
            }
            guard n > 0, j < u.count, u[j].value == close else { return nil }
            return (id, j + 1)
        }
        var out = String.UnicodeScalarView()
        var i = 0
        while i < u.count {
            // A formula: [tag] [U+FFFC] [U+2060] [tag], with at least one tag.
            var j = i, id: Int? = nil
            if let t = tagAt(j) { id = t.id; j = t.end }
            let hasImage = j < u.count && u[j].value == 0xFFFC
            if hasImage { j += 1 }
            if j < u.count, u[j].value == 0x2060 { j += 1 }
            if let t = tagAt(j), id == nil || t.id == id { id = t.id; j = t.end }
            if let id, let src = sources[id], hasImage || j > i {
                out.append(contentsOf: src.unicodeScalars)
                i = j
                continue
            }
            let v = u[i].value
            if !(0xE0100...0xE01EF).contains(v) && v != 0x2060 { out.append(u[i]) }
            i += 1
        }
        return String(out)
    }

    private static var lastFixed = -1

    /// Rewrites the general pasteboard's text if it holds tagged formulas (plain text only: the
    /// rich-text copies carry the formulas as images and the tags as stray characters).
    static func fixPasteboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastFixed, let s = pb.string(forType: .string), let fixed = restore(s) else { return }
        pb.clearContents()
        pb.setString(fixed, forType: .string)
        lastFixed = pb.changeCount
    }

    private static var monitor: Any?
    private static var observer: NSObjectProtocol?

    /// Watches for Copy (the Edit menu, a context menu, or ⌘C) and fixes the pasteboard after it.
    static func install() {
        guard monitor == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: NSMenu.didSendActionNotification, object: nil, queue: .main) { note in
            guard (note.userInfo?["MenuItem"] as? NSMenuItem)?.action == #selector(NSText.copy(_:)) else { return }
            DispatchQueue.main.async { MathCopy.fixPasteboard() }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, e.charactersIgnoringModifiers == "c" {
                DispatchQueue.main.async { MathCopy.fixPasteboard() }
            }
            return e
        }
    }
}

// MARK: - Self-check (--check-tex)

extension MathTeX {
    /// Typesets every math span in `repo`'s DISCUSSION.md and checks the source filter.
    /// Prints a report; true when every check passes.
    static func selfCheck(repo: URL) async -> Bool {
        var ok = true
        let refuse = [#"\input{/etc/passwd}"#, #"\def\x{\x}\x"#, #"a % comment"#, #"\csname foo\endcsname"#,
                      #"{a"#, #"a}"#, #"\end{preview}x"#, #"^^5cinput"#, #"\immediate\write18{ls}"#, #"\end"#,
                      #"\pdfprimitive\x"#, "a\n\nb", #"\catcode`\@=11"#, #"\newcommand\x{1}"#,
                      // Review: \begin{<command>}, global font state, hooks, spoofed markers, loops.
                      #"\begin{gdef}\frac#1#2{#2/#1}\endgroup x"#, #"\fontdimen8\textfont3=0pt"#,
                      #"\begin{global}\textfont1=\textfont0\endgroup"#, #"\globaldefs=1"#,
                      #"\AddToHookNext{shipout/before}{\DiscardShipoutBox} q"#,
                      #"\GenericWarning{}{\MessageBreak RTM:B:x\MessageBreak}\nosuchmacro"#,
                      #"\NewDocumentCommand\x{}{\x}\x"#, #"\begin{def}\x{\x}\x"#, #"a$b"#, #"\end{csname}"#]
        let accept = [#"\frac12"#, #"\begin{aligned}a&=b\\c&=d\end{aligned}"#, #"\mathbb P(U<V)"#,
                      #"\left\{x\right\}"#, #"\theta"#, #"50\%"#, #"\operatorname*{arg\,max}_x f"#,
                      #"\begin{cases} 1 & x>0 \\ 0 & \text{otherwise} \end{cases}"#, #"\|x\|_2"#]
        for s in refuse where allowed(s) { print("FAIL filter accepted: \(s)"); ok = false }
        for s in accept where !allowed(s) { print("FAIL filter refused: \(s)"); ok = false }
        // Keys: display punctuation and split.
        if key(for: "$$x = 1$$.")?.body != "x = 1." { print("FAIL key: display with trailing period"); ok = false }
        if key(for: "\\begin{equation}\\begin{split}a&=b\\end{split}\\end{equation}")?.body.contains("aligned") != true {
            print("FAIL key: split not rewritten"); ok = false
        }
        if key(for: "$$\\int_0^1") != nil { print("FAIL key: unclosed display has a key"); ok = false }
        // Copying: tagged formulas come back as their source, in every partial form a selection
        // can take; untagged text is left alone.
        let ta = MathCopy.tag("$\\theta$"), tb = MathCopy.tag("$T=1$")
        let copies: [(String, String?)] = [
            ("with \(ta)\u{FFFC}\u{2060}\(ta), \(tb)\u{FFFC}\u{2060}\(tb) and", "with $\\theta$, $T=1$ and"),
            ("\u{FFFC}\u{2060}\(ta)-algebra", "$\\theta$-algebra"),
            ("the \(ta)\u{FFFC}", "the $\\theta$"),
            ("plain text, no math", nil),
        ]
        for (pasted, want) in copies where MathCopy.restore(pasted) != want {
            print("FAIL copy restore: \(pasted.debugDescription) -> \(String(describing: MathCopy.restore(pasted)))"); ok = false
        }

        let texts = DiscussionFile(repo: repo).load().map(\.text)
        var spans: [String] = []
        for t in texts {
            for b in RichText.blocks(t, size: 14) {
                switch b.kind {
                case .paragraph(let s, _), .heading(let s, _), .item(let s, _, _, _), .quote(let s):
                    spans += s.tokens.filter { $0.kind == .math }.map(\.src)
                case .math(let raw, _): spans.append(raw)
                default: break
                }
            }
        }
        let tex = MathTeX.shared
        guard tex.installed else { print("pdflatex not found"); return false }
        let t0 = Date()
        for s in spans { _ = tex.typeset(s) }
        while !tex.isIdle { try? await Task.sleep(nanoseconds: 50_000_000) }
        let dt = Date().timeIntervalSince(t0)
        if let why = tex.broken { print("FAIL: TeX turned off: \(why)"); return false }
        var typeset = 0, noKey = 0
        var fails: [String] = []
        for s in spans {
            if key(for: s) == nil { noKey += 1 }
            else if tex.typeset(s) != nil { typeset += 1 }
            else { fails.append(s) }
        }
        let distinct = Set(fails)
        print(String(format: "%d math spans: %d typeset, %d without a key (unclosed or eqnarray), %d fell back (%d distinct, %d refused by the filter); %.2f s",
                     spans.count, typeset, noKey, fails.count, distinct.count, tex.refused, dt))
        for f in distinct.prefix(12) { print("FELL BACK: \(f.prefix(120).replacingOccurrences(of: "\n", with: " "))") }

        // A fresh batch: an undefined command must fall back (not be typeset as wrong math), and
        // its neighbours must still typeset, with the second formula's left edge intact.
        let probe = [#"$a_{\mathrm{probe}}$"#, #"$\tau=T_{\mathrm{probe}}$"#, #"$\undefinedprobe x$"#, #"$\widehat{f}_{\mathrm{probe}}$"#]
        for s in probe { _ = tex.typeset(s) }
        while !tex.isIdle { try? await Task.sleep(nanoseconds: 50_000_000) }
        if tex.typeset(probe[2]) != nil { print("FAIL: an undefined command was typeset"); ok = false }
        if let (t, key) = tex.typeset(probe[1]) {
            let img = tex.image(t, key: key, scale: 4)
            if let first = inkColumns(img).first, first < Int(img.size.width * 4) / 4 {
                print("left edge ok (first ink at column \(first))")
            } else { print("FAIL: second formula's left edge is missing"); ok = false }
        } else { print("FAIL: probe not typeset"); ok = false }
        if let (t, key) = tex.typeset(probe[3]) {
            // The hat's tip overhangs the box; the crop must keep it (no ink in the last column).
            let img = tex.image(t, key: key, scale: 4)
            let cols = inkColumns(img), w = Int(img.size.width * 4)
            if let last = cols.last, last >= w - 1 { print("FAIL: overhanging accent is clipped"); ok = false }
        } else { print("FAIL: accent probe not typeset"); ok = false }
        // A known formula has positive depth (it hangs below the baseline) and a sane size.
        _ = tex.typeset(#"$\frac{a}{b_1}$"#)
        while !tex.isIdle { try? await Task.sleep(nanoseconds: 50_000_000) }
        if let (t, _) = tex.typeset(#"$\frac{a}{b_1}$"#) {
            if !(t.depth > 0 && t.size.width > 5 && t.size.height > t.depth) { print("FAIL metrics: \(t.size) depth \(t.depth)"); ok = false }
            else { print(String(format: "metrics ok: %.1f x %.1f pt, depth %.2f pt", t.size.width, t.size.height, t.depth)) }
        } else { print("FAIL: \\frac{a}{b_1} not typeset"); ok = false }
        return ok
    }

    /// Columns (of a 4× bitmap) that hold ink, for the self-check.
    static func inkColumns(_ img: NSImage) -> [Int] {
        let w = Int(img.size.width * 4), h = Int(img.size.height * 4)
        guard w > 0, h > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return [] }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return (0..<w).filter { x in (0..<h).contains { y in (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 } }
    }
}
