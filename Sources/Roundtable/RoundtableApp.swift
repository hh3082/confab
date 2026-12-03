import SwiftUI
import AppKit

struct RoundtableApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var orchestrator = Orchestrator()

    var body: some Scene {
        WindowGroup("Roundtable") {
            ContentView()
                .environmentObject(orchestrator)
                .frame(minWidth: 820, minHeight: 560)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Open Paper…") { orchestrator.chooseProject() }
                    .keyboardShortcut("o")
            }
        }
        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
