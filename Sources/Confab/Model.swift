import Foundation
import SwiftUI

enum Speaker: String, CaseIterable, Codable, Hashable {
    case human, claude, gemini, mistral, gpt, local, system

    /// Seats in turn order. GPT sits after Mistral and before the local model, so presets for
    /// a table without GPT keep their old order.
    static let agents: [Speaker] = [.claude, .gemini, .mistral, .gpt, .local]

    var agentName: String {
        switch self {
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        case .mistral: return "Mistral"
        case .gpt: return "GPT"
        case .local: return Prefs.localName
        case .system: return "System"
        case .human: return Prefs.humanName
        }
    }

    var isAgent: Bool { Speaker.agents.contains(self) }
    /// Whether the seat can be the graph's editor. GPT (through Codex) takes part in discussion only.
    var canEdit: Bool { isAgent && self != .gpt }

    /// Map a name written in DISCUSSION.md back to a speaker.
    static func from(name: String) -> Speaker {
        switch name.lowercased() {
        case "claude": return .claude
        case "gemini": return .gemini
        case "mistral": return .mistral
        case "gpt": return .gpt
        case "system": return .system
        default: return Prefs.isLocalName(name) ? .local : .human
        }
    }
}

enum TurnMode: String, CaseIterable, Codable {
    case discuss, edit
    var label: String { self == .discuss ? "Discuss" : "Edit" }
}

struct ChatMessage: Identifiable, Equatable {
    let id = UUID()
    var speaker: Speaker
    var name: String
    var date: Date
    var mode: TurnMode? = nil
    var text: String
    var activity: String? = nil
    var isStreaming = false
    var isError = false
    var commitSHA: String? = nil
}

/// User preferences, stored in UserDefaults (keys for Gemini, Mistral and the local server are in the Keychain).
enum Prefs {
    static var d: UserDefaults { .standard }

    /// The user's name in DISCUSSION.md. A saved name that would read as a model's (or that
    /// breaks the entry header) is not used; the account's first name stands in.
    static var humanName: String {
        let n = (d.string(forKey: "humanName") ?? "").trimmingCharacters(in: .whitespaces)
        let unusable = n.isEmpty || n.contains("·") || n.contains("\n") || isReservedName(n, forLocal: false)
        return unusable ? defaultHumanName : n
    }
    /// First name of the macOS account, used until the user sets a name.
    static var defaultHumanName: String {
        NSFullUserName().split(separator: " ").first.map(String.init) ?? "Me"
    }

    static func enabled(_ s: Speaker) -> Bool {
        d.object(forKey: "enabled.\(s.rawValue)") == nil ? (s != .local && s != .gpt) : d.bool(forKey: "enabled.\(s.rawValue)")
    }

    static func model(_ s: Speaker) -> String {
        (d.string(forKey: "model.\(s.rawValue)") ?? "").trimmingCharacters(in: .whitespaces)
    }

    static func extraArgs(_ s: Speaker) -> [String] {
        let raw = d.string(forKey: "extraArgs.\(s.rawValue)") ?? ""
        return raw.split(separator: " ").map(String.init).filter { !$0.isEmpty }
    }

    static var followUps: Int {
        d.object(forKey: "followUps") == nil ? 3 : d.integer(forKey: "followUps")
    }

    /// Rounds per loop: rounds of briefs per model and extra turns from @mentions per
    /// conversation. nil means no limit; the per-message turn backstop still applies.
    static var roundLimit: Int? {
        let v = d.object(forKey: "roundLimit") as? Int ?? roundLimitDefault
        return v <= 0 ? nil : v
    }
    /// The value @AppStorage("roundLimit") falls back to when the key is unset (carries over
    /// the old follow-ups setting).
    static var roundLimitDefault: Int { max(1, followUps) }
    static func roundLimitLabel(_ v: Int) -> String { v <= 0 ? "No limit" : "\(v)" }

    static var groundRules: String {
        let r = d.string(forKey: "groundRules") ?? ""
        return r.isEmpty ? defaultGroundRules : r
    }

    static let defaultGroundRules = """
    - The human lead author writes the prose. Your job is to verify claims, mathematics, notation, citations and internal consistency, and to propose content when asked.
    - Do not rewrite sentences for style unless the human lead asks.
    - Do not overstate what a cited paper shows. If you have not read the source, say so.
    - Disagree with another participant when you think they are wrong, and say why.
    """

    static var transcriptLimit: Int {
        d.object(forKey: "transcriptLimit") as? Int ?? 80_000
    }

