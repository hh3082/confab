import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The setup assistant: three steps (Seats, Paper, Table) with the board on the left and the
/// choices on the right. A sheet over the window, on first launch and from
/// Confab > Setup Assistant… later.
struct SetupView: View {
    /// The sheet's size: inside the window's smallest size (1064 x 640 with its toolbar).
    static let size = CGSize(width: 920, height: 580)
    @ObservedObject var m: SetupModel
    /// Called with the folder to open (nil: none) after the choices are saved.
    var onDone: (URL?) -> Void
    /// Called when the user leaves without saving (only offered on a rerun).
    var onCancel: (() -> Void)?

    /// The board's width; its Seats and Paper layouts are drawn for a board this wide and the
    /// sheet's height less the footer (360 x 528).
    static let boardWidth: CGFloat = 360

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                SetupBoard(m: m)
                    .frame(width: Self.boardWidth)
                    .environment(\.colorScheme, .dark)
                ScrollView {
                    Group {
                        switch m.step {
                        case .seats: SeatsStep(m: m)
                        case .paper: PaperStep(m: m)
                        case .table: TableStep(m: m)
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 26)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Theme.paperBG)
            }
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .tint(Theme.accent)
        .task { await m.detectAll() }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let onCancel {
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.ink2)
                    .padding(.horizontal, 4)
            }
            if m.step != .table {
                Button("Finish Now") { onDone(m.finishNow()) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.ink2)
                    .padding(.horizontal, 4)
                    // A first run waits for detection, so Finish Now seats what is really ready.
                    .disabled(m.nameError != nil || (!m.rerun && !m.detected) || m.gitBusy)
                    .help(m.rerun ? "Saves the choices made so far and keeps everything else as it is."
                          : "Seats every model that is ready except GPT, uses the Round arrangement with the first model that may edit files as editor, and opens the window in Discuss. Every choice can be changed later.")
            }
            Spacer()
            Button("Back") { m.step = SetupModel.Step(rawValue: m.step.rawValue - 1) ?? .seats }
                .disabled(m.step == .seats)
                .controlSize(.large)
            if m.step == .table {
                Button(m.folder == nil || m.folderIsHome ? "Finish" : "Open the Discussion") { onDone(m.finish()) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(m.gitBusy || (!m.rerun && !m.detected))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(minWidth: 180)
            } else {
                Button("Continue") {
                    if m.step == .seats { m.rebuildGraphIfStale() }
                    m.step = SetupModel.Step(rawValue: m.step.rawValue + 1) ?? .table
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(minWidth: 160)
                .disabled(!m.canContinue)
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 52)
        .background(Theme.paperBand)
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }
}

// MARK: - Shared pieces

private struct StepTitle: View {
    var title: String
    var lead: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 21, weight: .semibold, design: .serif))
                .foregroundStyle(Theme.ink1)
            Text(lead)
                .font(.system(size: 13.5, design: .serif))
                .lineSpacing(3)
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Small: View {
    var text: String
    var color: Color = Theme.ink2
    init(_ text: String, color: Color = Theme.ink2) { self.text = text; self.color = color }
    var body: some View {
        Text(.init(text))
            .font(.system(size: 12))
            .lineSpacing(2)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A command on navy, with Copy and Run in Terminal.
private struct CommandLine: View {
    var command: String
    var runnable = true
    var body: some View {
        HStack(spacing: 8) {
            (Text("$ ").foregroundStyle(Theme.chalk2) + Text(command).foregroundStyle(Theme.chalk))
                .font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Copy") { SetupModel.copy(command) }
                .buttonStyle(ChalkButton())
            if runnable {
                Button("Run in Terminal") { SetupModel.runInTerminal(command, tag: "setup-command") }
                    .buttonStyle(ChalkButton())
            }
        }
        .padding(.vertical, 6)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.boardSurface))
    }
}

private struct ChalkButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.chalk)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.chalk.opacity(configuration.isPressed ? 0.22 : 0.12)))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.chalk.opacity(0.25), lineWidth: 1))
    }
}

