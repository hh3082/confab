import SwiftUI
import AppKit

/// Stub: the composer column (replaced by the redesign).
struct ComposerColumn: View {
    @EnvironmentObject var o: Orchestrator
    @EnvironmentObject var ws: WindowState
    @AppStorage("composerMode") private var modeRaw = TurnMode.discuss.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(mentionTags, id: \.self) { tag in
                    Button(tag) { ws.draft += (ws.draft.isEmpty || ws.draft.hasSuffix(" ") ? "" : " ") + tag + " " }
                        .buttonStyle(.bordered).controlSize(.small)
                }
                Spacer()
                Picker("", selection: $modeRaw) {
                    Label("Discuss", systemImage: "bubble.left.and.bubble.right").tag(TurnMode.discuss.rawValue)
                    Label("Edit", systemImage: "pencil").tag(TurnMode.edit.rawValue)
                }
                .pickerStyle(.segmented).frame(width: 170).labelsHidden()
                .help("Discuss: models read only. Edit: the block marked May edit files edits .tex/.bib; the app compiles and commits.")
            }
            HStack(alignment: .bottom, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $ws.draft)
                        .font(.body)
                        .frame(height: 76)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .textBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.25)))
                    if ws.draft.isEmpty {
                        Text("Message the group… (⌘↩ to send)")
                            .foregroundStyle(.tertiary).padding(.horizontal, 11).padding(.vertical, 10)
                            .allowsHitTesting(false)
                    }
                }
                VStack(spacing: 6) {
                    if o.running {
                        Button(role: .destructive) { o.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                            .keyboardShortcut(".", modifiers: .command)
                    } else {
                        Button {
                            o.send(ws.draft, mode: TurnMode(rawValue: modeRaw) ?? .discuss)
                            ws.draft = ""
                        } label: { Label("Send", systemImage: "paperplane.fill") }
                            .keyboardShortcut(.return, modifiers: .command)
                            .buttonStyle(.borderedProminent)
                            .disabled(ws.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Continue") { o.continueDiscussion() }
                            .help("Let the models keep talking without a new message from you")
                            .disabled(o.messages.isEmpty)
                    }
                }
                .frame(width: 96)
            }
            if TurnMode(rawValue: modeRaw) == .edit {
                Text(o.graph.editor.map { "Edit mode: \($0.agentName) may edit .tex and .bib files; the others read. Each edit turn is compiled and committed under the model's name." } ?? "Edit mode: no model may edit files. Select a block in the graph and tick May edit files.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// Quick @mentions for the models that get the human's messages.
    private var mentionTags: [String] {
        let kids = o.graph.youChildren
        return kids.map { "@" + $0.agentName } + (kids.count > 1 ? ["@all"] : [])
    }
}

