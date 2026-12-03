import SwiftUI
import AppKit

struct RoundtableApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var orchestrator = Orchestrator()
    @StateObject private var windowState = WindowState()

    var body: some Scene {
        WindowGroup("Roundtable") {
            ContentView()
                .environmentObject(orchestrator)
                .environmentObject(windowState)
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(RoundtableApp.testWindowSize ?? CGSize(width: 1440, height: 900))
        .commands { AppCommands(o: orchestrator, ws: windowState) }
        Settings {
            SettingsView()
        }
    }
}

extension RoundtableApp {
    /// ROUNDTABLE_WINDOW=1200x800 sets the first window's size (layout checks).
    static var testWindowSize: CGSize? {
        guard let v = ProcessInfo.processInfo.environment["ROUNDTABLE_WINDOW"] else { return nil }
        let p = v.split(separator: "x").compactMap { Double($0) }
        return p.count == 2 ? CGSize(width: p[0], height: p[1]) : nil
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        // ROUNDTABLE_APPEARANCE=light|dark forces an appearance (layout checks).
        switch ProcessInfo.processInfo.environment["ROUNDTABLE_APPEARANCE"] {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        // ROUNDTABLE_NO_ACTIVATE: open in the background without taking focus (layout checks).
        if ProcessInfo.processInfo.environment["ROUNDTABLE_NO_ACTIVATE"] == nil {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
