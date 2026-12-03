import Foundation
import Security

/// One turn's command line for a provider CLI.
struct AgentCommand {
    var executable: String
    var arguments: [String]
    var env: [String: String]
    var tempFiles: [URL] = []
    var stdin: Data? = nil
}

/// Accumulates a provider's streamed output into display text, activity and errors.
@MainActor
protocol StreamParser: AnyObject {
    var liveText: String { get }
    var finalText: String? { get }
    var activity: String? { get }
    var error: String? { get }
    func consume(_ line: String)
}

enum AgentFactory {
    static func command(for agent: Speaker, mode: TurnMode, prompt: String, repo: URL) -> AgentCommand {
        let model = Prefs.model(agent)
        let extra = Prefs.extraArgs(agent)
        switch agent {
        case .claude:
            // Subscription login: make sure an API key in the environment does not take over.
            // The prompt goes on stdin (argv is capped at about 1 MB).
            var args = ["-p", "--output-format", "stream-json", "--verbose",
                        "--include-partial-messages", "--add-dir", Workspace.textDir(repo).path]
            switch mode {
            case .discuss:
                args += ["--permission-mode", "default",
                         "--allowedTools", "Read,Grep,Glob,WebSearch,WebFetch",
                         "--disallowedTools", "Edit,Write,MultiEdit,NotebookEdit,Bash"]
            case .edit:
                args += ["--permission-mode", "acceptEdits",
                         "--allowedTools", "Read,Grep,Glob,Edit,MultiEdit,Write,WebSearch,WebFetch",
                         "--disallowedTools", "Bash,NotebookEdit"]
            }
            if !model.isEmpty { args += ["--model", model] }
            args += ["--effort", Prefs.claudeEffort]
            return AgentCommand(executable: "claude", arguments: args + extra,
                                env: Shell.environment(removing: ["ANTHROPIC_API_KEY", "CLAUDECODE"]),
                                stdin: Data(prompt.utf8))

        case .gemini:
            var args = ["-p", prompt, "--output-format", "stream-json", "--skip-trust"]
            // plan = read-only; auto_edit = file edits auto-approved, shell still needs approval.
            args += ["--approval-mode", mode == .discuss ? "plan" : "auto_edit"]
            if !model.isEmpty { args += ["-m", model] }
            return AgentCommand(executable: "gemini", arguments: args + extra, env: Shell.environment())

        case .mistral:
            // The default (Rust) Vibe harness accepts -p but not --prompt-file.
            var args = ["-p", "--output", "streaming",
                        "--workdir", repo.path, "--add-dir", Workspace.textDir(repo).path,
                        "--trust", "--max-turns", "60", "--agent", "auto-approve"]
            // --enabled-tools in programmatic mode disables every tool not listed.
            var tools = ["read_file", "grep", "web_search", "web_fetch"]
            if mode == .edit { tools += ["edit", "write_file"] }
            for t in tools { args += ["--enabled-tools", t] }
            var env: [String: String] = [:]
            if let key = Keychain.get(account: "mistral-api-key"), !key.isEmpty { env["MISTRAL_API_KEY"] = key }
            _ = model // Vibe picks its model from ~/.vibe/config.toml (active_model).
            return AgentCommand(executable: "vibe", arguments: args + extra,
                                env: Shell.environment(adding: env), stdin: Data(prompt.utf8))

        default:
            fatalError("no CLI for \(agent)")
        }
    }

    @MainActor static func parser(for agent: Speaker) -> StreamParser {
        switch agent {
        case .claude: return ClaudeParser()
        case .gemini: return GeminiParser()
        default: return VibeParser()
        }
    }

    static func loginHint(for agent: Speaker) -> String {
        switch agent {
        case .claude: return "Open Terminal, run `claude`, and type /login."
        case .gemini where Prefs.geminiViaAntigravity: return "Open the Antigravity app and make sure you are signed in."
        case .gemini: return "Open Terminal and run `gemini` once to sign in with your Google account (choose Login with Google; Workspace/Enterprise accounts may also need GOOGLE_CLOUD_PROJECT set)."
        case .mistral: return "Open Terminal and run `vibe --setup`, or store a Mistral API key in Roundtable Settings."
        default: return ""
        }
    }
}

// MARK: - JSON helpers

private func json(_ line: String) -> [String: Any]? {
    guard let d = line.data(using: .utf8),
          let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
    return o
}

private func describeTool(_ name: String, _ input: [String: Any]?) -> String {
    let keys = ["file_path", "path", "absolute_path", "pattern", "query", "url", "command"]
    if let input {
        for k in keys {
            if let v = input[k] as? String, !v.isEmpty {
                let short = (v as NSString).lastPathComponent.isEmpty ? v : (k.contains("path") ? (v as NSString).lastPathComponent : v)
                return "\(name) \(short.prefix(80))"
            }
        }
    }
    return name
}

// MARK: - Claude Code (stream-json)

final class ClaudeParser: StreamParser {
    private(set) var liveText = ""
    private(set) var finalText: String?
    private(set) var activity: String?
    private(set) var error: String?
    private var sawMessage = false

