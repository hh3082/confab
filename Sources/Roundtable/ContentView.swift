import SwiftUI
import AppKit

/// The window: interaction graph | discussion | message composer.
struct ContentView: View {
    @EnvironmentObject var o: Orchestrator
    @EnvironmentObject var ws: WindowState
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
                    Picker("Appearance", selection: $ws.appearance) {
                        ForEach(AppearanceChoice.allCases) { a in Text(a.label).tag(a) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Label("Appearance", systemImage: ws.appearance.symbol)
                } primaryAction: {
                    ws.toggleAppearance()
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