    /// OpenAI-compatible base URL for the local model, e.g. http://localhost:11434/v1
    static var localURL: String { (d.string(forKey: "local.url") ?? "").trimmingCharacters(in: .whitespaces) }
    static var localModel: String {
        (d.string(forKey: "local.model") ?? "").trimmingCharacters(in: .whitespaces)
    }
    /// The local model's one-word name in the discussion: its @mention and its DISCUSSION.md
    /// header. "Qwen" until it is set, so discussions written before it existed keep their names.
    static var localName: String {
        let n = (d.string(forKey: "local.name") ?? "").trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? "Qwen" : n
    }
    /// Names the local model had before; entries written under them still belong to it.
    static var localNameHistory: [String] { d.stringArray(forKey: "local.nameHistory") ?? [] }
    static func setLocalName(_ name: String) {
        let old = localName
        let new = name.trimmingCharacters(in: .whitespaces)
        guard !new.isEmpty, new != old else { return }
        var h = localNameHistory.filter { $0.caseInsensitiveCompare(new) != .orderedSame }
        if !h.contains(where: { $0.caseInsensitiveCompare(old) == .orderedSame }) { h.append(old) }
        d.set(h, forKey: "local.nameHistory")
        d.set(new, forKey: "local.name")
    }
    /// The local model's current name, an earlier one, or "Qwen" (the name before names were set).
    static func isLocalName(_ s: String) -> Bool {
        ([localName, "Qwen"] + localNameHistory).contains { $0.caseInsensitiveCompare(s) == .orderedSame }
    }
    /// Names a person or the local model may not take: another seat's, System's, or "all". A
    /// person may not take any name the local model has had either ("Qwen" included), because
    /// entries under those names belong to the local model.
    static func isReservedName(_ s: String, forLocal: Bool) -> Bool {
        let n = s.trimmingCharacters(in: .whitespaces)
        let taken = ["claude", "gemini", "mistral", "gpt", "system", "all", "everyone", "you"]
        if taken.contains(n.lowercased()) { return true }
        if forLocal { return n.caseInsensitiveCompare(humanName) == .orderedSame }
        return isLocalName(n)
    }
    /// A local model's name: one word of letters and digits (no hyphen, so that "@Name" never
    /// reads as another seat's name followed by a suffix).
    static func isValidLocalName(_ s: String) -> Bool {
        let n = s.trimmingCharacters(in: .whitespaces)
        return !n.isEmpty && n.allSatisfy { $0.isLetter || $0.isNumber }
    }
    /// Local models often run with a small context window; send them a shorter transcript.
    static var localTranscriptLimit: Int { d.object(forKey: "local.transcriptLimit") as? Int ?? 24_000 }

    /// How Gemini is reached: "cli" (default) or "antigravity" (experimental: relies on
    /// Antigravity's undocumented local server and conversation database).
    static var geminiBackend: String { d.string(forKey: "gemini.backend") ?? "cli" }
    static var geminiViaAntigravity: Bool { geminiBackend != "cli" }

    /// Context window per model, in tokens.
    static func contextTokens(_ s: Speaker) -> Int {
        let v = d.integer(forKey: "context.\(s.rawValue)")
        if v > 0 { return v }
        return s == .local || s == .gpt ? 256_000 : 1_000_000
    }
    /// Characters of transcript (plus inlined paper, for Gemini) sent per turn: 60% of the
    /// window at a conservative 3 characters per token, leaving room for files the model
    /// reads with its tools, its thinking, and its reply.
    static func promptChars(_ s: Speaker) -> Int { Int(Double(contextTokens(s)) * 0.6 * 3.0) }

    /// Claude Code effort level (low, medium, high, xhigh, max).
    static var claudeEffort: String { d.string(forKey: "effort.claude") ?? "max" }
    /// Ask the local model to think before replying (sent as the chat template's enable_thinking,
    /// which Qwen3 and some other templates read; other servers ignore it).
    static var localThinking: Bool { d.object(forKey: "local.thinking") == nil ? true : d.bool(forKey: "local.thinking") }

    /// "round": everyone talks in turn. "lead": one model briefs the others, who work in parallel.
    static var conversationMode: String { d.string(forKey: "conversationMode") ?? "round" }
    static var leadAgent: Speaker {
        let s = Speaker.from(name: d.string(forKey: "leadAgent") ?? "claude")
        return s.isAgent ? s : .claude
    }

    static var lastProject: String? {
        get { d.string(forKey: "lastProject") }
        set { d.set(newValue, forKey: "lastProject") }
    }
}

extension Date {
    static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
    var stamp: String { Date.stampFormatter.string(from: self) }
}