/// A key pasted into a secure field and saved (Gemini, Mistral, OpenAI).
private struct KeyEntry: View {
    @ObservedObject var m: SetupModel
    var seat: Speaker
    var label: String
    @State private var open = false
    @State private var key = ""
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if open {
                HStack(spacing: 8) {
                    SecureField(label, text: $key)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { save() }
                    Button(saving ? "Saving…" : "Save") { save() }
                        .disabled(saving || key.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Cancel") { open = false; key = ""; error = nil }
                }
                if let error { Small(error, color: Theme.danger) }
            } else {
                Button("Use \(label)…") { open = true }
            }
        }
    }

    private func save() {
        saving = true
        Task {
            error = await m.saveKey(key, for: seat)
            saving = false
            if error == nil { key = ""; open = false }
        }
    }
}

// MARK: - Step 1: Seats

private struct SeatsStep: View {
    @ObservedObject var m: SetupModel
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepTitle(title: "Who takes part",
                      lead: "Confab reaches each model through the vendor’s own command-line tool, signed in with your own account. A local model is reached through its server instead.")
            Text("Your name")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.ink1)
                .padding(.top, 20)
            TextField("Your name", text: $m.name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .padding(.top, 6)
                .focused($nameFocused)
            if let e = m.nameError { Small(e, color: Theme.danger).padding(.top, 6) }
            Small("Your messages appear under this name in DISCUSSION.md, and the models use it to address you.")
                .padding(.top, 6)

            VStack(spacing: 0) {
                ForEach([Speaker.claude, .gemini, .mistral, .gpt], id: \.self) { s in
                    SeatRow(m: m, seat: s)
                }
                LocalRow(m: m)
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
            .padding(.top, 18)

            HStack(alignment: .top, spacing: 16) {
                Small("Claude Code and Codex report whether they are signed in, and saved Gemini and Mistral sign-ins are found on this Mac. A sign-in started here runs in Terminal with the vendor’s own command, and this window notices when it finishes.")
                Button("Check Again") { Task { await m.detectAll() } }
                    .fixedSize()
            }
            .padding(.top, 14)
        }
    }
}

/// A seat reached through a CLI: Claude, Gemini, Mistral or GPT.
private struct SeatRow: View {
    @ObservedObject var m: SetupModel
    var seat: Speaker

