import SwiftUI
import AppKit

/// The root of one window: one project, with its own orchestrator and window state. The window's
/// value (the project path) is what macOS restores at launch.
struct ProjectWindow: View {
    @Binding var path: String?
    @StateObject private var o: Orchestrator
    @StateObject private var ws = WindowState()
    @Environment(\.openWindow) private var openWindow
    /// The first window of a launch with no project reopens the last one.
    private static var launched = false
    /// This window took the last project at launch (not something the user asked for here).
    @State private var autoOpened = false
    /// The setup assistant, while it is shown in place of the window's content.
    @State private var setup: SetupModel?
    /// Only the first window of a launch shows setup on its own.
    private static var setupOffered = false

    init(path: Binding<String?>) {
        _path = path
        _o = StateObject(wrappedValue: Orchestrator(project: path.wrappedValue))
    }

    var body: some View {
        ContentView()
            // Setup is a sheet over the window, not the whole window.
            .sheet(item: $setup) { m in
                SetupView(m: m, onDone: { finishSetup($0) },
                          onCancel: m.rerun ? { self.setup = nil } : nil)
            }
            .environmentObject(o)
            .environmentObject(ws)
            .environmentObject(o.summarizer)
            .focusedSceneObject(o)
            .focusedSceneObject(ws)
            .background(WindowConfigurator(running: o.running) { [weak o, weak ws] w in
                if let o, let ws { FrontWindow.register(w, o, ws) }
            })
            .onAppear {
                o.windowReopened()
                // The closure holds the orchestrator weakly: the orchestrator owns it.
                let binding = $path, open = openWindow
                o.requestOpen = { [weak o] url in
                    ProjectWindow.route(url, from: o, path: binding, openWindow: open)
                }
                if let p = path, !FileManager.default.fileExists(atPath: p) {
                    // Restored for a folder that is gone: become an empty window.
                    path = nil
                    o.banner = "\((p as NSString).abbreviatingWithTildeInPath) no longer exists. Open another paper."
                }
                if !ProjectWindow.launched {
                    ProjectWindow.launched = true
                    if path == nil, let last = Prefs.lastProject, FileManager.default.fileExists(atPath: last),
                       Orchestrator.showing(last) == nil {
                        autoOpened = true
                        path = last
                    }
                }
                // First launch on this Mac: the splash, then setup as a sheet on the first empty
                // window. ROUNDTABLE_SETUP=seats|paper|table shows setup at once, and
                // ROUNDTABLE_SPLASH=1 the splash, regardless (layout checks).
                let env = ProcessInfo.processInfo.environment
                let forced = env["ROUNDTABLE_SETUP"] ?? ""
                let splash = (Prefs.setupNeeded && forced.isEmpty) || !(env["ROUNDTABLE_SPLASH"] ?? "").isEmpty
                if !ProjectWindow.setupOffered && path == nil && (Prefs.setupNeeded || !forced.isEmpty || splash) {
                    ProjectWindow.setupOffered = true
                    let m = SetupModel(project: nil, graph: nil)
                    if let f = ProcessInfo.processInfo.environment["ROUNDTABLE_SETUP_FOLDER"] {
                        m.setFolder(URL(fileURLWithPath: f))
                    }
                    switch forced {
                    case "paper": m.step = .paper
                    case "table": m.step = .table
                    default: break
                    }
                    if splash {
                        // After the window is on screen, so the splash can center over it.
                        DispatchQueue.main.async {
                            let parent = NSApp.windows.first { $0.isVisible && $0.tabbingIdentifier == WindowConfigurator.tabGroup }
                            Splash.show(over: parent) { setup = m }
                        }
                    } else {
                        setup = m
                    }
                }
            }
            .onChange(of: setup == nil) { _, closed in ws.setupShown = !closed }
            .onChange(of: ws.setupRequest) { _, _ in
                guard setup == nil, !o.running else { NSSound.beep(); return }
                setup = SetupModel(project: o.repo, graph: o.repo != nil ? o.graph : nil)
            }
            // The window's value changed (opened in place, or restored): show that project.
            .onChange(of: path) { _, new in
                guard let new, new != o.repo?.path else { return }
                Task { await o.open(URL(fileURLWithPath: new)) }
            }
            // open() found the project already open in another window (for example two
            // windows restored on one folder): give it back and bring that window forward.
            .onChange(of: o.duplicateOf) { _, other in
                guard let other else { return }
                path = nil
                o.duplicateOf = nil
                if !autoOpened { o.banner = "\((other as NSString).lastPathComponent) is already open in another tab." }
                autoOpened = false
                openWindow(value: other)
            }
            .onDisappear { o.shutdown() }
    }

    /// Setup saved its choices: show the chosen paper with the new graph.
    private func finishSetup(_ url: URL?) {
        setup = nil
        // No folder: show the graph setup saved (or the project's own, which it left alone).
        guard let url else { o.graph = InteractionGraph.load(for: o.repo); return }
        if url.standardizedFileURL.path == o.repo?.standardizedFileURL.path {
            o.graph = InteractionGraph.load(for: url)
        } else {
            // Another window already shows the folder: give it the graph setup saved, or its
            // next edit would save its old graph over that one.
            if let other = Orchestrator.showing(url.path), other !== o, !other.windowClosed {
                other.graph = InteractionGraph.load(for: url)
            }
            ProjectWindow.route(url, from: o, path: $path, openWindow: openWindow)
        }
    }

