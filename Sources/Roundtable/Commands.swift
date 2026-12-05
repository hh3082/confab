import SwiftUI
import AppKit

/// Menu commands. Every keyboard shortcut in the app is defined here, once; buttons in the
/// window only display the glyph.
///
/// The default menus this app gets (File: New Window ⌘N, Close ⌘W, Close All ⌥⌘W; Edit: ⌘Z,
/// ⇧⌘Z, ⌘X, ⌘C, ⌘V, ⌘A, Emoji & Symbols, with no Find submenu; Window: ⌘M; a hidden Toggle
/// Sidebar at ⌥⌘S) take none of the shortcuts below. ⌃⌘S is free because the split view has
/// no sidebar item and the app adds no SidebarCommands; ⌘- / ⌘0 / ⌘= are free because there
/// is no Format > Font menu. Larger Text is ⌘= (as in most Mac apps), not ⌘+, which would
/// need ⇧⌘= on a US keyboard.
///
/// No item here is disabled. Menu item states lag the app state until a menu is opened, and
/// AppKit treats the key equivalent of a disabled item as handled without running it, so a
/// stale disabled state would swallow ⌘↩, ⌘. or ⌘↓. Each action checks its own condition
/// instead and does nothing when it does not hold.
struct AppCommands: Commands {
    @ObservedObject var appearance: AppAppearance
    /// The front window's project and window state; nil when no project window is in front.
    /// Each window has its own, so the menus always act on the window you are looking at.
    @FocusedObject private var focusedO: Orchestrator?
    @FocusedObject private var focusedWS: WindowState?
    /// Actions look up the front window when they run (menu closures can be stale); the focused
    /// objects only keep the menus' checkmarks and lists current.
    /// nil while the front window shows setup, so no command acts on the project behind it.
    private var o: Orchestrator? { ws == nil ? nil : (FrontWindow.current?.o ?? focusedO) }
    private var ws: WindowState? {
        let w = FrontWindow.current?.ws ?? focusedWS
        return w?.setupShown == true ? nil : w
    }
    @Environment(\.openWindow) private var openWindow

    /// Changes when the recent-projects list changes, so the Open Recent menu is rebuilt.
    @AppStorage("recentProjectsStamp") private var recentStamp = 0
    /// 0 means no limit. The same default as every other @AppStorage("roundLimit").
    @AppStorage("roundLimit") private var roundLimit = Prefs.roundLimitDefault
    @AppStorage("showGraph") private var showGraph = true
    @AppStorage("dimEarlier") private var dimEarlier = true
    /// Draw math with TeX (when installed) instead of as LaTeX source.
    @AppStorage("typesetMath") private var typesetMath = true
    /// Message text size in points, 12-18. Kept integral so it reads the same as an Int.
    @AppStorage("textSize") private var textSize = AppCommands.defaultTextSize

    static let defaultTextSize = 14.0
    static let textSizes = 12.0...18.0

