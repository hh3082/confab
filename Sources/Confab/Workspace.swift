import Foundation
import CryptoKit
import PDFKit

/// The paper's working folder as the models see it: every file except .git and build
/// output, with a plain-text version of each PDF (for models whose tools read text only).
enum Workspace {
    static let skipDirs: Set<String> = [".git", "node_modules", "__pycache__", ".build"]
    static let buildExts: Set<String> = ["aux", "log", "out", "toc", "fls", "fdb_latexmk", "synctex", "gz",
                                         "bbl", "blg", "bcf", "run", "nav", "snm", "vrb", "lof", "lot", "xdv", "dvi"]
    static let textExts: Set<String> = ["tex", "bib", "sty", "cls", "bst", "md", "txt", "csv", "py", "m", "r", "jl"]

    /// Relative paths of the files in the folder, sorted.
    static func files(_ repo: URL) -> [String] {
        let root = repo.standardizedFileURL.path
        var out: [String] = []
        guard let e = FileManager.default.enumerator(at: repo, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: []) else { return [] }
        for case let u as URL in e {
            let name = u.lastPathComponent
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if skipDirs.contains(name) || name.hasPrefix(".") { e.skipDescendants() }
                continue
            }
            if name.hasPrefix(".") || buildExts.contains(u.pathExtension.lowercased()) { continue }
            let p = u.standardizedFileURL.path
            guard p.hasPrefix(root + "/") else { continue }
            out.append(String(p.dropFirst(root.count + 1)))
        }
        return out.sorted()
    }

    /// Where the text versions of this folder's PDFs live (outside the repo).
    static func textDir(_ repo: URL) -> URL {
        let h = SHA256.hash(data: Data(repo.standardizedFileURL.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Roundtable/pdftext/\(h)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func textURL(_ repo: URL, for rel: String) -> URL {
        textDir(repo).appendingPathComponent(rel + ".txt")
    }

    /// Extract every PDF whose text version is missing or older than the PDF.
    static func preparePDFs(_ repo: URL) async {
        let pdfs = files(repo).filter { $0.lowercased().hasSuffix(".pdf") }
        for rel in pdfs {
            let src = repo.appendingPathComponent(rel)
            let dst = textURL(repo, for: rel)
            let srcDate = (try? src.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantFuture
            let dstDate = (try? dst.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if dstDate >= srcDate { continue }
            try? FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            var text = ""
            if Shell.which("pdftotext") != nil {
                let r = await runCommand("pdftotext", ["-enc", "UTF-8", src.path, "-"], cwd: repo, timeout: 120)
                if r.ok { text = r.stdout }
            }
            if text.isEmpty, let doc = PDFDocument(url: src) {
                text = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: "\u{0C}")
            }
            // Page markers so models can cite pages.
            let pages = text.components(separatedBy: "\u{0C}")
            let marked = pages.enumerated()
                .filter { !$0.element.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map { "[page \($0.offset + 1)]\n\($0.element)" }
                .joined(separator: "\n")
            let header = "Text extracted from \(rel) (\(pages.count) pages). Formulas may be garbled; check the PDF when it matters.\n\n"
            try? (header + (marked.isEmpty ? "[No extractable text: the PDF may be scanned images.]" : marked))
                .write(to: dst, atomically: true, encoding: .utf8)
        }
    }

    static func size(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    /// File listing for prompts. `textPaths` says where PDF text versions are, for tool-using models.
    static func manifest(_ repo: URL, showTextPaths: Bool) -> String {
        var lines: [String] = []
        for rel in files(repo) {
            let n = size(repo.appendingPathComponent(rel))
            let kb = n >= 1024 ? "\(n / 1024) KB" : "\(n) B"
            if rel.lowercased().hasSuffix(".pdf") {
                let t = textURL(repo, for: rel)
                lines.append("- \(rel) (\(kb), PDF)" + (showTextPaths ? "; text version: \(t.path)" : ""))
            } else {
                lines.append("- \(rel) (\(kb))")
            }
        }
        return lines.isEmpty ? "(no files)" : lines.joined(separator: "\n")
    }
}