    /// Where a project opens. If a window already shows it, that window comes forward (one
    /// project, one window: two windows on one folder would undo each other's edits). If its
    /// window was closed but its last turn is still finishing, it is not reopened yet. Otherwise
    /// an empty window opens it in place, and a window with a project opens it in a new tab.
    @MainActor static func route(_ url: URL, from o: Orchestrator?, path: Binding<String?>, openWindow: OpenWindowAction) {
        if let other = Orchestrator.showing(url.path) {
            if other === o { return }   // already this window's project
            if !other.windowClosed, let p = other.repo?.path {
                openWindow(value: p)    // brings that window forward
                return
            }
            if other.running {
                o?.banner = "\(url.lastPathComponent) is still finishing its last turn. Open it again in a moment."
                return
            }
            // A closed window's orchestrator that is no longer running: open normally.
        }
        if o?.repo == nil {
            path.wrappedValue = url.path
        } else {
            WindowConfigurator.joinNextAsTab = true
            openWindow(value: url.path)
        }
    }
}

/// Puts project windows opened from the app in the front window's tab group, and marks a
/// running project's tab with a dot. Windows macOS restores keep the arrangement they had.
struct WindowConfigurator: NSViewRepresentable {
    var running: Bool
    /// Called with the window once it exists (to register it as a menu-command target).
    var onWindow: (NSWindow) -> Void = { _ in }
    /// Kept from before the app was renamed, so the tab group stays the same.
    static let tabGroup = "RoundtableProjects"
    /// Set just before the app opens a project window; the next new window joins a tab group.
    static var joinNextAsTab = false

    final class Coordinator { var placed = false }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let c = context.coordinator
        DispatchQueue.main.async { configure(v.window, c) }
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        let c = context.coordinator
        DispatchQueue.main.async { configure(v.window, c) }
    }

    private func configure(_ w: NSWindow?, _ c: Coordinator) {
        guard let w else { return }
        if !c.placed {
            c.placed = true
            onWindow(w)
            w.tabbingIdentifier = Self.tabGroup
            w.tabbingMode = .preferred
            if Self.joinNextAsTab {
                Self.joinNextAsTab = false
                // The window is already on screen, so AppKit's own tabbing has passed: join the
                // window the user was looking at.
                let ok: (NSWindow) -> Bool = { $0 !== w && ($0.isVisible || $0.isMiniaturized) && $0.tabbingIdentifier == Self.tabGroup }
                let host = [NSApp.mainWindow, NSApp.keyWindow].compactMap { $0 }.first(where: ok)
                    ?? NSApp.orderedWindows.first(where: ok)
                if let host, !(host.tabbedWindows ?? []).contains(w) {
                    host.addTabbedWindow(w, ordered: .above)
                    w.makeKeyAndOrderFront(nil)
                }
            }
        }
        if running {
            if w.tab.accessoryView == nil {
                let dot = NSImageView(image: NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Running") ?? NSImage())
                dot.symbolConfiguration = .init(pointSize: 7, weight: .regular)
                dot.contentTintColor = .systemGreen
                w.tab.accessoryView = dot
            }
        } else if w.tab.accessoryView != nil {
            w.tab.accessoryView = nil
        }
    }
}

/// The window: interaction graph | discussion | message composer.
struct ContentView: View {
    @EnvironmentObject var o: Orchestrator
    @EnvironmentObject var ws: WindowState
    @EnvironmentObject var appearance: AppAppearance
    @AppStorage("showGraph") private var showGraph = true

    var body: some View {
        ThreeColumnSplit(
            showLeft: showGraph,
            left: GraphColumn().environmentObject(o).environmentObject(ws),
            center: TranscriptColumn().environmentObject(o).environmentObject(ws),
            right: ComposerColumn().environmentObject(o).environmentObject(ws))
        .frame(minWidth: showGraph ? 1064 : 704, minHeight: 640)
        .tint(Theme.accent)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { withAnimation { showGraph.toggle() } } label: {
                    Label("Graph", systemImage: "sidebar.left")
                }
                .help(showGraph ? "Hide the interaction graph" : "Show the interaction graph")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                // Click toggles light and dark; the menu also offers Match System.
                Menu {
                    Picker("Appearance", selection: $appearance.choice) {
                        ForEach(AppearanceChoice.allCases) { a in Text(a.label).tag(a) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Label("Appearance", systemImage: appearance.choice.symbol)
                } primaryAction: {
                    appearance.toggle()
                }
                .help("Switch between light and dark mode. Hold or use the arrow to match the system again.")
                Button { o.chooseProject() } label: { Label("Open", systemImage: "folder") }
                    .help("Open another paper")
                Button { Task { await o.pull() } } label: { Label("Pull", systemImage: "arrow.down.circle") }
                    .help("git pull --rebase from Overleaf")
                    .disabled(!o.isGitRepo || o.running)
                Button { o.syncAndPush() } label: { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
                    .help("Commit DISCUSSION.md, pull --rebase, then push after you confirm")
                    .disabled(!o.isGitRepo || o.running)
            }
        }
        .navigationTitle(o.repo?.lastPathComponent ?? "Confab")
        .navigationSubtitle(o.branch.isEmpty ? "" : "on \(o.branch)")
    }
}