    var body: some Commands {
        CommandGroup(after: .appSettings) {
            // Shown in the front window; it beeps if no project window is in front or a run is on.
            Button("Setup Assistant…") {
                if let ws { ws.setupRequest += 1 } else { NSSound.beep() }
            }
        }
        CommandGroup(after: .newItem) {
            Button("Open Paper…") { openPaper() }
                .keyboardShortcut("o")
            Menu("Open Recent") {
                let _ = recentStamp
                let recent = Prefs.recentProjects
                ForEach(recent, id: \.self) { p in
                    Button(AppCommands.recentLabel(p, among: recent)) { openProject(URL(fileURLWithPath: p)) }
                }
                if !recent.isEmpty { Divider() }
                Button("Clear Menu") { Prefs.clearRecent() }
            }
        }

        CommandMenu("Message") {
            // Send needs a non-blank draft, an open paper and no run (ComposerActions.send checks).
            Button("Send") {
                if let o, let ws { ComposerActions.send(o, ws, mode: ws.mode) }
            }
                .keyboardShortcut(.return, modifiers: .command)
            Button("Continue") { if let o { ComposerActions.continueDiscussion(o) } }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
            Button("Stop") { if let o { ComposerActions.stop(o) } }
                .keyboardShortcut(".", modifiers: .command)
            Divider()
            Toggle("Discuss", isOn: modeBinding(.discuss))
                .keyboardShortcut("d", modifiers: [.command, .shift])
            Toggle("Edit", isOn: modeBinding(.edit))
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Divider()
            Button("Focus Message Field") { ws?.focusRequest += 1 }
                .keyboardShortcut("l")
            Button("Jump to Latest") { AppCommands.jumpToLatest(ws, firstResponder: NSApp.keyWindow?.firstResponder) }
                .keyboardShortcut(.downArrow, modifiers: .command)
        }

        CommandMenu("Graph") {
            Menu("Presets") {
                Toggle("Round: everyone replies in turn", isOn: presetBinding(.round))
                Menu("Lead") {
                    ForEach(o?.presetModels ?? Speaker.agents, id: \.self) { m in
                        Toggle(m.agentName, isOn: presetBinding(.lead(m)))
                    }
                }
                Toggle("Lead and reviewer", isOn: presetBinding(.review))
            }
            Menu("Rounds") {
                Picker("Rounds", selection: $roundLimit) {
                    ForEach(1...8, id: \.self) { Text("\($0)").tag($0) }
                    Divider()
                    Text("No limit").tag(0)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Divider()
            Button("Remove All Arrows") { o?.graph.edges.removeAll() }
        }

        CommandGroup(after: .sidebar) {
            Button(showGraph ? "Hide Interaction Graph" : "Show Interaction Graph") {
                withAnimation { showGraph.toggle() }
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            Toggle("Dim Earlier Messages", isOn: $dimEarlier)
            Toggle("Typeset Math", isOn: Binding(get: { typesetMath }, set: { on in
                typesetMath = on
                // Turning it back on retries formulas that failed (perhaps TeX was fixed).
                if on { MathTeX.shared.reset() }
            }))
            Picker("Appearance", selection: $appearance.choice) {
                ForEach(AppearanceChoice.allCases) { a in Text(a.label).tag(a) }
            }
            Divider()
            Button("Smaller Text") { textSize = clampedSize(textSize - 1) }
                .keyboardShortcut("-")
            Button("Default Text Size") { textSize = AppCommands.defaultTextSize }
                .keyboardShortcut("0")
            Button("Larger Text") { textSize = clampedSize(textSize + 1) }
                .keyboardShortcut("=")
            Divider()
            Button("Reset Column Widths") {
                NotificationCenter.default.post(name: .roundtableResetColumns, object: NSApp.keyWindow)
            }
        }
    }

    /// ⌘↓. The menu sees the key before the focused view does, so when an editable text view
    /// has focus (the message field, or a field in Settings) the item does what ⌘↓ does there:
    /// it moves the cursor to the end of the text. Otherwise, also while text selected in the
    /// transcript holds focus (a read-only field editor), the transcript scrolls to the latest
    /// message.
    @MainActor static func jumpToLatest(_ ws: WindowState?, firstResponder: NSResponder?) {
        // ⌘↓ typed in a text field moves its cursor, as it would without the menu item; the
        // item chosen with the mouse scrolls the transcript.
        if let tv = firstResponder as? NSTextView, tv.isEditable, NSApp.currentEvent?.type == .keyDown {
            tv.moveToEndOfDocument(nil)
        } else {
            ws?.jumpRequest += 1
        }
    }

    /// Checked when the composer is in `m`; choosing the checked item does nothing.
    private func modeBinding(_ m: TurnMode) -> Binding<Bool> {
        Binding(get: { ws?.mode == m }, set: { on in if on { ws?.mode = m } })
    }

    /// Checked when the graph matches `p`. The `if on` guard keeps a click on the checked item
    /// from rebuilding the graph and losing block positions.
    private func presetBinding(_ p: InteractionGraph.Preset) -> Binding<Bool> {
        Binding(get: { o?.graph.preset == p }, set: { on in if on { o?.applyPreset(p) } })
    }

    /// Open Paper: in the front window if it is empty, otherwise in a new tab.
    private func openPaper() {
        if let o { o.chooseProject() } else if let url = Orchestrator.choosePaperFolder() { openWindow(value: url.path) }
    }

    private func openProject(_ url: URL) {
        if let open = o?.requestOpen { open(url) } else { openWindow(value: url.path) }
    }

    /// The folder name, with its parent folder when two recent projects share a name.
    static func recentLabel(_ path: String, among all: [String]) -> String {
        let name = (path as NSString).lastPathComponent
        let same = all.filter { ($0 as NSString).lastPathComponent == name }.count
        guard same > 1 else { return name }
        let parent = ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
        return "\(name) — \(parent)"
    }

    private func clampedSize(_ v: Double) -> Double {
        min(max(v.rounded(), AppCommands.textSizes.lowerBound), AppCommands.textSizes.upperBound)
    }
}
