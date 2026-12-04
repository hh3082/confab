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
        // A copied selection with typeset math becomes LaTeX on the pasteboard.
        MathCopy.install()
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
        // ROUNDTABLE_TEST_COPY: four seconds after launch, select all and copy in each selectable
        // text view of the window, print what reached the pasteboard, and put the user's
        // clipboard back (checks what a selection copy of typeset math produces).
        if !(ProcessInfo.processInfo.environment["ROUNDTABLE_TEST_COPY"] ?? "").isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { CopyProbe.run() }
        }
        if !(ProcessInfo.processInfo.environment["ROUNDTABLE_FLOAT"] ?? "").isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                for w in NSApp.windows where w.isVisible { w.level = .floating; w.orderFrontRegardless() }
            }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Test hook (ROUNDTABLE_TEST_COPY="x1,y1,x2,y2;..."): for each segment (window points, origin at
/// the top left), drag the mouse across it inside this app, send Copy, and print what reached the
/// pasteboard. The clipboard is saved first and restored afterwards.
@MainActor enum CopyProbe {
    static func run() {
        let pb = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
        }
        func restore() {
            pb.clearContents()
            pb.writeObjects(saved.map { pairs -> NSPasteboardItem in
                let it = NSPasteboardItem()
                for (t, d) in pairs { it.setData(d, forType: t) }
                return it
            })
            print("clipboard restored (\(saved.count) item(s))")
        }
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else { print("no window"); restore(); exit(1) }
        let spec = ProcessInfo.processInfo.environment["ROUNDTABLE_TEST_COPY"] ?? ""
        let segments = spec.split(separator: ";").map { $0.split(separator: ",").compactMap { Double($0) } }.filter { $0.count == 4 }
        func escaped(_ s: String) -> String {
            s.unicodeScalars.map { u in
                (u.value >= 0x20 && u.value < 0x7F) || u == "\n" ? String(u) : String(format: "\\u{%X}", u.value)
            }.joined()
        }
        let h = window.frame.height
        func event(_ type: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: h - y), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        }
        var i = 0
        func next() {
            guard i < segments.count else { restore(); exit(0) }
            let s = segments[i]; i += 1
            pb.clearContents()
            let before = pb.changeCount
            if let d = event(.leftMouseDown, s[0], s[1]) { window.sendEvent(d) }
            for k in 1...10 {
                let t = Double(k) / 10
                if let m = event(.leftMouseDragged, s[0] + (s[2] - s[0]) * t, s[1] + (s[3] - s[1]) * t) { window.sendEvent(m) }
            }
            if let u = event(.leftMouseUp, s[2], s[3]) { window.sendEvent(u) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                // ⌘C as a key event, so the Edit menu and the copy fixer run as for a person.
                if let k = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, characters: "c", charactersIgnoringModifiers: "c",
                                            isARepeat: false, keyCode: 8) { NSApp.postEvent(k, atStart: false) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    let str = pb.changeCount != before ? (pb.string(forType: .string) ?? "(no string)") : "(nothing copied)"
                    print("segment \(i): types \(pb.types?.map(\.rawValue) ?? [])\n  \(escaped(String(str.prefix(400))))")
                    next()
                }
            }
        }
        next()
    }
}
