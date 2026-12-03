import Foundation
import SwiftUI

enum Speaker: String, CaseIterable, Codable, Hashable {
    case human, claude, gemini, mistral, system

    static let agents: [Speaker] = [.claude, .gemini, .mistral]

    var agentName: String {
        switch self {
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        case .mistral: return "Mistral"
        case .system: return "System"
        case .human: return Prefs.humanName
        }
    }

    var color: Color {
        switch self {
        case .claude: return Color(red: 0.80, green: 0.47, blue: 0.33)
        case .gemini: return Color(red: 0.26, green: 0.52, blue: 0.96)
        case .mistral: return Color(red: 0.98, green: 0.55, blue: 0.10)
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
        let n = d.string(forKey: "humanName") ?? ""
        return n.isEmpty ? "Harsha" : n
    }

    static func enabled(_ s: Speaker) -> Bool {
        d.object(forKey: "enabled.\(s.rawValue)") as? Bool ?? true
    }

    static func model(_ s: Speaker) -> String {
        (d.string(forKey: "model.\(s.rawValue)") ?? "").trimmingCharacters(in: .whitespaces)
    }

    static func extraArgs(_ s: Speaker) -> [String] {
        let raw = d.string(forKey: "extraArgs.\(s.rawValue)") ?? ""
        return raw.split(separator: " ").map(String.init).filter { !$0.isEmpty }
    }

    static var followUps: Int {
        d.object(forKey: "followUps") as? Int ?? 3
    }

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
