import Foundation

/// A participant served from an OpenAI-compatible endpoint (Ollama, LM Studio, llama.cpp
/// server, mlx_lm.server, vLLM). It has no CLI agent, so the app supplies the tools:
/// list_files, read_file, grep, and (Edit mode only) edit_file / create_file.
/// A participant that runs inside the app (no CLI process).
@MainActor
protocol InProcessAgent: StreamParser {
    var wasCancelled: Bool { get }
    func cancel()
    func run(prompt: String, mode: TurnMode, repo: URL, onUpdate: @escaping () -> Void) async
}

@MainActor
final class LocalAgent: InProcessAgent {
    private(set) var liveText = ""
    private(set) var finalText: String?
    private(set) var activity: String?
    private(set) var error: String?
    private(set) var wasCancelled = false
    private var task: URLSessionDataTask?
    /// Characters of reasoning the server returned this turn (0 = no sign of thinking).
    private(set) var thoughtChars = 0

    func consume(_ line: String) {}

    func cancel() {
        wasCancelled = true
        task?.cancel()
    }

    static let editableExtensions: Set<String> = ["tex", "bib", "sty", "cls", "bst"]
    static let maxRounds = 30

    func run(prompt: String, mode: TurnMode, repo: URL, onUpdate: @escaping () -> Void) async {
        let base = Prefs.localURL
        guard !base.isEmpty, let url = URL(string: base.hasSuffix("/") ? base + "chat/completions" : base + "/chat/completions") else {
            error = "No endpoint set. Open Roundtable Settings and enter the local model's server URL (for example http://mac-studio.local:11434/v1)."
            return
        }
        let model = Prefs.localModel
        guard !model.isEmpty else {
            error = "No model set. Open Roundtable Settings, then Fetch models or type the model id your server serves."
            return
        }
        var messages: [[String: Any]] = [
            ["role": "system", "content": "You can inspect the paper with the tools provided. Paths are relative to the repository root. Use the tools before making claims about the paper's content. When you are done, reply with your chat message as plain text (no tool call)."],
            ["role": "user", "content": prompt],
        ]
        let tools = LocalAgent.toolSpecs(edit: mode == .edit)

        for round in 0..<LocalAgent.maxRounds {
            if wasCancelled { return }
            var body: [String: Any] = ["model": model, "messages": messages, "temperature": 0.6, "stream": false]
            if Prefs.localThinking {
                // Qwen3 chat templates switch thinking on with enable_thinking (llama.cpp, vLLM, SGLang).
                body["chat_template_kwargs"] = ["enable_thinking": true]
            }
            // On the last round withhold tools so the model must answer.
            if round < LocalAgent.maxRounds - 1 { body["tools"] = tools }
            guard let resp = await post(url, body) else { return }
            guard let choice = (resp["choices"] as? [[String: Any]])?.first,
                  let msg = choice["message"] as? [String: Any] else {
                error = "Unexpected response from \(base): \(String(describing: resp).prefix(300))"
                return
            }
            let content = LocalAgent.stripThinking(msg["content"] as? String ?? "")
            let reasoning = (msg["reasoning_content"] as? String) ?? (msg["reasoning"] as? String) ?? ""
            if !reasoning.isEmpty || (msg["content"] as? String ?? "").contains("</think>") { thoughtChars += max(reasoning.count, 1) }
            let calls = msg["tool_calls"] as? [[String: Any]] ?? []
            if calls.isEmpty {
                finalText = content
                liveText = content
                activity = nil
                onUpdate()
                return
            }
            if !content.isEmpty { liveText = content; onUpdate() }
            var assistant: [String: Any] = ["role": "assistant", "content": msg["content"] as? String ?? "", "tool_calls": calls]
            if assistant["content"] as? String == "" { assistant["content"] = NSNull() }
            messages.append(assistant)
            for call in calls {
                let id = call["id"] as? String ?? UUID().uuidString
                let fn = call["function"] as? [String: Any] ?? [:]
                let name = fn["name"] as? String ?? ""
                var args: [String: Any] = [:]
                if let s = fn["arguments"] as? String, let d = s.data(using: .utf8),
                   let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { args = o }
                else if let o = fn["arguments"] as? [String: Any] { args = o }
                activity = "\(name) \((args["path"] as? String) ?? (args["pattern"] as? String) ?? "")"
                onUpdate()
                let result = await LocalAgent.execute(name, args, repo: repo, edit: mode == .edit)
                messages.append(["role": "tool", "tool_call_id": id, "content": result])
            }
        }
        error = "\(Prefs.localName) used \(LocalAgent.maxRounds) tool rounds without replying."
    }

