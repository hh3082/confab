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

    init(path: Binding<String?>) {
        _path = path
        _o = StateObject(wrappedValue: Orchestrator(project: path.wrappedValue))
    }

    var body: some View {
        ContentView()
            .environmentObject(o)
            .environmentObject(ws)
            .focusedSceneObject(o)
            .focusedSceneObject(ws)
            .background(WindowConfigurator(running: o.running))
            .onAppear {
                o.requestOpen = { url in open(url) }
                if !ProjectWindow.launched {
                    ProjectWindow.launched = true
                    if path == nil, let last = Prefs.lastProject, FileManager.default.fileExists(atPath: last) {
                        path = last
                    }
                }
            }
            // The window's value changed (opened in place, or restored): show that project.
            .onChange(of: path) { _, new in
                guard let new, new != o.repo?.path else { return }
                Task { await o.open(URL(fileURLWithPath: new)) }
            }
            .onDisappear { o.shutdown() }
    }

    /// An empty window opens the project in place; otherwise it opens in a new tab (or brings
    /// forward the window that already shows it).
    private func open(_ url: URL) {
        if o.repo == nil && path == nil { path = url.path } else { openWindow(value: url.path) }
    }
}

/// Puts the project windows in one tab group and marks a running project's tab with a dot.
struct WindowConfigurator: NSViewRepresentable {
    var running: Bool
    static let tabGroup = "RoundtableProjects"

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
            w.tabbingIdentifier = Self.tabGroup
            w.tabbingMode = .preferred
            // The window is already on screen by now, so AppKit's own tabbing has passed: join
            // the tab group of an existing project window explicitly.
            if let host = NSApp.windows.first(where: { $0 !== w && $0.isVisible && $0.tabbingIdentifier == Self.tabGroup }),
               !(host.tabbedWindows ?? []).contains(w) {
                host.addTabbedWindow(w, ordered: .above)
                w.makeKeyAndOrderFront(nil)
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
        .navigationTitle(o.repo?.lastPathComponent ?? "Roundtable")
        .navigationSubtitle(o.branch.isEmpty ? "" : "on \(o.branch)")
    }
}
