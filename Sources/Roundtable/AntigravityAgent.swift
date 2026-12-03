import Foundation
import SQLite3

/// Gemini through Google Antigravity (for accounts that can sign in to Antigravity but
/// cannot use the Gemini CLI). Uses Antigravity's `agentapi` command to start a
/// conversation in the running app, then reads the reply from the conversation's
/// SQLite store (~/.gemini/antigravity/conversations/<id>.db).
///
/// This relies on Antigravity internals that are not documented (tested on 2.37.0):
///   steps.step_type 14 = user message, 15 = model response; response text is
///   protobuf field 20 -> field 1 of steps.step_payload; status 3 = done.
/// Conversations started this way have no workspace, so the paper is inlined in the
/// prompt and edits come back as search/replace blocks that the app applies.
@MainActor
final class AntigravityAgent: InProcessAgent {
    private(set) var liveText = ""
    private(set) var finalText: String?
    private(set) var activity: String?
    private(set) var error: String?
    private(set) var wasCancelled = false

    func consume(_ line: String) {}
    func cancel() { wasCancelled = true }

    nonisolated static let home = NSHomeDirectory() + "/.gemini/antigravity"
    nonisolated static let aliases: Set<String> = ["pro", "flash"]
    static let agentapi = home + "/bin/agentapi"

    func run(prompt: String, mode: TurnMode, repo: URL, onUpdate: @escaping () -> Void) async {
        guard FileManager.default.isExecutableFile(atPath: AntigravityAgent.agentapi) else {
            error = "Antigravity's agentapi was not found at ~/.gemini/antigravity/bin. Install and open Antigravity."
            return
        }
        guard let daemon = AntigravityAgent.daemon() else {
            error = "Antigravity is not running. Open the Antigravity app (signed in), then try again."
            return
        }
        let room = min(Prefs.promptChars(.gemini), AntigravityAgent.argvLimit) - prompt.utf8.count - 2_000
        let fullPrompt = prompt + "\n\n===== WORKING FOLDER CONTENTS =====\n" + AntigravityAgent.paperSection(repo: repo, mode: mode, limit: max(room, 0))
        var env = Shell.environment()
        env["ANTIGRAVITY_LS_ADDRESS"] = "127.0.0.1:\(daemon.port)"
        env["ANTIGRAVITY_CSRF_TOKEN"] = daemon.token
        // agentapi honors only these aliases (pro = Gemini 4 Carbon Medium, flash = Hydrogen Medium
        // on Antigravity 2.37.0); anything else silently falls back to Hydrogen.
        let model = AntigravityAgent.aliases.contains(Prefs.model(.gemini)) ? Prefs.model(.gemini) : "pro"
        let title = "Roundtable · \(repo.lastPathComponent)"

        activity = "starting Antigravity conversation"
        onUpdate()
        let p = StreamingProcess()
        let r = await p.run(executable: URL(fileURLWithPath: AntigravityAgent.agentapi),
                            arguments: ["new-conversation", "--model=\(model)", "--title=\(title)", fullPrompt],
                            cwd: repo, env: env, timeout: 120, onLine: { _ in })
        guard let data = r.stdout.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            error = "agentapi: \((r.stdout + r.stderr).prefix(400))"
            return
        }
        if let e = o["error"] as? String { error = "agentapi: \(e)"; return }
        guard let conv = ((o["response"] as? [String: Any])?["newConversation"] as? [String: Any])?["conversationId"] as? String else {
            error = "agentapi returned no conversation id: \(r.stdout.prefix(300))"
            return
        }

