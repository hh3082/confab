import SwiftUI
import AppKit

/// Stub: menu commands (replaced by the redesign). Every keyboard shortcut is defined here
/// once; buttons in the window only display the glyph.
struct AppCommands: Commands {
    @ObservedObject var o: Orchestrator
    @ObservedObject var ws: WindowState

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Open Paper…") { o.chooseProject() }
                .keyboardShortcut("o")
        }
    }
}