    private var info: SeatInfo { m.info[seat] ?? SeatInfo() }
    private var open: Bool { m.expanded.contains(seat) }
    private var tool: String {
        switch seat {
        case .claude: return "claude"
        case .gemini: return Prefs.geminiViaAntigravity ? "Antigravity" : "gemini"
        case .mistral: return "vibe"
        default: return "codex"
        }
    }
    private var signInLabel: String {
        switch seat {
        case .claude: return "Sign In with Claude…"
        case .gemini: return "Sign In with Google…"
        case .mistral: return "Sign In with Mistral…"
        default: return "Sign In with ChatGPT…"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(seat.agentName).font(.system(size: 13, weight: .semibold)).foregroundStyle(seat.ink)
                        if !info.version.isEmpty {
                            Text(tool == "Antigravity" ? tool : "\(tool) \(info.version)")
                                .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.ink2)
                        }
                        if seat == .gpt { Text("new").font(.system(size: 11)).foregroundStyle(Theme.ink2) }
                    }
                    Text(info.state == .checking ? "Checking…" : info.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                controls
                Button { toggleOpen() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(open ? 180 : 0))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ink2)
                .accessibilityLabel(open ? "Hide details" : "Show details")
            }
            if open { details }
        }
        .padding(.vertical, 10)
        .padding(.leading, 14)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(m.seated.contains(seat) ? seat.ink : .clear)
                .frame(width: 3)
                .padding(.vertical, 10)
        }
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }

    private func toggleOpen() {
        if open { m.expanded.remove(seat) } else { m.expanded.insert(seat) }
    }

    @ViewBuilder private var controls: some View {
        switch info.state {
        case .checking:
            ProgressView().controlSize(.small)
        case .ready:
            Toggle("Takes part", isOn: Binding(get: { m.seats.contains(seat) }, set: { _ in m.toggleSeat(seat) }))
                .toggleStyle(.checkbox)
                .font(.system(size: 12.5))
        case .signedOut:
            if seat == .gemini && Prefs.geminiViaAntigravity { EmptyView() }
            else { Button(signInLabel) { m.signIn(seat) } }
        case .terminal:
            Button("Check Again") { Task { await m.checkAgain(seat) } }
        case .missing:
            Button("Check Again") { Task { await m.detect(seat) } }
        }
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch seat {
            case .claude:
                Small("Claude Code signs in with your Claude subscription (Pro, Max, Team or Enterprise) or an Anthropic Console account. Sign In with Claude opens Terminal and runs `claude auth login`, which opens your browser. Return to this window when it reports success.", color: Theme.ink1)
                CommandLine(command: "claude auth login")
                Small("Confab runs Claude Code with Read, Grep, Glob and web tools in Discuss mode, adds Edit and Write in Edit mode, and never allows shell commands.")
            case .gemini where Prefs.geminiViaAntigravity:
                Small("Settings choose the Antigravity app for Gemini. Antigravity must be open and signed in; Confab reaches it through its local interface. To use the Gemini CLI instead, choose it in Settings.", color: Theme.ink1)
            case .gemini:
                Small("The Gemini CLI signs in from its own screen in Terminal. Sign In with Google opens Terminal and starts `gemini`. Choose 1. Sign in with Google and finish in your browser, then type `/quit` and return to this window. Confab then finds the saved sign-in.", color: Theme.ink1)
                CommandLine(command: "gemini")
                KeyEntry(m: m, seat: .gemini, label: "a Gemini API Key")
                Small("A key is stored in the Keychain and passed to the Gemini CLI as `GEMINI_API_KEY`. Google Workspace and Cloud accounts may need Vertex AI instead, the third choice on the same Terminal screen. The Antigravity app can be used instead of the Gemini CLI; choose it in Settings.")
            case .mistral:
                Small("Mistral Vibe signs in from its own setup screen in Terminal. Sign In with Mistral opens Terminal and runs `vibe --setup`. Choose Launch browser and sign in to Mistral AI Studio; Vibe then saves its key in your keychain. Return to this window when Vibe reports that setup is complete.", color: Theme.ink1)
                CommandLine(command: "vibe --setup")
                KeyEntry(m: m, seat: .mistral, label: "a Mistral API Key")
                Small("A key you paste here is stored in the Keychain and passed to Vibe as `MISTRAL_API_KEY`, which takes precedence over the key Vibe saved.")
            default:
                if let c = m.codexElsewhere {
                    Small("Your Codex settings send requests to the provider `\(c.provider)`" + (c.model.isEmpty ? "" : " (model `\(c.model)`)") + ". Confab runs GPT turns without those settings so that they reach OpenAI. Your settings are not changed.", color: Theme.ink1)
                }
                Small("Sign In with ChatGPT opens Terminal and runs `codex login`, which opens your browser. Return to this window when the browser reports that you are signed in. If the browser does not open, run `codex login --device-auth` instead.")
                CommandLine(command: "codex login")
                KeyEntry(m: m, seat: .gpt, label: "an OpenAI API Key")
                Small("With a ChatGPT sign-in, GPT turns count against your plan’s Codex limits. With an API key, they are billed to your OpenAI account. Codex stores the key with its own sign-in, and Confab keeps no copy.")
                Small("GPT takes part in discussion only. Confab runs each GPT turn read-only, so GPT reads the paper and replies but never edits files:")
                Text("$ codex exec --json --ignore-user-config -c model_provider=\"openai\" -C <paper> -s read-only -")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.chalk)
                    .textSelection(.enabled)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.boardSurface))
            }
        }
        .padding(.trailing, 4)
    }
}

/// The local model: any OpenAI-compatible server.
private struct LocalRow: View {
    @ObservedObject var m: SetupModel
    private var open: Bool { m.expanded.contains(.local) }

