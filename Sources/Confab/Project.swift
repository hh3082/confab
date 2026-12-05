import Foundation

/// One compilable document of a project: a .tex file with \documentclass, and every file it
/// pulls in (\input, \include, \subfile, \import, bibliographies, graphics, local packages).
struct PaperDocument: Identifiable, Equatable {
    /// Path relative to the project folder.
    var path: String
    /// Files it uses, relative to the project folder, found recursively.
    var uses: [String]
    var id: String { path }
    var files: Set<String> { Set(uses).union([path]) }
}

enum ProjectScan {
    /// File types whose change can change a compiled document.
    static let sourceExts: Set<String> = ["tex", "bib", "sty", "cls", "bst", "pdf", "png", "jpg", "jpeg", "eps", "svg"]
    /// File types offered as focus files.
    static let focusExts: Set<String> = ["tex", "bib", "md", "txt", "sty", "cls", "py", "m", "r", "jl", "csv"]

    /// Every document in the folder, sorted by path.
    static func documents(in repo: URL) -> [PaperDocument] {
        let all = Workspace.files(repo)
        let known = Set(all)
        return all
            .filter { $0.lowercased().hasSuffix(".tex") }
            .filter { rel in
                guard let s = try? String(contentsOf: repo.appendingPathComponent(rel), encoding: .utf8) else { return false }
                return stripComments(s).contains("\\documentclass")
            }
            .map { PaperDocument(path: $0, uses: dependencies(of: $0, in: repo, known: known)) }
    }

