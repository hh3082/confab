import SwiftUI
import AppKit

struct RoundtableApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var orchestrator = Orchestrator()

    var body: some Scene {
        WindowGroup("Roundtable") {
            ContentView()
                .environmentObject(orchestrator)
                .frame(minWidth: 880, minHeight: 640)
        }
        .defaultSize(width: 1320, height: 860)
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
        // ROUNDTABLE_NO_ACTIVATE: open in the background without taking focus (layout checks).
        if ProcessInfo.processInfo.environment["ROUNDTABLE_NO_ACTIVATE"] == nil {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