    private var status: String {
        switch m.localStage {
        case .none, .scanning: return "Looking for a server…"
        case .listed: return m.localReady ? "\(m.localHost) serves \(m.localModel)." : "Choose a name for this model."
        case .needsKey: return "\(m.localHost) answers, but asks for an API key."
        case .unreachable: return "No server answered at \(m.localHost)."
        case .empty: return "Enter the server address, which usually ends in /v1."
        case .notFound: return "No server answered at the usual local addresses (ports 11434, 1234, 8080 and 8000 on this Mac)."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(m.localReady ? m.localNameTrimmed : "Local model")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Speaker.local.ink)
                        Text(m.localReady ? m.localModel : "any OpenAI-compatible server")
                            .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.ink2)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Text(status).font(.system(size: 12)).foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if m.localStage == .scanning {
                    ProgressView().controlSize(.small)
                } else if m.localReady {
                    Toggle("Takes part", isOn: Binding(get: { m.seats.contains(.local) }, set: { _ in m.toggleSeat(.local) }))
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12.5))
                } else if !open {
                    Button("Set Up…") { m.expanded.insert(.local) }
                }
                Button { if open { m.expanded.remove(.local) } else { m.expanded.insert(.local) } } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(open ? 180 : 0))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ink2)
                .accessibilityLabel(open ? "Hide details" : "Show details")
            }
            if open { details }
        }
        .padding(.vertical, 10)
        .padding(.leading, 14)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(m.seated.contains(.local) ? Speaker.local.ink : .clear)
                .frame(width: 3)
                .padding(.vertical, 10)
        }
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            Small("Any server with an OpenAI-compatible API works, such as Ollama, LM Studio, llama.cpp, mlx_lm or vLLM, on this Mac or another machine. Confab gives the model its own tools to read and search the paper and, in Edit mode, to edit it, so the model needs to support tool calls.", color: Theme.ink1)
            label("Server address")
            HStack(spacing: 8) {
                TextField("http://localhost:11434/v1", text: $m.localURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .onSubmit { Task { await m.checkLocal() } }
                Button("Check") { Task { await m.checkLocal() } }
            }
            if m.localStage == .needsKey || !m.localKey.isEmpty {
                label("API key")
                HStack(spacing: 8) {
                    SecureField("Only if the server asks for one", text: $m.localKey)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await m.checkLocal() } }
                    Button("Check") { Task { await m.checkLocal() } }
                }
                Small("Stored in the Keychain and sent only to this address.")
            }
            if m.localStage == .listed {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        label("Model")
                        Picker("Model", selection: Binding(get: { m.localModel }, set: { m.pickLocalModel($0) })) {
                            ForEach(m.localModels, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 6) {
                        label("Name in the discussion")
                        TextField("Name", text: $m.localName)
                            .textFieldStyle(.roundedBorder)
                    }
                    .frame(width: 160)
                }
                if let e = m.localNameError { Small(e, color: Theme.danger) }
                Small("The other models and DISCUSSION.md call this model \(m.localNameTrimmed.isEmpty ? "by its name" : m.localNameTrimmed), and you address it as @\(m.localNameTrimmed.isEmpty ? "Name" : m.localNameTrimmed). Entries keep the name they were written under, so choose the name before the first round.")
            }
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink1)
    }
}

// MARK: - Step 2: Paper

private struct PaperStep: View {
    @ObservedObject var m: SetupModel
    @State private var dropTargeted = false
    @State private var overleafOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepTitle(title: "Which paper",
                      lead: "Choose the folder that holds the paper. An Overleaf project works once it is cloned with git.")
            if let folder = m.folder {
                HStack(spacing: 10) {
                    Image(systemName: "folder").foregroundStyle(Theme.ink2)
                    Text((folder.path as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(Theme.ink1)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Change") { m.chooseFolder() }
                        .buttonStyle(.link)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.paperSurface))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.fieldBorder, lineWidth: 1))
                .padding(.top, 18)