    private func post(_ url: URL, _ body: [String: Any]) async -> [String: Any]? {
        var req = URLRequest(url: url, timeoutInterval: 900)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = Keychain.get(account: "local-api-key"), !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return await withCheckedContinuation { cont in
            let t = URLSession.shared.dataTask(with: req) { data, response, err in
                Task { @MainActor in
                    if let err {
                        if !self.wasCancelled { self.error = "Could not reach \(url.host ?? "server"): \(err.localizedDescription)" }
                        cont.resume(returning: nil); return
                    }
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard let data, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        self.error = "HTTP \(code): \(String(decoding: data ?? Data(), as: UTF8.self).prefix(300))"
                        cont.resume(returning: nil); return
                    }
                    if code >= 400 || o["error"] != nil {
                        let e = (o["error"] as? [String: Any])?["message"] as? String ?? (o["error"] as? String) ?? "HTTP \(code)"
                        self.error = e
                        cont.resume(returning: nil); return
                    }
                    cont.resume(returning: o)
                }
            }
            self.task = t
            t.resume()
        }
    }

    /// GET {base}/models. Returns model ids, or an error message.
    nonisolated static func listModels() async -> (ids: [String], error: String?) {
        let base = Prefs.localURL
        guard !base.isEmpty, let url = URL(string: base.hasSuffix("/") ? base + "models" : base + "/models") else {
            return ([], "No server URL set.")
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        if let key = Keychain.get(account: "local-api-key"), !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return ([], "HTTP \(code): \(String(decoding: data, as: UTF8.self).prefix(200))")
            }
            if let e = o["error"] as? [String: Any] { return ([], e["message"] as? String ?? "HTTP \(code)") }
            let ids = (o["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            return (ids, ids.isEmpty ? "The server listed no models." : nil)
        } catch {
            return ([], error.localizedDescription)
        }
    }

    nonisolated static func stripThinking(_ s: String) -> String {
        var t = s
        while let open = t.range(of: "<think>") {
            if let close = t.range(of: "</think>", range: open.upperBound..<t.endIndex) {
                t.removeSubrange(open.lowerBound..<close.upperBound)
            } else { t.removeSubrange(open.lowerBound..<t.endIndex) }
        }
        if let close = t.range(of: "</think>") { t.removeSubrange(t.startIndex..<close.upperBound) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Tools

    static func toolSpecs(edit: Bool) -> [[String: Any]] {
        func fn(_ name: String, _ desc: String, _ props: [String: Any], _ req: [String]) -> [String: Any] {
            ["type": "function", "function": ["name": name, "description": desc,
                                              "parameters": ["type": "object", "properties": props, "required": req]]]
        }
        let str: [String: Any] = ["type": "string"]
        let int: [String: Any] = ["type": "integer"]
        var specs = [
            fn("list_files", "List files in the repository (or a subdirectory).", ["path": str], []),
            fn("read_file", "Read a file with line numbers; for a PDF this returns its extracted text with [page N] markers. Optional 1-based start_line/end_line (max 400 lines per call).",
               ["path": str, "start_line": int, "end_line": int], ["path"]),
            fn("grep", "Search the folder's files and the text of its PDFs for a regular expression; returns file:line:text matches.",
               ["pattern": str, "path": str], ["pattern"]),
        ]
        if edit {
            specs.append(fn("edit_file", "Replace one exact, unique occurrence of old_string with new_string in a .tex/.bib file.",
                            ["path": str, "old_string": str, "new_string": str], ["path", "old_string", "new_string"]))
            specs.append(fn("create_file", "Create a new .tex/.bib file. Fails if the file exists.",
                            ["path": str, "content": str], ["path", "content"]))
        }
        return specs
    }

    /// Resolve a model-supplied path, refusing anything outside the repository.
    static func resolve(_ p: String, in repo: URL, allowTextDir: Bool = false) -> URL? {
        if allowTextDir {
            let td = Workspace.textDir(repo).standardizedFileURL.resolvingSymlinksInPath().path
            let u = URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath()
            if p.hasPrefix("/") && u.path.hasPrefix(td + "/") { return u }
        }
        let root = repo.standardizedFileURL.resolvingSymlinksInPath().path
        let u = (p.hasPrefix("/") ? URL(fileURLWithPath: p) : repo.appendingPathComponent(p))
            .standardizedFileURL.resolvingSymlinksInPath()
        guard u.path == root || u.path.hasPrefix(root + "/") else { return nil }
        if u.pathComponents.contains(".git") { return nil }
        return u
    }

    static func execute(_ name: String, _ a: [String: Any], repo: URL, edit: Bool) async -> String {
        let path = a["path"] as? String ?? ""
        switch name {
        case "list_files":
            let prefix = path.isEmpty || path == "." ? "" : (path.hasSuffix("/") ? path : path + "/")
            let lines = Workspace.files(repo).filter { prefix.isEmpty || $0.hasPrefix(prefix) }
                .map { $0.lowercased().hasSuffix(".pdf") ? "\($0)  (PDF; read_file returns its extracted text)" : $0 }
            return lines.isEmpty ? "(no files)" : lines.prefix(500).joined(separator: "\n")
        case "read_file":
            guard var u = resolve(path, in: repo, allowTextDir: true) else { return "Error: path outside the repository." }
            if u.pathExtension.lowercased() == "pdf" {
                // PDFs: return the extracted text (with [page N] markers).
                let rel = String(u.path.dropFirst(repo.standardizedFileURL.resolvingSymlinksInPath().path.count + 1))
                u = Workspace.textURL(repo, for: rel)
            }
            guard let s = try? String(contentsOf: u, encoding: .utf8) else { return "Error: cannot read \(path) as text." }
            let lines = s.components(separatedBy: "\n")
            let start = max(1, a["start_line"] as? Int ?? 1)
            let end = min(lines.count, a["end_line"] as? Int ?? (start + 399), start + 399)
            guard start <= lines.count else { return "(file has \(lines.count) lines)" }
            var out = (start...end).map { "\($0)\t\(lines[$0 - 1])" }.joined(separator: "\n")
            if end < lines.count { out += "\n[… \(lines.count - end) more lines; call again with start_line=\(end + 1)]" }
            return out
        case "grep":
            let pattern = a["pattern"] as? String ?? ""
            guard let dir = resolve(path.isEmpty ? "." : path, in: repo) else { return "Error: path outside the repository." }
            let r = await runCommand("git", ["grep", "-n", "-I", "-E", "--untracked", "-e", pattern, "--", dir.path], cwd: repo)
            var lines = r.stdout.split(separator: "\n").map(String.init)
            // Also search the text of the folder's PDFs, reported under the PDF's name.
            let td = Workspace.textDir(repo)
            let pr = await runCommand("grep", ["-rnI", "-E", "-e", pattern, "."], cwd: td)
            for l in pr.stdout.split(separator: "\n") {
                var s = String(l)
                if s.hasPrefix("./") { s.removeFirst(2) }
                lines.append(s.replacingOccurrences(of: ".pdf.txt:", with: ".pdf (text):"))
            }
            return lines.isEmpty ? "(no matches)" : lines.prefix(120).joined(separator: "\n")
        case "edit_file", "create_file":
            guard edit else { return "Error: editing is not allowed in Discuss mode." }
            guard let u = resolve(path, in: repo) else { return "Error: path outside the repository." }
            guard editableExtensions.contains(u.pathExtension.lowercased()) else { return "Error: only .tex/.bib/.sty/.cls/.bst files may be edited." }
            if u.lastPathComponent == DiscussionFile.fileName { return "Error: DISCUSSION.md is managed by the app." }
            if name == "create_file" {
                if FileManager.default.fileExists(atPath: u.path) { return "Error: \(path) already exists; use edit_file." }
                try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                do { try (a["content"] as? String ?? "").write(to: u, atomically: true, encoding: .utf8) }
                catch { return "Error: \(error.localizedDescription)" }
                return "Created \(path)."
            }
            guard let s = try? String(contentsOf: u, encoding: .utf8) else { return "Error: cannot read \(path)." }
            let old = a["old_string"] as? String ?? "", new = a["new_string"] as? String ?? ""
            guard !old.isEmpty else { return "Error: old_string is empty." }
            let count = s.components(separatedBy: old).count - 1
            guard count == 1 else { return "Error: old_string occurs \(count) times in \(path); it must occur exactly once. Include more context." }
            do { try s.replacingOccurrences(of: old, with: new).write(to: u, atomically: true, encoding: .utf8) }
            catch { return "Error: \(error.localizedDescription)" }
            return "Edited \(path)."
        default:
            return "Error: unknown tool \(name)."
        }
    }
}

extension LocalAgent {
    /// One small request, printing what the server returns (for checking thinking support).
    nonisolated static func probe() async -> String {
        let base = Prefs.localURL
        guard let url = URL(string: base.hasSuffix("/") ? base + "chat/completions" : base + "/chat/completions") else { return "No URL" }
        var req = URLRequest(url: url, timeoutInterval: 300)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = Keychain.get(account: "local-api-key"), !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        var body: [String: Any] = ["model": Prefs.localModel, "stream": false, "temperature": 0.6,
                                   "messages": [["role": "user", "content": "Is 391 prime? Answer yes or no, then one line of justification."]]]
        if Prefs.localThinking { body["chat_template_kwargs"] = ["enable_thinking": true] }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "No JSON reply" }
        let msg = ((o["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]) ?? [:]
        var out = "message keys: \(msg.keys.sorted())\nusage: \(o["usage"] ?? "none")\n"
        for k in ["reasoning_content", "reasoning"] { if let r = msg[k] as? String { out += "\(k): \(r.count) chars\n" } }
        let c = msg["content"] as? String ?? ""
        out += "content has <think>: \(c.contains("</think>"))\ncontent: \(stripThinking(c).prefix(300))"
        return out
    }
}