        // Poll the conversation store until the response step is finished and stable.
        let dbPath = "\(AntigravityAgent.home)/conversations/\(conv).db"
        let deadline = Date().addingTimeInterval(15 * 60)
        var stableSince: Date?
        var lastSignature = ""
        activity = "Gemini is thinking"
        onUpdate()
        while !wasCancelled && Date() < deadline {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard let steps = AntigravityAgent.readSteps(dbPath) else { continue }
            let responses = steps.filter { $0.type == 15 }
            let text = responses.compactMap { $0.text }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            if text != liveText { liveText = text; activity = nil; onUpdate() }
            if let n = steps.last(where: { $0.notice != nil })?.notice, steps.last?.status != 3 {
                activity = "Antigravity: \(n.prefix(120)) (retrying)"
                onUpdate()
            } else if let last = steps.last, last.type != 15, last.type != 14, last.status != 3 {
                activity = "Antigravity step \(last.type)"
                onUpdate()
            }
            if let errStep = steps.first(where: { $0.hasError }), responses.allSatisfy({ ($0.text ?? "").isEmpty }),
               steps.last?.status == 3 {
                error = "Antigravity reported an error at step \(errStep.idx)" + (errStep.notice.map { ": \($0)" } ?? ".")
                return
            }
            let done = (steps.last?.type == 15 && steps.last?.status == 3)
            let sig = steps.map { "\($0.idx):\($0.status)" }.joined(separator: ",") + "|\(text.count)"
            if done && sig == lastSignature {
                if let s = stableSince, Date().timeIntervalSince(s) >= 1.5 { break }
                if stableSince == nil { stableSince = Date() }
            } else {
                stableSince = nil
            }
            lastSignature = sig
        }
        if wasCancelled { return }
        if liveText.isEmpty {
            error = Date() >= deadline ? "No reply from Antigravity within 15 minutes." : "Antigravity returned an empty reply."
            return
        }
        var reply = liveText
        if mode == .edit { reply = await AntigravityAgent.applyEditBlocks(reply, repo: repo) }
        finalText = reply
        liveText = reply
        activity = nil
        onUpdate()
    }

    /// Model labels and ids offered by the running Antigravity (GetCascadeModelConfigData).
    nonisolated static func listModels() async -> (models: [(label: String, id: String)], error: String?) {
        guard let d = daemon(),
              let url = URL(string: "http://127.0.0.1:\(d.port)/exa.language_server_pb.LanguageServerService/GetCascadeModelConfigData") else {
            return ([], "Antigravity is not running.")
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(d.token, forHTTPHeaderField: "x-codeium-csrf-token")
        req.httpBody = Data("{}".utf8)
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let configs = o["clientModelConfigs"] as? [[String: Any]] else {
                return ([], "Unexpected reply: \(String(decoding: data, as: UTF8.self).prefix(200))")
            }
            let models: [(label: String, id: String)] = configs.compactMap { c in
                guard let label = c["label"] as? String, let m = c["modelOrAlias"] as? [String: Any],
                      let id = (m["model"] as? String) ?? (m["alias"] as? String) else { return nil }
                return (label, id)
            }
            return (models, models.isEmpty ? "Antigravity listed no models." : nil)
        } catch {
            return ([], error.localizedDescription)
        }
    }

    // MARK: Daemon discovery

    struct Daemon { let port: Int; let token: String }

    nonisolated static func daemon() -> Daemon? {
        let dir = home + "/daemon"
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
        let candidates = files.filter { $0.hasPrefix("hub_") && $0.hasSuffix(".json") }
            .map { dir + "/" + $0 }
            .sorted { (mtime($0) ?? .distantPast) > (mtime($1) ?? .distantPast) }
        for path in candidates {
            guard let d = FileManager.default.contents(atPath: path),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let port = o["httpPort"] as? Int, let token = o["csrfToken"] as? String else { continue }
            if let pid = o["pid"] as? Int32 ?? (o["pid"] as? Int).map(Int32.init), kill(pid, 0) != 0 { continue }
            return Daemon(port: port, token: token)
        }
        return nil
    }

    nonisolated private static func mtime(_ p: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: p))?[.modificationDate] as? Date
    }

    // MARK: Conversation store

    struct Step { let idx: Int; let type: Int; let status: Int; let text: String?; let hasError: Bool; var notice: String? = nil }

    static func readSteps(_ path: String) -> [Step]? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return nil }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT idx, step_type, status, step_payload, length(error_details) FROM steps ORDER BY idx", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        var out: [Step] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let idx = Int(sqlite3_column_int64(stmt, 0))
            let type = Int(sqlite3_column_int64(stmt, 1))
            let status = Int(sqlite3_column_int64(stmt, 2))
            var text: String?
            if type == 15, let blob = sqlite3_column_blob(stmt, 3) {
                let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 3)))
                if let inner = Proto.field(20, in: data), let t = Proto.field(1, in: inner) {
                    text = String(data: t, encoding: .utf8)
                }
            }
            var notice: String?
            // Type 17 carries Antigravity's error/retry notices at field 24 -> 3 -> 2.
            if type == 17, let blob = sqlite3_column_blob(stmt, 3) {
                let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 3)))
                if let a = Proto.field(24, in: data), let b = Proto.field(3, in: a), let c = Proto.field(2, in: b) {
                    notice = String(data: c, encoding: .utf8)
                }
            }
            let errLen = sqlite3_column_int64(stmt, 4)
            out.append(Step(idx: idx, type: type, status: status, text: text, hasError: errLen > 0, notice: notice))
        }
        return out
    }

    // MARK: Paper inlining

    /// agentapi takes the prompt as a command-line argument, which macOS caps at about 1 MB.
    static let argvLimit = 900_000

    static func paperSection(repo: URL, mode: TurnMode, limit: Int) -> String {
        let all = Workspace.files(repo)
        func rank(_ p: String) -> Int {
            let l = p.lowercased()
            if l == "main.tex" || l.hasSuffix("/main.tex") { return 0 }
            if l.hasSuffix(".tex") { return 1 }
            if l.hasSuffix(".bib") { return 2 }
            if l.hasSuffix(".pdf") { return 4 }
            return 3
        }
        let ordered = all.filter { p in
            let ext = (p as NSString).pathExtension.lowercased()
            return Workspace.textExts.contains(ext) || ext == "pdf"
        }.filter { $0 != DiscussionFile.fileName }.sorted { (rank($0), $0) < (rank($1), $1) }

        var out = ""
        if mode == .edit {
            out += """
            To change a file, include one block per change in your reply, exactly in this form:
            <<<EDIT path/to/file.tex
            exact existing text (copied verbatim, enough to be unique, without line numbers)
            ===
            replacement text
            >>>
            The app applies each block and reports whether it applied. Only .tex and .bib files can be edited.

            """
        } else {
            out += "This is a discussion turn: do not propose file edits unless asked.\n\n"
        }
        var used = out.utf8.count
        var omitted: [String] = []
        for f in ordered {
            var section: String
            if f.lowercased().hasSuffix(".pdf") {
                guard let t = try? String(contentsOf: Workspace.textURL(repo, for: f), encoding: .utf8) else { omitted.append(f); continue }
                section = "===== PDF: \(f) (extracted text) =====\n\(t)\n"
            } else {
                guard let s = try? String(contentsOf: repo.appendingPathComponent(f), encoding: .utf8) else { continue }
                let numbered = s.components(separatedBy: "\n").enumerated().map { "\($0.offset + 1)\t\($0.element)" }
                section = "===== FILE: \(f) =====\n" + numbered.joined(separator: "\n") + "\n"
            }
            let n = section.utf8.count
            if used + n > limit { omitted.append(f); continue }
            out += section
            used += n
        }
        if !omitted.isEmpty {
            out += "\n[Not included because of the prompt size limit: \(omitted.joined(separator: ", ")). Ask \(Prefs.humanName) or another co-author if you need them.]\n"
        }
        return out
    }

    // MARK: Edit blocks

    static let blockRegex = try! NSRegularExpression(
        pattern: #"<<<EDIT[ \t]+(\S+)[ \t]*\n(.*?)\n===[ \t]*\n(.*?)\n?>>>"#,
        options: [.dotMatchesLineSeparators])

    static func applyEditBlocks(_ reply: String, repo: URL) async -> String {
        let ns = reply as NSString
        let matches = blockRegex.matches(in: reply, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return reply }
        var result = reply
        for m in matches.reversed() {
            let path = ns.substring(with: m.range(at: 1))
            let old = ns.substring(with: m.range(at: 2))
            let new = ns.substring(with: m.range(at: 3))
            let outcome = await LocalAgent.execute("edit_file", ["path": path, "old_string": old, "new_string": new],
                                                   repo: repo, edit: true)
            let note = outcome.hasPrefix("Error") ? "✗ Edit to \(path) not applied: \(outcome.dropFirst(7))" : "✎ Edited \(path)"
            let r = Range(m.range, in: result)!
            result.replaceSubrange(r, with: note)
        }
        return result
    }
}

/// Minimal protobuf reader: returns the first length-delimited value of a field.
enum Proto {
    static func field(_ number: Int, in data: Data) -> Data? {
        let b = [UInt8](data)
        var i = 0
        func varint() -> UInt64? {
            var v: UInt64 = 0, shift: UInt64 = 0
            while i < b.count {
                let c = b[i]; i += 1
                v |= UInt64(c & 0x7f) << shift
                if c < 0x80 { return v }
                shift += 7
                if shift > 63 { return nil }
            }
            return nil
        }
        while i < b.count {
            guard let key = varint() else { return nil }
            let f = Int(key >> 3), wt = Int(key & 7)
            switch wt {
            case 0: guard varint() != nil else { return nil }
            case 1: i += 8
            case 5: i += 4
            case 2:
                guard let len = varint(), i + Int(len) <= b.count else { return nil }
                if f == number { return Data(b[i..<(i + Int(len))]) }
                i += Int(len)
            default: return nil
            }
        }
        return nil
    }
}