                VStack(alignment: .leading, spacing: 10) {
                    if m.checkingFolder && m.facts.isEmpty {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Small("Looking at the folder…") }
                    }
                    ForEach(m.facts) { f in fact(f) }
                }
                .padding(.top, 14)
            } else {
                dropZone.padding(.top, 20)
                DisclosureGroup("The paper is on Overleaf and not yet on this Mac", isExpanded: $overleafOpen) {
                    VStack(alignment: .leading, spacing: 8) {
                        Small("Paste the project’s git URL from Overleaf (Menu, then Git). Confab shows the command that clones it into your Documents folder. Overleaf asks for a git authentication token in Terminal, and Confab never sees it.")
                        TextField("https://git.overleaf.com/…", text: $m.overleafURL)
                            .textFieldStyle(.roundedBorder)
                        if let cmd = m.overleafClone {
                            CommandLine(command: cmd)
                            Small("When the clone finishes, choose its folder above.")
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.system(size: 12.5))
                .padding(.top, 14)
                Button("Open a Paper Later") { m.step = .table }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.ink2)
                    .padding(.top, 16)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("This Mac").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink2)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    glyph(m.texInstalled ? .ok : .warn)
                    Small(m.texInstalled
                          ? "pdflatex and latexmk are installed, so documents compile after edits and mathematics in the discussion is typeset."
                          : "pdflatex and latexmk are not installed, so documents are not compiled after edits and mathematics in the discussion stays as LaTeX source. MacTeX (tug.org/mactex) installs both.",
                          color: Theme.ink1)
                }
            }
            .padding(.top, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5).offset(y: -0) }
            .padding(.top, 18)
        }
    }

    private var dropZone: some View {
        VStack(spacing: 10) {
            Text("Drop a folder here").font(.system(size: 13)).foregroundStyle(Theme.ink2)
            Button("Choose Folder…") { m.chooseFolder() }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 120)
        .background(RoundedRectangle(cornerRadius: 10).fill(dropTargeted ? Theme.noteBG : .clear))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.ink3.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return }
                DispatchQueue.main.async { m.setFolder(url) }
            }
            return true
        }
    }

    private func glyph(_ k: PaperFact.Kind) -> some View {
        Text(k == .ok ? "✓" : k == .info ? "i" : "!")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(k == .warn ? Theme.danger : Theme.ink2)
            .frame(width: 16)
    }

    private func fact(_ f: PaperFact) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            glyph(f.kind)
            VStack(alignment: .leading, spacing: 8) {
                Text(f.text)
                    .font(.system(size: 12.5))
                    .lineSpacing(2)
                    .foregroundStyle(Theme.ink1)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let a = f.action {
                    HStack(spacing: 8) {
                        Button(f.actionLabel) { m.perform(a) }
                            .disabled(m.gitBusy)
                        if m.gitBusy && a == .makeRepository { ProgressView().controlSize(.small) }
                    }
                }
            }
        }
    }
}

// MARK: - Step 3: Table

private struct TableStep: View {
    @ObservedObject var m: SetupModel

    /// The models on the board (on a rerun, a graph's model that is not ready now stays).
    private var editors: [Speaker] { m.graphModels.filter(\.canEdit) }

    private var presetText: String {
        let first = m.graphModels.first.map(m.label) ?? "The first model"
        switch m.arrangement {
        case .round: return "Everyone replies in turn, and each model sees the replies before its own."
        case .lead: return "\(m.graph.youChildren.first.map(m.label) ?? first) receives your message and may brief the others, who reply to it."
        case .review: return "Two models both receive your message and share a conversation; the first may also brief the others."
        case nil: return "A graph of your own. Choose an arrangement to start again from one."
        }
    }

