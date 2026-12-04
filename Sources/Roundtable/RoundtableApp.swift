import SwiftUI
import AppKit

struct RoundtableApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var appearance = AppAppearance()

    var body: some Scene {
        // One window per project; the value is the project's folder path. macOS restores the
        // windows (and their projects) at launch, and opening a project that is already open
        // brings its window forward.
        WindowGroup("Roundtable", for: String.self) { $path in
            ProjectWindow(path: $path)
                .environmentObject(appearance)
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(RoundtableApp.testWindowSize ?? CGSize(width: 1440, height: 900))
        .commands { AppCommands(appearance: appearance) }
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
        // A crash or a quit during a turn leaves the busy marker behind; nothing runs at launch.
        if !Orchestrator.headless { Orchestrator.writeBusyMarker(false) }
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
        // ROUNDTABLE_FLOAT: keep the window on screen above others without taking focus, so an
        // occluded window does not defer SwiftUI updates during a layout check.
        if ProcessInfo.processInfo.environment["ROUNDTABLE_FLOAT"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                for w in NSApp.windows where w.isVisible { w.level = .floating; w.orderFrontRegardless() }
            }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
