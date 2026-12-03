import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject var o: Orchestrator

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        } detail: {
            if o.repo == nil {
                VStack(spacing: 14) {
                    Image(systemName: "person.3.sequence").font(.system(size: 44)).foregroundStyle(.secondary)
                    Text("Open the folder of a paper (a git clone of your Overleaf project).")
                        .foregroundStyle(.secondary)
                    Button("Open Paper…") { o.chooseProject() }.keyboardShortcut("o")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ChatView()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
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

struct Sidebar: View {
    @EnvironmentObject var o: Orchestrator
    @AppStorage("enabled.claude") var claudeOn = true
    @AppStorage("enabled.gemini") var geminiOn = true
    @AppStorage("enabled.mistral") var mistralOn = true
    @AppStorage("enabled.local") var localOn = false
    @AppStorage("conversationMode") var convMode = "round"
    @AppStorage("leadAgent") var leadRaw = "claude"

    var body: some View {
        List {
            if convMode == "lead" {
                Section("Lead") {
                    Picker("Lead", selection: $leadRaw) {
                        ForEach(Speaker.agents, id: \.self) { s in Text(s.agentName).tag(s.rawValue) }
                    }
                    .labelsHidden()
                    Text("The lead briefs the others, who work in parallel and do not see each other.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Participants") {
                row(.claude, $claudeOn)
                row(.gemini, $geminiOn)
                row(.mistral, $mistralOn)
                row(.local, $localOn)
            }
            if o.repo != nil {
                Section("Paper") {
                    if o.texCandidates.isEmpty {
                        Text("No .tex file with \\documentclass").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Picker("Main file", selection: Binding(get: { o.mainTex }, set: { o.setMainTex($0) })) {
                            ForEach(o.texCandidates, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                    }
                    Button("Show DISCUSSION.md") { o.revealDiscussion() }
                        .buttonStyle(.link)
                }
            }
            if !o.queue.isEmpty {
                Section("Up next") {
                    ForEach(o.queue, id: \.self) { s in
                        Text(s.agentName).foregroundStyle(s.color)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private func row(_ s: Speaker, _ on: Binding<Bool>) -> some View {
        HStack(alignment: .top) {
            Circle().fill(s.color).frame(width: 9, height: 9).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.agentName).fontWeight(.medium)
                Text(o.status[s] ?? (on.wrappedValue ? (convMode == "lead" ? (s.rawValue == leadRaw ? "lead" : "worker") : "idle") : "off"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Toggle("", isOn: on).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
    }
}

struct ChatView: View {
    @EnvironmentObject var o: Orchestrator

    var body: some View {
        VStack(spacing: 0) {
            if let b = o.banner {
                HStack {
                    Text(b).font(.callout).lineLimit(2)
                    Spacer()
                    Button { o.banner = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                .padding(8)
                .background(.yellow.opacity(0.15))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if o.messages.isEmpty {
                            Text("No discussion yet. Ask a question below; @Claude, @Gemini or @Mistral address one model, and no mention addresses everyone.")
                                .foregroundStyle(.secondary).padding(.top, 30)
                        }
                        let current = currentIDs
                        ForEach(o.messages) { m in
                            DimmableRow(isCurrent: current.contains(m.id)) { MessageRow(message: m) }.id(m.id)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(16)
                }
                .onChange(of: o.messages.count) { _, _ in withAnimation { proxy.scrollTo("bottom") } }
                .onChange(of: o.messages.last?.text) { _, _ in proxy.scrollTo("bottom") }
                .onAppear { proxy.scrollTo("bottom") }
            }
            Divider()
            Composer()
        }
    }
}

extension ChatView {
    /// Messages shown at full opacity: the newest one and any still streaming
    /// (Lead-mode workers stream side by side). Everything earlier is dimmed.
    var currentIDs: Set<ChatMessage.ID> {
        var ids = Set(o.messages.filter(\.isStreaming).map(\.id))
        if let last = o.messages.last { ids.insert(last.id) }
        return ids
    }
}

/// Dims earlier messages; hovering one brings it back to full opacity for reading.
struct DimmableRow<Content: View>: View {
    let isCurrent: Bool
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        content
            .opacity(isCurrent || hovering ? 1 : 0.4)
            .animation(.easeInOut(duration: 0.25), value: isCurrent || hovering)
            .onHover { hovering = $0 }
    }
}

struct MessageRow: View {
    @EnvironmentObject var o: Orchestrator
    let message: ChatMessage

    var body: some View {
        if message.speaker == .system {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: message.isError ? "exclamationmark.triangle" : "gearshape")
                    .foregroundStyle(message.isError ? .orange : .secondary)
                Text(message.text.hasPrefix("⚠️ ") ? String(message.text.dropFirst(3)) : message.text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                if let sha = message.commitSHA {
                    Button("Revert \(sha)") { o.revert(sha) }
                        .controlSize(.small).disabled(o.running)
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.07)))
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle().fill(message.speaker.color).frame(width: 8, height: 8)
                    Text(message.name).fontWeight(.semibold).foregroundStyle(message.speaker.color)
                    if message.mode == .edit {
                        Text("EDIT").font(.caption2.bold()).padding(.horizontal, 4)
                            .background(Capsule().fill(Color.orange.opacity(0.2)))
                    }
                    Text(message.date, style: .time).font(.caption).foregroundStyle(.tertiary)
                    if message.isStreaming { ProgressView().controlSize(.mini) }
                }
                if message.text.isEmpty && message.isStreaming {
                    Text(message.activity.map { "… \($0)" } ?? "…").foregroundStyle(.secondary).italic()
                } else {
                    Text(markdown(message.text))
                        .textSelection(.enabled)
                        .foregroundStyle(message.isError ? Color.orange : Color.primary)
                    if message.isStreaming, let a = message.activity {
                        Text("… \(a)").font(.caption).foregroundStyle(.secondary).italic()
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8)
                .fill(message.speaker.color.opacity(message.speaker == .human ? 0.10 : 0.06)))
        }
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}

struct Composer: View {
    @EnvironmentObject var o: Orchestrator
    @State private var draft = ""
    @AppStorage("composerMode") private var modeRaw = TurnMode.discuss.rawValue
    @AppStorage("followUps") private var followUps = 3
    @AppStorage("conversationMode") private var convMode = "round"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(["@Claude", "@Gemini", "@Mistral", "@Qwen", "@all"], id: \.self) { tag in
                    Button(tag) { draft += (draft.isEmpty || draft.hasSuffix(" ") ? "" : " ") + tag + " " }
                        .buttonStyle(.bordered).controlSize(.small)
                }
                Spacer()
                Picker("", selection: $convMode) {
                    Text("Round").tag("round")
                    Text("Lead").tag("lead")
                }
                .pickerStyle(.segmented).frame(width: 120).labelsHidden()
                .help("Round: everyone replies in turn and can @mention each other. Lead: one model briefs the others, who work in parallel without seeing each other.")
                Stepper(convMode == "lead" ? "Rounds: \(max(1, followUps))" : "Follow-ups: \(followUps)", value: $followUps, in: 0...8)
                    .controlSize(.small)
                    .help(convMode == "lead" ? "How many rounds of briefs the lead may send" : "How many extra turns the models may trigger by @mentioning each other")
                Picker("", selection: $modeRaw) {
                    ForEach(TurnMode.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.segmented).frame(width: 150).labelsHidden()
                .help("Discuss: models read only. Edit: models may edit .tex/.bib; the app compiles and commits.")
            }
            HStack(alignment: .bottom, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $draft)
                        .font(.body)
                        .frame(minHeight: 54, maxHeight: 140)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .background(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                    if draft.isEmpty {
                        Text("Message the group… (⌘↩ to send)")
                            .foregroundStyle(.tertiary).padding(.horizontal, 9).padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
                VStack(spacing: 6) {
                    if o.running {
                        Button(role: .destructive) { o.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                            .keyboardShortcut(".", modifiers: .command)
                    } else {
                        Button {
                            o.send(draft, mode: TurnMode(rawValue: modeRaw) ?? .discuss)
                            draft = ""
                        } label: { Label("Send", systemImage: "paperplane.fill") }
                            .keyboardShortcut(.return, modifiers: .command)
                            .buttonStyle(.borderedProminent)
                            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Continue") { o.continueDiscussion() }
                            .help("Let the models keep talking without a new message from you")
                            .disabled(o.messages.isEmpty)
                    }
                }
                .frame(width: 96)
            }
            if TurnMode(rawValue: modeRaw) == .edit {
                Text("Edit mode: addressed models may edit .tex and .bib files. Each edit turn is compiled and committed under the model's name.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(12)
    }
}

private func ctxRow(_ name: String, _ v: Binding<Int>) -> some View {
    Picker(name, selection: v) {
        ForEach([128_000, 200_000, 256_000, 512_000, 1_000_000, 2_000_000], id: \.self) { n in
            Text(n >= 1_000_000 ? "\(n / 1_000_000)M" : "\(n / 1000)K").tag(n)
        }
    }
}

struct SettingsView: View {
    @AppStorage("humanName") var humanName = ""
    @AppStorage("model.claude") var claudeModel = ""
    @AppStorage("model.gemini") var geminiModel = ""
    @AppStorage("gemini.backend") var geminiBackend = "cli"

    @AppStorage("extraArgs.claude") var claudeArgs = ""
    @AppStorage("extraArgs.gemini") var geminiArgs = ""
    @AppStorage("extraArgs.mistral") var mistralArgs = ""
    @AppStorage("groundRules") var groundRules = ""
    @AppStorage("effort.claude") var claudeEffort = "max"
    @AppStorage("local.thinking") var localThinking = true
    @AppStorage("context.claude") var ctxClaude = 1_000_000
    @AppStorage("context.gemini") var ctxGemini = 1_000_000
    @AppStorage("context.mistral") var ctxMistral = 1_000_000
    @AppStorage("context.local") var ctxLocal = 256_000
    @AppStorage("local.url") var localURL = ""
    @AppStorage("local.model") var localModel = ""
    @State private var localKey = Keychain.get(account: "local-api-key") ?? ""
    @State private var savedLocalKey = false
    @State private var fetchedModels: [String] = []
    @State private var fetchError: String?
    @State private var mistralKey = Keychain.get(account: "mistral-api-key") ?? ""
    @State private var savedKey = false

    var body: some View {
        TabView {
            Form {
                TextField("Your name", text: $humanName, prompt: Text(Prefs.defaultHumanName))
                Section("Claude (Claude Code CLI, your Anthropic subscription)") {
                    TextField("Model", text: $claudeModel, prompt: Text("default (e.g. opus, sonnet)"))
                    Picker("Effort", selection: $claudeEffort) {
                        ForEach(["low", "medium", "high", "xhigh", "max"], id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Extra arguments", text: $claudeArgs)
                }
                Section("Gemini") {
                    Picker("Connect through", selection: $geminiBackend) {
                        Text("Antigravity app (experimental)").tag("antigravity")
                        Text("Gemini CLI").tag("cli")
                    }
                    if geminiBackend == "cli" {
                        TextField("Model", text: $geminiModel, prompt: Text("default (e.g. gemini-2.5-pro)"))
                    } else {
                        Picker("Model", selection: Binding(
                            get: { AntigravityAgent.aliases.contains(geminiModel) ? geminiModel : "pro" },
                            set: { geminiModel = $0 })) {
                            Text("Gemini 4 Carbon (Medium)").tag("pro")
                            Text("Gemini 4 Hydrogen (Medium)").tag("flash")
                        }
                        Text("Antigravity's agentapi accepts only these two choices; other models and thinking levels (such as Carbon High) are ignored and fall back to Hydrogen.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if geminiBackend != "cli" {
                        Text("Experimental: this uses Antigravity's undocumented local interface, which an Antigravity update can break. Antigravity must be open and signed in. Each Gemini turn starts a conversation in Antigravity titled \"Roundtable · <paper>\". The paper's .tex source is included in the prompt; in Edit mode Gemini returns search/replace blocks that Roundtable applies.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TextField("Extra arguments", text: $geminiArgs)
                }
                Section("Mistral (Mistral Vibe CLI)") {
                    Text("Vibe uses its own login, and the model, thinking level and compaction threshold in ~/.vibe/config.toml (active_model). An API key stored here is passed to Vibe as MISTRAL_API_KEY.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        SecureField("Mistral API key (optional)", text: $mistralKey)
                        Button(savedKey ? "Saved" : "Save to Keychain") {
                            Keychain.set(mistralKey, account: "mistral-api-key"); savedKey = true
                        }
                    }
                    TextField("Extra arguments", text: $mistralArgs)
                }
                Section("Qwen (local model, OpenAI-compatible server)") {
                    TextField("Server URL", text: $localURL, prompt: Text("http://mac-studio.local:11434/v1"))
                    HStack {
                        TextField("Model", text: $localModel, prompt: Text("model id (use Fetch models)"))
                        Menu(fetchedModels.isEmpty ? "Fetch models" : "Choose") {
                            ForEach(fetchedModels, id: \.self) { m in Button(m) { localModel = m } }
                        } primaryAction: {
                            Task {
                                let r = await LocalAgent.listModels()
                                fetchedModels = r.ids
                                fetchError = r.error
                                if r.ids.count == 1 { localModel = r.ids[0] }
                            }
                        }
                        .fixedSize()
                    }
                    if let fetchError { Text(fetchError).font(.caption).foregroundStyle(.orange) }
                    Toggle("Ask for thinking (enable_thinking)", isOn: $localThinking)
                    HStack {
                        SecureField("API key (only if the server needs one)", text: $localKey)
                        Button(savedLocalKey ? "Saved" : "Save to Keychain") {
                            Keychain.set(localKey, account: "local-api-key"); savedLocalKey = true
                        }
                    }
                    Text("Works with Ollama, LM Studio, llama.cpp server, mlx_lm.server or vLLM. The app gives Qwen its own read, search and (in Edit mode) exact-match edit tools. Turn Qwen on in the sidebar.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Context windows (tokens)") {
                    ctxRow("Claude", $ctxClaude)
                    ctxRow("Gemini", $ctxGemini)
                    ctxRow("Mistral", $ctxMistral)
                    ctxRow("Qwen", $ctxLocal)
                    Text("Each turn sends up to 60% of the window (at about 3 characters per token) as conversation history, plus the paper for Gemini; the rest is left for files the model reads, its thinking and its reply.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Participants", systemImage: "person.3") }

            VStack(alignment: .leading) {
                Text("Ground rules sent to every model on every turn.").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: Binding(get: { groundRules.isEmpty ? Prefs.defaultGroundRules : groundRules },
                                         set: { groundRules = $0 }))
                    .font(.system(.body, design: .monospaced))
                Button("Restore default") { groundRules = "" }
            }
            .padding()
            .tabItem { Label("Ground rules", systemImage: "list.bullet.rectangle") }
        }
        .frame(width: 600, height: 680)
    }
}