    /// Text with LaTeX comments removed (a % not preceded by a backslash ends the line).
    static func stripComments(_ s: String) -> String {
        s.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
            var prev: Character = " "
            for (i, ch) in zip(line.indices, line) {
                if ch == "%" && prev != "\\" { return line[..<i] }
                prev = ch
            }
            return line
        }.joined(separator: "\n")
    }

    private static let inputRegex = try! NSRegularExpression(
        pattern: #"\\(?:input|include|subfile|InputIfFileExists)\s*\{([^}]+)\}"#)
    private static let importRegex = try! NSRegularExpression(
        pattern: #"\\(sub)?(?:import|includefrom|inputfrom)\*?\s*\{([^}]*)\}\s*\{([^}]+)\}"#)
    private static let bibRegex = try! NSRegularExpression(
        pattern: #"\\(?:bibliography|addbibresource|addglobalbib)\s*(?:\[[^\]]*\])?\s*\{([^}]+)\}"#)
    private static let graphicsRegex = try! NSRegularExpression(
        pattern: #"\\includegraphics\*?\s*(?:\[[^\]]*\])?\s*\{([^}]+)\}"#)
    private static let packageRegex = try! NSRegularExpression(
        pattern: #"\\(?:usepackage|RequirePackage|documentclass)\s*(?:\[[^\]]*\])?\s*\{([^}]+)\}"#)
    private static let styleRegex = try! NSRegularExpression(
        pattern: #"\\bibliographystyle\s*\{([^}]+)\}"#)

    /// Files the document `rel` pulls in, recursively, relative to the project folder. LaTeX
    /// resolves names against the folder it runs in, which is the document's own folder (the
    /// app compiles with latexmk -cd), and the app also puts the project root on the search
    /// path; so names are tried against the document's folder, then the project root. Only
    /// \subimport is relative to the including file. Only files that exist are listed.
    static func dependencies(of rel: String, in repo: URL, known: Set<String>? = nil) -> [String] {
        var seen: Set<String> = [rel]
        var out: [String] = []
        var stack = [rel]
        let known = known ?? Set(Workspace.files(repo))
        while let cur = stack.popLast(), seen.count < 2000 {
            guard let raw = try? String(contentsOf: repo.appendingPathComponent(cur), encoding: .utf8) else { continue }
            let text = stripComments(raw)
            let fileDir = (cur as NSString).deletingLastPathComponent
            let docDir = (rel as NSString).deletingLastPathComponent
            for found in references(in: text, docDir: docDir, fileDir: fileDir, known: known) where !seen.contains(found) {
                seen.insert(found)
                out.append(found)
                if found.lowercased().hasSuffix(".tex") || found.lowercased().hasSuffix(".sty") || found.lowercased().hasSuffix(".cls") {
                    stack.append(found)
                }
            }
        }
        return out.sorted()
    }

    /// Existing files referenced by one file's text.
    private static func references(in text: String, docDir: String, fileDir: String, known: Set<String>) -> [String] {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var hits: [String] = []
        func names(_ re: NSRegularExpression, group: Int = 1) -> [String] {
            re.matches(in: text, range: all).map { ns.substring(with: $0.range(at: group)) }
        }
        func resolve(_ name: String, exts: [String], base: String = "", folders: [String]? = nil) {
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !n.isEmpty else { return }
            let hasExt = !(n as NSString).pathExtension.isEmpty
            let candidates = hasExt ? [n] + exts.map { n + "." + $0 } : exts.map { n + "." + $0 }
            for folder in folders ?? [docDir, ""] {
                for c in candidates {
                    if let p = normalize(join(folder, join(base, c))), known.contains(p) { hits.append(p); return }
                }
            }
        }
        for n in names(inputRegex) { resolve(n, exts: ["tex"]) }
        for m in importRegex.matches(in: text, range: all) {
            let sub = m.range(at: 1).location != NSNotFound
            let base = ns.substring(with: m.range(at: 2)), file = ns.substring(with: m.range(at: 3))
            resolve(file, exts: ["tex"], base: base, folders: sub ? [fileDir] : nil)
        }
        for list in names(bibRegex) { for n in list.split(separator: ",") { resolve(String(n), exts: ["bib"]) } }
        for n in names(graphicsRegex) { resolve(n, exts: ["pdf", "png", "jpg", "jpeg", "eps", "svg"]) }
        for list in names(packageRegex) { for n in list.split(separator: ",") { resolve(String(n), exts: ["sty", "cls"]) } }
        for n in names(styleRegex) { resolve(n, exts: ["bst"]) }
        return hits
    }

    private static func join(_ a: String, _ b: String) -> String {
        a.isEmpty ? b : (b.isEmpty ? a : a + "/" + b)
    }

    /// Resolves "." and ".." in a relative path; nil when it leaves the project folder.
    private static func normalize(_ p: String) -> String? {
        var parts: [Substring] = []
        for c in p.split(separator: "/") {
            if c == "." || c.isEmpty { continue }
            if c == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
                continue
            }
            parts.append(c)
        }
        return parts.joined(separator: "/")
    }

    /// Which documents to compile after a turn changed `changed`. A document compiles when it
    /// is checked and one of its files changed. If a changed source file belongs to no document
    /// (the scan can miss files pulled in by custom macros), every checked document compiles.
    static func toCompile(changed: [String], documents: [PaperDocument], checked: Set<String>)
        -> (compile: [String], skipped: [String], fallback: Bool) {
        // A changed file counts when a document uses it (whatever its type, e.g. .pgf or .txt
        // pulled in with \input) or when its type can change a compiled document.
        let covered = Set(documents.flatMap(\.files))
        let sources = changed.filter { sourceExts.contains(($0 as NSString).pathExtension.lowercased()) || covered.contains($0) }
        guard !sources.isEmpty else { return ([], [], false) }
        let touched = documents.filter { !$0.files.isDisjoint(with: sources) }.map(\.path)
        let orphan = sources.contains { !covered.contains($0) && !$0.lowercased().hasSuffix(".pdf") }
        if orphan {
            return (documents.map(\.path).filter { checked.contains($0) }, touched.filter { !checked.contains($0) }, true)
        }
        return (touched.filter { checked.contains($0) }, touched.filter { !checked.contains($0) }, false)
    }

    /// Headless check (--check-docs): dependency resolution and compile selection on a
    /// temporary project. Returns failure descriptions; empty when everything passes.
    static func selfCheck() -> [String] {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("roundtable-docs-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let files: [String: String] = [
            "main.tex": "\\documentclass{article}\n\\usepackage{macros}\n\\input{sections/intro}\n% \\input{sections/old}\n\\include{sections/method}\n\\includegraphics[width=3in]{figs/plot}\n\\bibliography{refs,extra}\n",
            "supplement.tex": "\\documentclass{article}\n\\input{sections/method.tex}\n\\import{appendix/}{proofs}\n\\addbibresource{refs.bib}\n",
            "letter.tex": "\\documentclass{letter}\nNo inputs. 50\\% done.\n",
            "talk/slides.tex": "\\documentclass{beamer}\n\\input{../letter-figs/loss.pgf}\n",
            "notes.tex": "Not a document: no documentclass here.\n",
            "macros.sty": "\\RequirePackage{amsmath}\n",
            "sections/intro.tex": "Intro \\input{sections/sub}\n",
            "sections/sub.tex": "Nested.\n",
            "sections/old.tex": "Commented out.\n",
            "sections/method.tex": "Method \\input{shared/defs}\n",
            "nested2/main.tex": "\\documentclass{book}\n\\input{front/p}\n",
            "nested2/front/p.tex": "\\include{chapters/ch}\n",
            "nested2/chapters/ch.tex": "Chapter.\n",
            "escape.tex": "\\documentclass{article}\n\\input{../outside}\n",
            "shared/defs.tex": "Defs.\n",
            "appendix/proofs.tex": "Proofs.\n",
            "figs/plot.pdf": "%PDF",
            "refs.bib": "@article{a,}\n",
            "extra.bib": "@article{b,}\n",
            "readme.md": "Notes.\n",
            "orphan.tex": "A file no document uses.\n",
            "letter-figs/loss.pgf": "\\begin{pgfpicture}\\end{pgfpicture}\n",
        ]
        do {
            for (rel, text) in files {
                let u = root.appendingPathComponent(rel)
                try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(to: u, atomically: true, encoding: .utf8)
            }
        } catch { return ["could not write the test project: \(error)"] }
        var fails: [String] = []
        let docs = documents(in: root)
        let paths = docs.map(\.path)
        if paths != ["escape.tex", "letter.tex", "main.tex", "nested2/main.tex", "supplement.tex", "talk/slides.tex"] { fails.append("documents found: \(paths)") }
        if docs.first(where: { $0.path == "nested2/main.tex" })?.uses != ["nested2/chapters/ch.tex", "nested2/front/p.tex"] {
            fails.append("nested2/main.tex uses \(docs.first(where: { $0.path == "nested2/main.tex" })?.uses ?? [])")
        }
        if docs.first(where: { $0.path == "escape.tex" })?.uses != [] { fails.append("a path above the project folder must not resolve") }
        if docs.first(where: { $0.path == "talk/slides.tex" })?.uses != ["letter-figs/loss.pgf"] {
            fails.append("talk/slides.tex uses \(docs.first(where: { $0.path == "talk/slides.tex" })?.uses ?? [])")
        }
        let pgf = toCompile(changed: ["letter-figs/loss.pgf"], documents: docs, checked: ["talk/slides.tex"])
        if pgf.compile != ["talk/slides.tex"] { fails.append("traced .pgf input -> \(pgf)") }
        let main = docs.first { $0.path == "main.tex" }?.uses ?? []
        let wantMain = ["extra.bib", "figs/plot.pdf", "macros.sty", "refs.bib", "sections/intro.tex",
                        "sections/method.tex", "sections/sub.tex", "shared/defs.tex"]
        if main != wantMain { fails.append("main.tex uses \(main), expected \(wantMain)") }
        let supp = docs.first { $0.path == "supplement.tex" }?.uses ?? []
        let wantSupp = ["appendix/proofs.tex", "refs.bib", "sections/method.tex", "shared/defs.tex"]
        if supp != wantSupp { fails.append("supplement.tex uses \(supp), expected \(wantSupp)") }
        if docs.first(where: { $0.path == "letter.tex" })?.uses != [] { fails.append("letter.tex should use nothing") }

        let checked: Set<String> = ["main.tex", "supplement.tex"]
        func sel(_ c: [String]) -> (compile: [String], skipped: [String], fallback: Bool) {
            toCompile(changed: c, documents: docs, checked: checked)
        }
        var r = sel(["shared/defs.tex"])
        if r.compile != ["main.tex", "supplement.tex"] || r.fallback { fails.append("defs.tex -> \(r)") }
        r = sel(["sections/intro.tex"])
        if r.compile != ["main.tex"] || r.fallback { fails.append("intro.tex -> \(r)") }
        r = sel(["letter.tex"])
        if r.compile != [] || r.skipped != ["letter.tex"] { fails.append("letter.tex (unchecked) -> \(r)") }
        r = sel(["readme.md"])
        if !r.compile.isEmpty || r.fallback { fails.append("readme.md -> \(r)") }
        r = sel(["orphan.tex"])
        if r.compile != ["main.tex", "supplement.tex"] || !r.fallback { fails.append("orphan.tex fallback -> \(r)") }
        r = sel(["sections/old.tex"])
        if !r.fallback { fails.append("commented-out input should count as an orphan -> \(r)") }
        r = sel(["orphan.tex", "letter.tex"])
        if r.skipped != ["letter.tex"] || !r.fallback { fails.append("fallback should still name unchecked documents -> \(r)") }
        return fails
    }
}

extension Prefs {
    /// Projects opened recently, newest first (at most 10).
    static var recentProjects: [String] {
        (d.stringArray(forKey: "recentProjects") ?? []).filter { FileManager.default.fileExists(atPath: $0) }
    }
    static func noteRecent(_ path: String) {
        // Missing folders are hidden when the menu is read, not dropped here: a paper on an
        // unmounted disk should come back when the disk does.
        var r = (d.stringArray(forKey: "recentProjects") ?? []).filter { $0 != path }
        r.insert(path, at: 0)
        d.set(Array(r.prefix(10)), forKey: "recentProjects")
        d.set(d.integer(forKey: "recentProjectsStamp") + 1, forKey: "recentProjectsStamp")
    }
    static func clearRecent() {
        d.removeObject(forKey: "recentProjects")
        d.set(d.integer(forKey: "recentProjectsStamp") + 1, forKey: "recentProjectsStamp")
    }

    /// Documents that compile after edit turns, per project. Nil until set (the caller then
    /// carries over the old single main file).
    static func compiledDocuments(_ repo: URL) -> [String]? { d.stringArray(forKey: "compileDocs.\(repo.path)") }
    static func setCompiledDocuments(_ docs: [String], _ repo: URL) { d.set(docs, forKey: "compileDocs.\(repo.path)") }

    /// Files the models are told to concentrate on, per project.
    static func focusFiles(_ repo: URL) -> [String] { d.stringArray(forKey: "focus.\(repo.path)") ?? [] }
    static func setFocusFiles(_ files: [String], _ repo: URL) { d.set(files, forKey: "focus.\(repo.path)") }

    /// The main file chosen before documents existed (used once, to pick the default).
    static func legacyMainTex(_ repo: URL) -> String? { d.string(forKey: "mainTex.\(repo.path)") }
}
