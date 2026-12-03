import SwiftUI
import AppKit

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
    @AppStorage("messageFont") var messageFont = "serif"
    @AppStorage("dimEarlier") var dimEarlier = true
    @State private var localKey = ""
    @State private var savedLocalKey = false
    @State private var fetchedModels: [String] = []
    @State private var fetchError: String?
    @State private var mistralKey = ""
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
                    if let fetchError { Text(fetchError).font(.caption).foregroundStyle(Theme.danger) }
                    Toggle("Ask for thinking (enable_thinking)", isOn: $localThinking)
                    HStack {
                        SecureField("API key (only if the server needs one)", text: $localKey)
                        Button(savedLocalKey ? "Saved" : "Save to Keychain") {
                            Keychain.set(localKey, account: "local-api-key"); savedLocalKey = true
                        }
                    }
                    Text("Works with Ollama, LM Studio, llama.cpp server, mlx_lm.server or vLLM. The app gives Qwen its own read, search and (in Edit mode) exact-match edit tools. Add Qwen to the interaction graph to use it.")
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

            Form {
                // "serif" = New York (default), "sans" = SF Pro; read by MessageBody.
                // LabeledContent keeps the row full width, so the control sits at the trailing
                // edge like the toggle below; the picker keeps its own label for VoiceOver.
                LabeledContent("Message text") {
                    Picker("Message text", selection: $messageFont) {
                        Text("New York").tag("serif")
                        Text("SF Pro").tag("sans")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                Toggle("Dim earlier messages", isOn: $dimEarlier)
            }
            .formStyle(.grouped)
            .tabItem { Label("Reading", systemImage: "textformat") }
        }
        .frame(width: 600, height: 680)
        // Read stored keys only when Settings opens: reading them at launch can block on a
        // Keychain prompt (for example in an unsigned build).
        .onAppear {
            localKey = Keychain.get(account: "local-api-key") ?? ""
            mistralKey = Keychain.get(account: "mistral-api-key") ?? ""
        }
    }
}