    func consume(_ line: String) {
        guard let o = json(line), let type = o["type"] as? String else { return }
        switch type {
        case "stream_event":
            guard let ev = o["event"] as? [String: Any], let et = ev["type"] as? String else { return }
            if et == "message_start" {
                if sawMessage && !liveText.isEmpty && !liveText.hasSuffix("\n\n") { liveText += "\n\n" }
                sawMessage = true
            } else if et == "content_block_delta",
                      let delta = ev["delta"] as? [String: Any],
                      delta["type"] as? String == "text_delta",
                      let t = delta["text"] as? String {
                liveText += t
                activity = nil
            } else if et == "content_block_start",
                      let cb = ev["content_block"] as? [String: Any],
                      cb["type"] as? String == "tool_use",
                      let name = cb["name"] as? String {
                activity = name
            }
        case "assistant":
            guard let msg = o["message"] as? [String: Any],
                  let content = msg["content"] as? [[String: Any]] else { return }
            for block in content {
                if block["type"] as? String == "tool_use", let name = block["name"] as? String {
                    activity = describeTool(name, block["input"] as? [String: Any])
                }
            }
            if o["is_api_error_message"] as? Bool == true || o["error"] != nil {
                let text = content.compactMap { $0["text"] as? String }.joined()
                error = text.isEmpty ? (o["error"] as? String ?? "API error") : text
            }
        case "result":
            if o["is_error"] as? Bool == true {
                error = (o["result"] as? String) ?? error ?? "Claude reported an error."
            } else if let r = o["result"] as? String {
                finalText = r
            }
        default:
            break
        }
    }
}

// MARK: - Gemini CLI (stream-json)

final class GeminiParser: StreamParser {
    private(set) var liveText = ""
    private(set) var finalText: String?
    private(set) var activity: String?
    private(set) var error: String?

    func consume(_ line: String) {
        guard let o = json(line), let type = o["type"] as? String else { return }
        switch type {
        case "message":
            guard (o["role"] as? String) == "assistant" || (o["role"] as? String) == "model" else { return }
            let piece: String
            if let s = o["content"] as? String { piece = s }
            else if let arr = o["content"] as? [[String: Any]] { piece = arr.compactMap { $0["text"] as? String }.joined() }
            else { piece = "" }
            if (o["delta"] as? Bool) == true { liveText += piece } else { liveText += (liveText.isEmpty ? "" : "\n\n") + piece }
            activity = nil
        case "tool_use", "tool_call":
            let name = (o["tool_name"] as? String) ?? (o["name"] as? String) ?? "tool"
            activity = describeTool(name, (o["parameters"] as? [String: Any]) ?? (o["args"] as? [String: Any]))
        case "error":
            error = (o["message"] as? String) ?? (o["error"] as? String) ?? "Gemini reported an error."
        case "result":
            if let status = o["status"] as? String, status != "success" {
                if let e = o["error"] as? [String: Any] { error = (e["message"] as? String) ?? "Gemini error" }
                else { error = error ?? "Gemini finished with status \(status)." }
            }
            if let r = o["response"] as? String, !r.isEmpty { finalText = r }
        default:
            break
        }
    }
}

// MARK: - Mistral Vibe (--output streaming: one JSON message entry per line)

final class VibeParser: StreamParser {
    private var order: [String] = []
    private var texts: [String: String] = [:]
    private(set) var activity: String?
    private(set) var error: String?

    var liveText: String { order.compactMap { texts[$0] }.filter { !$0.isEmpty }.joined(separator: "\n\n") }
    var finalText: String? {
        // The last assistant message with text is the reply; earlier ones are narration.
        order.reversed().compactMap { texts[$0] }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func consume(_ line: String) {
        guard let o = json(line) else {
            if line.hasPrefix("Error:") { error = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
            return
        }
        let role = o["role"] as? String
        let type = o["type"] as? String ?? ""
        if role == "assistant" {
            let id = (o["id"] as? String) ?? UUID().uuidString
            var text = ""
            if let s = o["content"] as? String { text = s }
            else if let parts = o["content"] as? [[String: Any]] {
                for p in parts {
                    let pt = p["type"] as? String ?? ""
                    if pt == "text", let t = p["text"] as? String { text += t }
                    else if pt.contains("tool") || pt.contains("function") {
                        let name = (p["name"] as? String) ?? (p["toolName"] as? String) ?? "tool"
                        activity = describeTool(name, (p["input"] as? [String: Any]) ?? (p["arguments"] as? [String: Any]))
                    }
                }
            }
            if let calls = o["tool_calls"] as? [[String: Any]], let c = calls.last {
                let fn = c["function"] as? [String: Any]
                activity = (fn?["name"] as? String) ?? (c["name"] as? String) ?? "tool"
            }
            if texts[id] == nil { order.append(id) }
            texts[id] = text
        } else if role == "tool" || type.contains("tool") {
            let name = (o["name"] as? String) ?? (o["toolName"] as? String) ?? (o["tool_name"] as? String) ?? "tool"
            activity = name
        } else if type == "error" || o["error"] != nil {
            error = (o["message"] as? String) ?? (o["error"] as? String) ?? "Vibe reported an error."
        }
    }
}

// MARK: - Keychain

enum Keychain {
    static let service = "Roundtable"

    static func set(_ value: String, account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}
