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

/// A request to scroll the transcript to the view with `id`. The nonce makes a repeated
/// request for the same view a change.
struct ScrollRequest: Equatable {
    let id: String
    let nonce = UUID()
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
    /// Asks the transcript to scroll a view (by its id) to the top of the column. Set by a
    /// summary card when a long reply is folded from its end, so the summary comes back into view.
    @Published var scrollRequest: ScrollRequest? = nil
    /// Discuss or Edit for this window. Every window starts in Discuss, so Edit (which lets a
    /// model change files) is always a choice made in that window.
    @Published var mode: TurnMode = .discuss
    /// Incremented by Roundtable > Setup Assistant… to show setup in this window.
    @Published var setupRequest = 0
    /// Setup is shown in place of this window's content; menu commands leave the hidden project alone.
    @Published var setupShown = false
}

extension Notification.Name {
    /// Posted by "Reset Column Widths"; the split view resets its dividers.
    static let roundtableResetColumns = Notification.Name("roundtable.resetColumns")
}

/// The project window in front, looked up when a menu command runs. Menu closures can hold a
/// window that was in front when the menu was last built, so actions resolve their target here.
@MainActor enum FrontWindow {
    private final class Entry {
        weak var window: NSWindow?
        weak var o: Orchestrator?
        weak var ws: WindowState?
        init(_ w: NSWindow, _ o: Orchestrator, _ ws: WindowState) { window = w; self.o = o; self.ws = ws }
    }
    private static var entries: [Entry] = []

    static func register(_ w: NSWindow, _ o: Orchestrator, _ ws: WindowState) {
        entries.removeAll { $0.window == nil || $0.window === w }
        entries.append(Entry(w, o, ws))
    }

    /// The key window's project, else the main window's (Settings in front: nil).
    static var current: (o: Orchestrator, ws: WindowState)? {
        for w in [NSApp.keyWindow, NSApp.mainWindow].compactMap({ $0 }) {
            if let e = entries.first(where: { $0.window === w }), let o = e.o, let ws = e.ws { return (o, ws) }
        }
        return nil
    }
}
