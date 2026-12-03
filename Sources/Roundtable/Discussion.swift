import Foundation

/// DISCUSSION.md is the shared memory of the conversation. Each entry starts with
///     ### Name · yyyy-MM-dd HH:mm
/// optionally followed by " · edit" for turns taken in Edit mode.
struct DiscussionFile {
    static let fileName = "DISCUSSION.md"
    let url: URL

    init(repo: URL) { url = repo.appendingPathComponent(DiscussionFile.fileName) }

    static let header = """
    # Discussion

    <!-- Written by Roundtable. Each entry starts with a line "### Name · date". The human lead, Claude, Gemini and Mistral take turns; System entries record compiles and commits. -->

    """

    private static let entryRegex = try! NSRegularExpression(
        pattern: #"^### (.+?) · (\d{4}-\d{2}-\d{2} \d{2}:\d{2})( · edit)?\s*$"#,
        options: [.anchorsMatchLines])
    private static let commitRegex = try! NSRegularExpression(pattern: #"Committed ([0-9a-f]{7,40})"#)

    func read() -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    func load() -> [ChatMessage] {
        let text = read()
        let ns = text as NSString
        let matches = DiscussionFile.entryRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out: [ChatMessage] = []
        for (i, m) in matches.enumerated() {
            let name = ns.substring(with: m.range(at: 1))
            let dateStr = ns.substring(with: m.range(at: 2))
            let isEdit = m.range(at: 3).location != NSNotFound
            let bodyStart = m.range.location + m.range.length
            let bodyEnd = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
            let body = ns.substring(with: NSRange(location: bodyStart, length: bodyEnd - bodyStart))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let speaker = Speaker.from(name: name)
            var msg = ChatMessage(speaker: speaker, name: name,
                                  date: Date.stampFormatter.date(from: dateStr) ?? Date(),
                                  mode: speaker.isAgent ? (isEdit ? .edit : .discuss) : nil,
                                  text: body)
            if speaker == .system,
               let c = DiscussionFile.commitRegex.firstMatch(in: body, range: NSRange(location: 0, length: (body as NSString).length)) {
                msg.commitSHA = (body as NSString).substring(with: c.range(at: 1))
            }
            if speaker == .system && body.hasPrefix("⚠️") { msg.isError = true }
            out.append(msg)
        }
        return out
    }

    func append(_ msg: ChatMessage) {
        var text = read()
        if text.isEmpty { text = DiscussionFile.header }
        if !text.hasSuffix("\n") { text += "\n" }
        let editTag = msg.mode == .edit ? " · edit" : ""
        // Guard against a reply line that would parse as a new entry header.
        let body = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasPrefix("### ") ? "#### " + $0.dropFirst(4) : String($0) }
            .joined(separator: "\n")
        text += "\n### \(msg.name) · \(msg.date.stamp)\(editTag)\n\n\(body)\n"
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// The transcript sent to a model: the tail of the file, cut at an entry boundary.
    func transcript(limit: Int) -> String {
        let text = read()
        guard text.count > limit else { return text }
        let tail = String(text.suffix(limit))
        if let r = tail.range(of: "\n### ") {
            return "[Earlier discussion omitted; the full thread is in DISCUSSION.md.]\n" + tail[r.lowerBound...]
        }
        return tail
    }
}
