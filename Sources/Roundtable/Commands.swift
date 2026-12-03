import SwiftUI
import AppKit

/// Menu commands. Every keyboard shortcut in the app is defined here, once; buttons in the
/// window only display the glyph.
///
/// The default menus this app gets (File: New Window ⌘N, Close ⌘W, Close All ⌥⌘W; Edit: ⌘Z,
/// ⇧⌘Z, ⌘X, ⌘C, ⌘V, ⌘A, Emoji & Symbols, with no Find submenu; Window: ⌘M; a hidden Toggle
/// Sidebar at ⌥⌘S) take none of the shortcuts below. ⌃⌘S is free because the split view has
/// no sidebar item and the app adds no SidebarCommands; ⌘- / ⌘0 / ⌘+ are free because there
/// is no Format > Font menu. "⌘+" matches ⇧⌘= on a US keyboard; plain ⌘= does not reach it.
///
/// Menu item states can lag the app state until a menu is opened, so only the states the
/// design requires are disabled (Send, Continue, Stop, Jump to Latest), and every action
/// re-checks its own condition.
struct AppCommands: Commands {
    @ObservedObject var o: Orchestrator
    @ObservedObject var ws: WindowState

    @AppStorage("composerMode") private var modeRaw = TurnMode.discuss.rawValue
    /// 0 means no limit. The default follows Prefs.roundLimit (which falls back to followUps).
    @AppStorage("roundLimit") private var roundLimit = Prefs.roundLimit ?? 0
    @AppStorage("showGraph") private var showGraph = true
    @AppStorage("dimEarlier") private var dimEarlier = true
    /// Message text size in points, 12-18. Kept integral so it reads the same as an Int.
    @AppStorage("textSize") private var textSize = AppCommands.defaultTextSize

    static let defaultTextSize = 14.0
    static let textSizes = 12.0...18.0

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Open Paper…") { o.chooseProject() }
                .keyboardShortcut("o")
        }

        CommandMenu("Message") {
            Button("Send") { ComposerActions.send(o, ws, mode: TurnMode(rawValue: modeRaw) ?? .discuss) }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!ComposerActions.canSend(o, ws))
            Button("Continue") { o.continueDiscussion() }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(o.messages.isEmpty || o.running)
            Button("Stop") { o.stop() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!o.running)
            Divider()
            Toggle("Discuss", isOn: modeBinding(.discuss))
                .keyboardShortcut("d", modifiers: [.command, .shift])
            Toggle("Edit", isOn: modeBinding(.edit))
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Divider()
            Button("Focus Message Field") { ws.focusRequest += 1 }
                .keyboardShortcut("l")
            // Disabled while the field has focus, so that ⌘↓ still moves the cursor there. If
            // the item fires anyway (its state lags focus), it does what ⌘↓ does in the field.
            Button("Jump to Latest") {
                if ws.fieldFocused {
                    NSApp.sendAction(#selector(NSResponder.moveToEndOfDocument(_:)), to: nil, from: nil)
                } else {
                    ws.jumpRequest += 1
                }
            }
            .keyboardShortcut(.downArrow, modifiers: .command)
            .disabled(ws.fieldFocused)
        }

        CommandMenu("Graph") {
            Menu("Presets") {
                Toggle("Round: everyone replies in turn", isOn: presetBinding(.round))
                Menu("Lead") {
                    ForEach(o.presetModels, id: \.self) { m in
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
            Button("Remove All Arrows") { o.graph.edges.removeAll() }
        }

        CommandGroup(after: .sidebar) {
            Button(showGraph ? "Hide Interaction Graph" : "Show Interaction Graph") {
                withAnimation { showGraph.toggle() }
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            Toggle("Dim Earlier Messages", isOn: $dimEarlier)
            Divider()
            Button("Smaller Text") { textSize = clampedSize(textSize - 1) }
                .keyboardShortcut("-")
            Button("Default Text Size") { textSize = AppCommands.defaultTextSize }
                .keyboardShortcut("0")
            Button("Larger Text") { textSize = clampedSize(textSize + 1) }
                .keyboardShortcut("+")
            Divider()
            Button("Reset Column Widths") {
                NotificationCenter.default.post(name: .roundtableResetColumns, object: nil)
            }
        }
    }

    /// Checked when the composer is in `m`; choosing the checked item does nothing.
    private func modeBinding(_ m: TurnMode) -> Binding<Bool> {
        Binding(get: { modeRaw == m.rawValue }, set: { on in if on { modeRaw = m.rawValue } })
    }

    /// Checked when the graph matches `p`. The `if on` guard keeps a click on the checked item
    /// from rebuilding the graph and losing block positions.
    private func presetBinding(_ p: InteractionGraph.Preset) -> Binding<Bool> {
        Binding(get: { o.graph.preset == p }, set: { on in if on { o.applyPreset(p) } })
    }

    private func clampedSize(_ v: Double) -> Double {
        min(max(v.rounded(), AppCommands.textSizes.lowerBound), AppCommands.textSizes.upperBound)
    }
}
