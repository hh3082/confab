import Foundation
import SwiftUI

enum Speaker: String, CaseIterable, Codable, Hashable {
    case human, claude, gemini, mistral, local, system

    static let agents: [Speaker] = [.claude, .gemini, .mistral, .local]

    var agentName: String {
        switch self {
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        case .mistral: return "Mistral"
        case .local: return "Qwen"
        case .system: return "System"
        case .human: return Prefs.humanName
        }
    }

    var color: Color {
        switch self {
        case .claude: return Color(red: 0.80, green: 0.47, blue: 0.33)
        case .gemini: return Color(red: 0.26, green: 0.52, blue: 0.96)
        case .mistral: return Color(red: 0.98, green: 0.55, blue: 0.10)
        case .local: return Color(red: 0.55, green: 0.35, blue: 0.85)
        case .system: return .secondary
        case .human: return Color(red: 0.25, green: 0.60, blue: 0.40)
        }
    }

    var isAgent: Bool { Speaker.agents.contains(self) }

    /// Map a name written in DISCUSSION.md back to a speaker.
    static func from(name: String) -> Speaker {
        switch name.lowercased() {
        case "claude": return .claude
        case "gemini": return .gemini
        case "mistral": return .mistral
        case "qwen": return .local
        case "system": return .system
        default: return .human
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

/// User preferences, stored in UserDefaults (and the Keychain for the Mistral key).
enum Prefs {
    static var d: UserDefaults { .standard }

    static var humanName: String {
        let n = (d.string(forKey: "humanName") ?? "").trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? defaultHumanName : n
    }
    /// First name of the macOS account, used until the user sets a name.
    static var defaultHumanName: String {
        NSFullUserName().split(separator: " ").first.map(String.init) ?? "Me"
    }

    static func enabled(_ s: Speaker) -> Bool {
        d.object(forKey: "enabled.\(s.rawValue)") == nil ? (s != .local) : d.bool(forKey: "enabled.\(s.rawValue)")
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
        let v = d.object(forKey: "roundLimit") as? Int ?? max(1, followUps)
        return v <= 0 ? nil : v
    }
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

    /// OpenAI-compatible base URL for the local model, e.g. http://mac-studio.local:11434/v1
    static var localURL: String { (d.string(forKey: "local.url") ?? "").trimmingCharacters(in: .whitespaces) }
    static var localModel: String {
        (d.string(forKey: "local.model") ?? "").trimmingCharacters(in: .whitespaces)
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
        return s == .local ? 256_000 : 1_000_000
    }
    /// Characters of transcript (plus inlined paper, for Gemini) sent per turn: 60% of the
    /// window at a conservative 3 characters per token, leaving room for files the model
    /// reads with its tools, its thinking, and its reply.
    static func promptChars(_ s: Speaker) -> Int { Int(Double(contextTokens(s)) * 0.6 * 3.0) }

    /// Claude Code effort level (low, medium, high, xhigh, max).
    static var claudeEffort: String { d.string(forKey: "effort.claude") ?? "max" }
    /// Ask the local model for its thinking mode (Qwen3 chat template).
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