    private func capability(_ e: Speaker) -> String {
        switch e {
        case .claude: return "Claude may change files but cannot run shell commands."
        case .gemini where Prefs.geminiViaAntigravity: return "Gemini returns search-and-replace blocks, and Confab applies them."
        case .gemini: return "The Gemini CLI applies its file edits without asking. Confab does not approve shell commands."
        case .mistral: return "Mistral may read, edit and write files. Its shell tool is not enabled."
        case .local: return "\(m.label(e)) uses Confab’s own read, search and exact-match edit tools."
        default: return ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepTitle(title: "How the models talk",
                      lead: "An arrow from one block to another means that the first model briefs the second and receives its reply. Arrows in both directions make a shared conversation, in which an @mention gives the other model a turn.")
            if m.graphModels.isEmpty {
                Small("No model is seated yet. Go back to Seats to sign in or choose at least one model; you can also finish now and add models later in Settings and the graph.", color: Theme.danger)
                    .padding(.top, 16)
            } else {
                Picker("Arrangement", selection: Binding(get: { m.arrangement }, set: { if let a = $0 { m.setArrangement(a) } })) {
                    ForEach(SetupModel.Arrangement.allCases, id: \.self) { a in
                        Text(a.label).tag(Optional(a))
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .padding(.top, 16)
                Text(presetText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink1)
                    .padding(.top, 8)

                HStack(spacing: 14) {
                    Text("May edit files").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.ink1)
                    Picker("May edit files", selection: Binding(get: { m.graph.editor }, set: { m.setEditor($0) })) {
                        ForEach(editors, id: \.self) { Text(m.label($0)).tag(Optional($0)) }
                        Text("No model").tag(Speaker?.none)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .padding(.top, 14)

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "pencil").font(.system(size: 12)).foregroundStyle(Theme.ink2).padding(.top, 1)
                    VStack(alignment: .leading, spacing: 4) {
                        if let e = m.graph.editor {
                            Small("In Discuss mode the models read and reply, and no file changes. In Edit mode, \(m.label(e)) changes files in this folder, and each edit turn is compiled and committed under its name so that you can revert it. \(capability(e)) Every window opens in Discuss; Edit is the switch above the message field.", color: Theme.ink1)
                        } else {
                            Small("No model may edit files, so Edit mode works as Discuss until you choose one.", color: Theme.ink1)
                        }
                        if m.graphModels.contains(.gpt) {
                            Small("GPT takes part in discussion only; it reads the paper but never edits files.")
                        }
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.noteBG))
                .overlay(alignment: .leading) { Rectangle().fill(Theme.accent).frame(width: 2) }
                .padding(.top, 10)

                Text("What happens to a message")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.ink1)
                    .padding(.top, 16)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(m.displayGraph.plan(rounds: m.rounds <= 0 ? nil : m.rounds).enumerated()), id: \.offset) { i, line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(i + 1)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Theme.ink3)
                                .frame(width: 16, alignment: .trailing)
                            Text(line)
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.ink1)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 8)
                HStack(spacing: 8) {
                    Text("Rounds per loop").font(.system(size: 12.5)).foregroundStyle(Theme.ink1)
                    Picker("Rounds per loop", selection: $m.rounds) {
                        ForEach([1, 2, 3, 4, 5, 8], id: \.self) { Text("\($0)").tag($0) }
                        Text("No limit").tag(0)
                    }
                    .labelsHidden()
                    .fixedSize()
                    if m.rounds <= 0 {
                        Text("A message still stops after 60 turns.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.ink2)
                    }
                }
                .padding(.top, 10)
            }
            Small("Round summaries are written on this Mac by Apple’s on-device model, and nothing is sent elsewhere. Everything chosen here can be changed later in Settings and in the graph.")
                .padding(.top, 16)
        }
    }
}

// MARK: - The board (left)

