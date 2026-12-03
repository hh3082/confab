import SwiftUI
import AppKit

/// Light or dark for this session. Every launch starts by matching the system.
enum AppearanceChoice: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "Match System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// Light or dark for the whole app (all windows and Settings). Not saved: each launch starts
/// by matching the system.
final class AppAppearance: ObservableObject {
    @Published var choice: AppearanceChoice = .system {
        didSet { NSApp.appearance = choice.nsAppearance }
    }

    /// One click: switch to the opposite of what is showing now.
    func toggle() {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        choice = dark ? .light : .dark
    }
}

/// State of one window (one project): shared by its columns and, while the window is in front,
/// by the menu commands.
final class WindowState: ObservableObject {
    /// The message being written (composer column).
    @Published var draft = ""
    /// Whether the message field has keyboard focus (so ⌘↓ can move the cursor there).
    @Published var fieldFocused = false
    /// Incremented to ask the composer to focus its field (⌘L).
    @Published var focusRequest = 0
    /// Incremented to ask the transcript to scroll to the latest message (⌘↓).
    @Published var jumpRequest = 0
    /// Discuss or Edit for this window. A new window starts with the mode chosen last.
    @Published var mode: TurnMode = TurnMode(rawValue: UserDefaults.standard.string(forKey: "composerMode") ?? "") ?? .discuss {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "composerMode") }
    }
}

extension Notification.Name {
    /// Posted by "Reset Column Widths"; the split view resets its dividers.
    static let roundtableResetColumns = Notification.Name("roundtable.resetColumns")
}