struct SetupBoard: View {
    @ObservedObject var m: SetupModel
    @State private var selNode: Speaker?
    @State private var selEdge: InteractionGraph.Edge?
    @State private var hint: String?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Theme.boardSurface
            switch m.step {
            case .seats: seatsBoard
            case .paper: paperBoard
            case .table:
                GraphCanvas(g: Binding(get: { m.displayGraph }, set: { m.setBoard($0) }),
                            selNode: $selNode, selEdge: $selEdge, hint: $hint)
                    .padding(.top, 52)
                    .padding(.bottom, 44)
                    .onChange(of: m.graph.edges) { _, _ in m.arrangement = SetupModel.arrangement(of: m.graph, preferring: m.arrangement) }
            }
            tabs
            VStack {
                Spacer()
                Text(footnote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.chalk2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 20)
            }
        }
        .clipped()
    }

    private var footnote: String {
        switch m.step {
        case .seats: return "Click a block to seat or unseat that model. A dashed block is not ready yet."
        case .paper: return "The paper. Every model reads this folder."
        case .table: return "Drag from a block’s dot to another block to draw an arrow. Click a block or an arrow to change it."
        }
    }

    private var tabs: some View {
        HStack(spacing: 22) {
            ForEach(SetupModel.Step.allCases, id: \.self) { s in
                let current = s == m.step
                Button {
                    if s == .seats || (m.nameError == nil && (m.rerun || m.detected) && !m.gitBusy) {
                        if m.step == .seats && s != .seats { m.rebuildGraphIfStale() }
                        m.step = s
                    }
                } label: {
                    Text("\(s.rawValue + 1) \(s.title)" + (s.rawValue < m.step.rawValue ? " ✓" : ""))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(current ? Theme.chalk : Theme.chalk2)
                        .padding(.bottom, 3)
                        .overlay(alignment: .bottom) { if current { Rectangle().fill(Theme.chalk).frame(height: 1.5) } }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, 28)
        .padding(.top, 22)
    }

    /// A seat block: solid in its chalk color when seated, dashed when not ready or unseated.
    private func block(_ name: String, ink: Color, solid: Bool) -> some View {
        Text(name.count > 10 ? String(name.prefix(9)) + "…" : name)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(solid ? ink : Theme.chalk2)
            .frame(width: 96, height: 40)
            .background(RoundedRectangle(cornerRadius: 8).fill(solid ? Color(hex: 0x18213A) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(solid ? ink : Theme.chalk3, style: StrokeStyle(lineWidth: 1.5, dash: solid ? [] : [5, 3])))
    }

    private var youName: String {
        let n = m.trimmedName
        return n.isEmpty ? "You" : n
    }

    /// Block centers on a 360 x 528 board: You on the left, the seats in two columns.
    private static let seatSpots: [(Speaker, CGPoint)] = [
        (.claude, CGPoint(x: 182, y: 170)), (.gemini, CGPoint(x: 296, y: 170)),
        (.local, CGPoint(x: 296, y: 270)),
        (.mistral, CGPoint(x: 182, y: 370)), (.gpt, CGPoint(x: 296, y: 370)),
    ]

    private var seatsBoard: some View {
        GeometryReader { geo in
            // Drawn for 360 x 528 and centered if the board is another size.
            let dx = (geo.size.width - 360) / 2, dy = (geo.size.height - 528) / 2
            let at = { (p: CGPoint) in CGPoint(x: p.x + dx, y: p.y + dy) }
            ZStack(alignment: .topLeading) {
                Text("A seat. Claude runs through Claude Code on this Mac.")
                    .font(.system(size: 11)).foregroundStyle(Theme.chalk.opacity(0.72))
                    .frame(width: 210, alignment: .leading)
                    .position(at(CGPoint(x: 205, y: 102)))
                Rectangle().fill(Theme.chalk.opacity(0.45)).frame(width: 1, height: 22)
                    .position(at(CGPoint(x: 182, y: 136)))
                block(youName, ink: Speaker.human.chalk, solid: true)
                    .position(at(CGPoint(x: 62, y: 270)))
                Text("You. Every message starts here.")
                    .font(.system(size: 11)).foregroundStyle(Theme.chalk.opacity(0.72))
                    .frame(width: 100, alignment: .leading)
                    .position(at(CGPoint(x: 64, y: 322)))
                ForEach(Self.seatSpots, id: \.0) { s, p in
                    let ready = m.isReady(s)
                    let on = ready && m.seats.contains(s)
                    let name = s == .local ? (m.localReady ? m.localNameTrimmed : "Local") : s.agentName
                    Button { m.toggleSeat(s) } label: { block(name, ink: s.chalk, solid: on) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(name) seat")
                        .position(at(p))
                    Text(caption(s, ready: ready, on: on))
                        .font(.system(size: 11)).foregroundStyle(Theme.chalk2)
                        .position(at(CGPoint(x: p.x, y: p.y + 32)))
                }
            }
        }
    }

    private func caption(_ s: Speaker, ready: Bool, on: Bool) -> String {
        if ready { return on ? "" : "off" }
        if s == .local { return "set up" }
        switch m.info[s]?.state {
        case .checking?: return "checking"
        case .missing?: return "not installed"
        default: return "sign in"
        }
    }

    private var paperBoard: some View {
        GeometryReader { geo in
            // Drawn for 360 x 528 like the Seats board: You, the seated models in two columns,
            // and the paper below them.
            let ms = m.seated
            let rows = max(1, (ms.count + 1) / 2)
            let gap: CGFloat = 76
            let cy: CGFloat = 200 + (geo.size.height - 528) / 2
            let top = cy - gap * CGFloat(rows - 1) / 2
            let dx = (geo.size.width - 360) / 2
            ZStack(alignment: .topLeading) {
                block(youName, ink: Speaker.human.chalk, solid: true)
                    .position(x: 62 + dx, y: cy)
                ForEach(Array(ms.enumerated()), id: \.element) { i, s in
                    block(s == .local ? m.localNameTrimmed : s.agentName, ink: s.chalk, solid: true)
                        .position(x: (i % 2 == 0 ? 182 : 296) + dx, y: top + gap * CGFloat(i / 2))
                }
                sheet
                    .position(x: 200 + dx, y: top + gap * CGFloat(rows - 1) + 104)
            }
        }
    }

    private var sheet: some View {
        let name = m.folder?.lastPathComponent ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.chalk)
            Text(m.folder == nil ? "" : sheetLine)
                .font(.system(size: 11.5)).foregroundStyle(Theme.chalk.opacity(0.7))
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: 230, height: 88, alignment: .topLeading)
        .overlay(RoundedRectangle(cornerRadius: 4)
            .strokeBorder(m.folder == nil ? Theme.chalk3 : Theme.chalk.opacity(0.85),
                          style: StrokeStyle(lineWidth: m.folder == nil ? 1.5 : 1, dash: m.folder == nil ? [5, 3] : [])))
    }

    private var sheetLine: String {
        guard let f = m.facts.first else { return "" }
        if f.kind == .ok, f.text.hasPrefix("Git repository") {
            return f.text.replacingOccurrences(of: "Git repository ", with: "").replacingOccurrences(of: " as its remote", with: "")
                .split(separator: ".").first.map(String.init) ?? ""
        }
        if case .useRoot? = f.action { return "inside a larger repository" }
        if f.text.contains("inside the git repository") { return "inside a larger repository" }
        if f.action == .makeRepository { return "not a git repository" }
        return ""
    }
}

// MARK: - First window after setup

/// Shown above an empty transcript right after setup: what a message does, and how to edit.
struct FirstRunNote: View {
    @EnvironmentObject var o: Orchestrator
    @EnvironmentObject var ws: WindowState
    @AppStorage("setup.firstRunNote") private var show = false

    var body: some View {
        if !show {
            Text("No discussion yet. Your message goes to the models connected to You in the graph on the left; @Name sends it to one of them.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 30)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Before your first message")
                    .font(.system(size: 16, weight: .semibold, design: .serif))
                    .foregroundStyle(Theme.ink1)
                ForEach(lines, id: \.self) { l in
                    Text(l)
                        .font(.system(size: 14.5, design: .serif))
                        .lineSpacing(3)
                        .foregroundStyle(Theme.ink1)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    Button("Insert a Starting Message") {
                        ws.draft = "Please read the paper and say what each of you would check first, with the section or equation each check concerns."
                        ws.focusRequest += 1
                    }
                    Button("Close") { show = false }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.ink2)
                }
                .padding(.top, 6)
            }
            .padding(.vertical, 16)
            .padding(.horizontal, 18)
            .frame(maxWidth: 520, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.noteBG))
            .overlay(alignment: .leading) { Rectangle().fill(Theme.accent).frame(width: 2) }
            .frame(maxWidth: .infinity)
            .padding(.top, 30)
            // The first message was sent: the note has done its work.
            .onDisappear { if !o.messages.isEmpty { show = false } }
        }
    }

    private var lines: [String] {
        var out: [String] = []
        if let first = o.graph.plan(rounds: Prefs.roundLimit).first { out.append(first) }
        out.append("This window is in Discuss, so the models read and reply without changing files.")
        if let e = o.graph.editor {
            out.append("To let \(e.agentName) change files, switch to Edit above the message field (⇧⌘E). Send with ⌘↩.")
        } else {
            out.append("No model may edit files; choose one in the graph to use Edit mode. Send with ⌘↩.")
        }
        return out
    }
}
