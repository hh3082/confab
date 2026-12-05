import SwiftUI
import AppKit
import Security

// The setup assistant's state: which models are installed and signed in, the local model's
// server, the paper folder and what Roundtable will do there, and the starting graph. Nothing
// here changes the user's CLI settings; sign-ins run in Terminal with the vendor's own command,
// and setup changes a folder's git state only after the user confirms.

/// Where one seat stands.
enum SeatState: Equatable {
    case checking
    /// The CLI is not installed.
    case missing
    case signedOut
    /// A sign-in was started in Terminal; setup checks every few seconds until it is found.
    case terminal
    case ready
}

struct SeatInfo: Equatable {
    var state: SeatState = .checking
    /// The CLI's version, e.g. "2.1.335".
    var version = ""
    /// One sentence under the seat's name.
    var detail = ""
}

/// The local model's server, as the last check found it.
enum LocalStage: Equatable {
    case none          // nothing checked yet
    case scanning
    case notFound      // no server at the usual local ports
    case empty         // Check with no address
    case unreachable   // nothing answered at the address
    case needsKey      // the server answered 401 or 403
    case listed        // the server listed its models
}

/// One line on the Paper step.
struct PaperFact: Identifiable {
    enum Kind { case ok, info, warn }
    enum Action: Equatable { case useRoot(URL), makeRepository }
    let id = UUID()
    var kind: Kind
    var text: String
    var action: Action? = nil
    var actionLabel = ""
}

@MainActor
final class SetupModel: ObservableObject {
    enum Step: Int, CaseIterable { case seats, paper, table
        var title: String { ["Seats", "Paper", "Table"][rawValue] }
    }
    enum Arrangement: String, CaseIterable { case round, lead, review
        var label: String { ["Round", "Lead", "Lead and reviewer"][Self.allCases.firstIndex(of: self)!] }
    }

    /// Seats in board order (the local model after GPT, as in Speaker.agents).
    static let seatOrder: [Speaker] = Speaker.agents
    /// The Codex model setup reports when the user's config.toml points elsewhere.
    static let usualLocalPorts = [11434, 1234, 8080, 8000]

    @Published var step: Step = .seats
    @Published var name: String
    @Published var seats: Set<Speaker> = []
    @Published var info: [Speaker: SeatInfo] = [:]
    /// Rows whose details are expanded.
    @Published var expanded: Set<Speaker> = []
    /// The provider and model in ~/.codex/config.toml when they are not OpenAI's.
    @Published var codexElsewhere: (provider: String, model: String)?

    // Local model
    @Published var localURL: String
    @Published var localKey = ""
    @Published var localStage: LocalStage = .none
    @Published var localHost = ""
    @Published var localModels: [String] = []
    @Published var localModel = ""
    @Published var localName = ""

    // Paper
    @Published var folder: URL?
    @Published var facts: [PaperFact] = []
    @Published var checkingFolder = false
    @Published var texInstalled = false
    @Published var overleafURL = ""

    // Table
    @Published var arrangement: Arrangement? = .round
    @Published var graph = InteractionGraph.make(.round, models: [.claude])
    @Published var rounds: Int

    /// The user chose "No model" for editing; rebuilding the graph keeps that.
    private var noEditor = false
    /// The project open in the window that shows setup (a rerun from the menu), if any.
    let currentProject: URL?
    /// That project's graph when setup opened. A rerun keeps it (and its seats) unless the
    /// user changes seats, the arrangement or the editor.
    let initialGraph: InteractionGraph?
    /// Setup was finished before on this Mac, or the app was in use before setup existed.
    let rerun = !Prefs.setupNeeded
    /// The saved graph of the chosen folder on a rerun (the window's project graph, or another
    /// folder's own saved graph), as setup loaded it. Finishing saves over it only if the graph
    /// was changed here.
    private(set) var baseline: InteractionGraph?
    /// A rerun that started from a saved graph with models in it: seats come from that graph.
    var rerunGraph: Bool { baseline.map { g in Speaker.agents.contains { g.contains($0) } } ?? false }
    private var polls: [Speaker: Task<Void, Never>] = [:]
    /// Set once the user changes a seat, so a late detection does not seat a model back.
    private var touched: Set<Speaker> = []
    /// Detection has run once (seats start from what is ready then).
    @Published private(set) var detected = false
    /// The user changed the table: seats, arrangement, editor, or the board itself.
    var tableChanged = false
    /// A git command started from setup is running (init, add, commit).
    @Published private(set) var gitBusy = false
    /// Incremented by each local-server check, so an older answer cannot overwrite a newer one.
    private var localCheck = 0
    /// The saved local-server key is read from the Keychain at the first check, not before.
    private var keyLoaded = false

    init(project: URL?, graph current: InteractionGraph?) {
        currentProject = project
        initialGraph = current
        let n = (UserDefaults.standard.string(forKey: "humanName") ?? "").trimmingCharacters(in: .whitespaces)
        name = n.isEmpty ? Prefs.defaultHumanName : n
        localURL = Prefs.localURL
        rounds = UserDefaults.standard.object(forKey: "roundLimit") as? Int ?? Prefs.roundLimitDefault
        for s in Self.seatOrder { info[s] = SeatInfo() }
        // A rerun on a project starts from its graph and its graph's models, so a ready seat
        // never shows unseated while detection runs.
        setFolder(project)
    }

    deinit { for t in polls.values { t.cancel() } }

    /// The arrangement whose arrows the graph has (any lead for Lead), whoever may edit. Two
    /// arrangements can draw the same arrows (two models in Round or Lead and reviewer); then
    /// `preferring` wins if it matches.
    static func arrangement(of g: InteractionGraph, preferring cur: Arrangement? = nil) -> Arrangement? {
        let ms = Speaker.agents.filter { g.contains($0) }
        guard !ms.isEmpty else { return nil }
        let edges = Set(g.edges)
        func matches(_ a: Arrangement) -> Bool {
            switch a {
            case .round: return Set(InteractionGraph.make(.round, models: ms).edges) == edges
            case .lead: return ms.contains { Set(InteractionGraph.make(.lead($0), models: ms).edges) == edges }
            case .review: return ms.count >= 2 && Set(InteractionGraph.make(.review, models: ms).edges) == edges
            }
        }
        if let cur, matches(cur) { return cur }
        return Arrangement.allCases.first(where: matches)
    }

    // MARK: Names

    var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    /// Why the name cannot be used, or nil.
    var nameError: String? {
        let n = trimmedName
        if n.isEmpty { return "Enter a name to continue." }
        if n.contains("·") || n.contains("\n") {
            return "A name cannot contain the character · or a line break, because DISCUSSION.md uses · to separate the name from the date."
        }
        if Prefs.isReservedName(n, forLocal: false) || n.caseInsensitiveCompare(localNameShown) == .orderedSame {
            return "\(n) is the name of a participant in Roundtable. Choose another name, because DISCUSSION.md would attribute your messages to \(n)."
        }
        return nil
    }

    var localNameTrimmed: String { localName.trimmingCharacters(in: .whitespaces) }
    var localNameShown: String { localStage == .listed && !localNameTrimmed.isEmpty ? localNameTrimmed : Prefs.localName }
    var localNameError: String? {
        guard localStage == .listed else { return nil }
        let n = localNameTrimmed
        if n.isEmpty { return "Enter a name for this model." }
        if !Prefs.isValidLocalName(n) {
            return "Use one word of letters and digits, because the models address it as @Name."
        }
        let taken = ["claude", "gemini", "mistral", "gpt", "system", "all", "everyone", "you", trimmedName.lowercased()]
        if taken.contains(n.lowercased()) { return "\(n) is already a participant’s name. Choose another." }
        return nil
    }
    var localReady: Bool { localStage == .listed && localNameError == nil && !localModel.isEmpty }

    /// A one-word name from a model id: "unsloth/Qwen3.8-27B-GGUF:Q8_0" gives "Qwen".
    static func suggestedName(_ id: String) -> String {
        let base = id.split(separator: "/").last.map(String.init) ?? id
        let tok = base.split(whereSeparator: { "-:_ ".contains($0) }).first.map(String.init) ?? base
        var nm = tok
        while let c = nm.last, c.isNumber || c == "." { nm.removeLast() }
        if nm.isEmpty { nm = tok }
        return nm.prefix(1).uppercased() + nm.dropFirst()
    }

    // MARK: Seats

    func isReady(_ s: Speaker) -> Bool {
        s == .local ? localReady : info[s]?.state == .ready
    }

    /// Seated models that are ready, in turn order.
    var seated: [Speaker] { Self.seatOrder.filter { seats.contains($0) && isReady($0) } }

    /// The models the graph holds: the seated ready ones, plus on a rerun the project graph's
    /// own models that are not ready now (a server switched off keeps its place).
    var graphModels: [Speaker] {
        Self.seatOrder.filter { s in
            seats.contains(s) && (isReady(s) || (rerunGraph && baseline?.contains(s) == true))
        }
    }

    /// The local model's label while setup runs: the name typed here, before it is saved.
    var localLabel: String? { localReady ? localNameTrimmed : nil }
    /// A seat's name as setup shows it.
    func label(_ s: Speaker) -> String { s == .local ? (localLabel ?? s.agentName) : s.agentName }
    /// The graph with the local model labelled by the name typed here (display only).
    var displayGraph: InteractionGraph {
        var g = graph
        g.localLabel = localLabel
        return g
    }

    func toggleSeat(_ s: Speaker) {
        guard isReady(s) else {
            expanded.insert(s)
            return
        }
        touched.insert(s)
        tableChanged = true
        let on = !seats.contains(s)
        if on { seats.insert(s) } else { seats.remove(s) }
        place(s, on: on)
    }

    /// Puts a newly seated model on the board or takes an unseated one off. A graph of the
    /// user's own keeps every other block and arrow; a preset is rebuilt.
    private func place(_ s: Speaker, on: Bool) {
        if arrangement == nil {
            if on { graph.add(s, at: graph.freeSpot()); _ = graph.connect(.human, s) } else { graph.remove(s) }
        } else {
            rebuildGraph()
        }
    }

    /// Whether a model that is (or becomes) ready is seated without the user choosing: on a
    /// first run every ready model but GPT; on a rerun without a project, the saved seats; on a
    /// rerun on a project, none (seats come from its graph).
    private func autoSeat(_ s: Speaker) -> Bool {
        guard !touched.contains(s), !rerunGraph else { return false }
        return rerun ? Prefs.enabled(s) : s != .gpt
    }

    func detectAll() async {
        await withTaskGroup(of: Void.self) { group in
            for s in [Speaker.claude, .gemini, .mistral, .gpt] {
                group.addTask { await self.detect(s) }
            }
            group.addTask { await self.findLocalServer() }
            group.addTask { await self.checkTeX() }
        }
        if !detected {
            detected = true
            if let g = baseline, rerunGraph {
                // A rerun from a saved graph: its models are the seats, ready or not.
                for s in Self.seatOrder where g.contains(s) && !touched.contains(s) { seats.insert(s) }
            } else {
                for s in Self.seatOrder where isReady(s) && autoSeat(s) { seats.insert(s) }
                rebuildGraphIfStale()
            }
        }
        for s in Self.seatOrder where !isReady(s) { expanded.insert(s) }
    }

    func detect(_ s: Speaker) async {
        var i = info[s] ?? SeatInfo()
        switch s {
        case .claude:
            guard Shell.which("claude") != nil else { return setMissing(s, "Claude Code is not installed. Install it from claude.com/claude-code, then check again.") }
            i.version = await version("claude", ["--version"]) { $0.split(separator: " ").first.map(String.init) ?? $0 }
            let r = await runCommand("claude", ["auth", "status", "--json"], cwd: home, timeout: 20,
                                     env: Shell.environment(removing: ["ANTHROPIC_API_KEY", "CLAUDECODE"]))
            let o = (try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8))) as? [String: Any]
            if o?["loggedIn"] as? Bool == true {
                let how = (o?["authMethod"] as? String) == "claude.ai" ? "with your Claude subscription" : "with an Anthropic Console account"
                i.state = .ready
                i.detail = "Claude Code \(i.version). Signed in \(how)."
            } else {
                i.state = info[s]?.state == .terminal ? .terminal : .signedOut
                i.detail = "Claude Code \(i.version). Not signed in. Sign In with Claude opens Terminal, where Claude Code opens your browser; an Anthropic Console account can be used instead."
            }
        case .gpt:
            guard Shell.which("codex") != nil else { return setMissing(s, "Codex is not installed. Install it with `npm install -g @openai/codex` or `brew install codex`, then check again.") }
            i.version = await version("codex", ["--version"]) { $0.split(separator: " ").last.map(String.init) ?? $0 }
            let r = await runCommand("codex", ["login", "status"], cwd: home, timeout: 20)
            let out = r.stdout + r.stderr
            codexElsewhere = Self.codexConfigElsewhere()
            if r.ok && out.localizedCaseInsensitiveContains("logged in") && !out.localizedCaseInsensitiveContains("not logged in") {
                i.state = .ready
                i.detail = "Codex \(i.version). Signed in " + (out.contains("ChatGPT") ? "with ChatGPT." : "with an OpenAI API key.")
            } else {
                i.state = info[s]?.state == .terminal ? .terminal : .signedOut
                i.detail = "Codex \(i.version). Not signed in."
            }
        case .gemini:
            if Prefs.geminiViaAntigravity {
                let app = FileManager.default.fileExists(atPath: "/Applications/Antigravity.app")
                    || FileManager.default.fileExists(atPath: home.appendingPathComponent("Applications/Antigravity.app").path)
                i.version = "Antigravity"
                i.state = app ? .ready : .missing
                i.detail = app ? "Through the Antigravity app (chosen in Settings), which signs in inside the app."
                               : "Settings choose the Antigravity app for Gemini, and it is not installed."
                break
            }
            guard Shell.which("gemini") != nil else { return setMissing(s, "The Gemini CLI is not installed. Install it with `npm install -g @google/gemini-cli`, then check again.") }
            i.version = await version("gemini", ["--version"]) { $0 }
            let found = Self.geminiSignIn()
            i.state = found != nil ? .ready : (info[s]?.state == .terminal ? .terminal : .signedOut)
            i.detail = "Gemini CLI \(i.version). " + (found ?? "Not signed in.")
        case .mistral:
            guard Shell.which("vibe") != nil else { return setMissing(s, "Mistral Vibe is not installed. Install it with `uv tool install mistral-vibe`, then check again.") }
            i.version = await version("vibe", ["--version"]) { $0.split(separator: " ").last.map(String.init) ?? $0 }
            let found = Self.mistralKey()
            i.state = found != nil ? .ready : (info[s]?.state == .terminal ? .terminal : .signedOut)
            i.detail = "Mistral Vibe \(i.version). " + (found ?? "Not signed in.")
        default:
            return
        }
        if i.state == .terminal { i.detail = "Finish the sign-in in Terminal, then return to this window." }
        let wasReady = info[s]?.state == .ready
        info[s] = i
        if i.state == .ready {
            stopPolling(s)
            if !wasReady && detected && autoSeat(s) && !seats.contains(s) { seats.insert(s); place(s, on: true) }
            if !wasReady { expanded.remove(s) }
        }
    }

    private var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    private func setMissing(_ s: Speaker, _ detail: String) {
        info[s] = SeatInfo(state: .missing, version: "", detail: detail)
        // A rerun keeps a project graph's model seated (its saved choice) even if it is missing now.
        if !(rerunGraph && baseline?.contains(s) == true) { seats.remove(s) }
    }

    private func version(_ exe: String, _ args: [String], _ pick: (String) -> String) async -> String {
        let r = await runCommand(exe, args, cwd: home, timeout: 15)
        let line = (r.stdout.isEmpty ? r.stderr : r.stdout).split(separator: "\n").first.map(String.init) ?? ""
        return pick(line.trimmingCharacters(in: .whitespaces))
    }

    /// The provider and model of ~/.codex/config.toml (its top-level keys) when the provider is
    /// set and is not OpenAI.
    static func codexConfigElsewhere() -> (provider: String, model: String)? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/config.toml")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var provider = "", model = ""
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { break }
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            let v = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if parts[0] == "model_provider" { provider = v }
            if parts[0] == "model" { model = v }
        }
        return provider.isEmpty || provider == "openai" ? nil : (provider, model)
    }

    /// A description of the Gemini CLI's saved sign-in, or nil.
    static func geminiSignIn() -> String? {
        if let k = Keychain.get(account: "gemini-api-key"), !k.isEmpty { return "A Gemini API key is saved in Roundtable's keychain entry." }
        if !(ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? "").isEmpty { return "GEMINI_API_KEY is set." }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini")
        let settings = (try? Data(contentsOf: dir.appendingPathComponent("settings.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let selected = ((settings?["security"] as? [String: Any])?["auth"] as? [String: Any])?["selectedType"] as? String
            ?? settings?["selectedAuthType"] as? String
        switch selected {
        case "oauth-personal":
            return FileManager.default.fileExists(atPath: dir.appendingPathComponent("oauth_creds.json").path)
                ? "A Google sign-in is saved on this Mac." : nil
        case "vertex-ai": return "Set up for Vertex AI."
        case "gemini-api-key": return nil   // chosen in the CLI, but no key reaches it from here
        default: return nil
        }
    }

    /// A description of where Vibe will find a Mistral key, or nil.
    static func mistralKey() -> String? {
        if let k = Keychain.get(account: "mistral-api-key"), !k.isEmpty { return "A Mistral API key is saved in Roundtable's keychain entry." }
        if !(ProcessInfo.processInfo.environment["MISTRAL_API_KEY"] ?? "").isEmpty { return "MISTRAL_API_KEY is set." }
        // Attributes only: this does not read the key, so the keychain does not ask.
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "ai.mistral.vibe",
                                kSecReturnAttributes as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess { return "A Mistral key is saved in your keychain." }
        let env = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".vibe/.env")
        if let text = try? String(contentsOf: env, encoding: .utf8),
           text.split(separator: "\n").contains(where: { $0.hasPrefix("MISTRAL_API_KEY=") && $0.count > "MISTRAL_API_KEY=".count }) {
            return "A Mistral key is saved in ~/.vibe/.env."
        }
        return nil
    }

    // MARK: Sign-in

    /// The vendor command that signs a seat in, run in Terminal.
    static func signInCommand(_ s: Speaker) -> String {
        switch s {
        case .claude: return "claude auth login"
        case .gpt: return "codex login"
        case .gemini: return "gemini"
        case .mistral: return "vibe --setup"
        default: return ""
        }
    }

    /// Opens Terminal with the seat's sign-in command and checks every few seconds until the
    /// sign-in is found (for up to 15 minutes).
    func signIn(_ s: Speaker) {
        let cmd = Self.signInCommand(s)
        guard !cmd.isEmpty else { return }
        let note: String
        switch s {
        case .claude: note = "Roundtable: Claude Code opens your browser to sign in. Return to Roundtable when it reports success."
        case .gpt: note = "Roundtable: Codex opens your browser to sign in with ChatGPT. Return to Roundtable when the browser reports that you are signed in. If no browser opens, press Ctrl-C and run: codex login --device-auth"
        case .gemini: note = "Roundtable: choose 1. Sign in with Google and finish in your browser, then type /quit and return to Roundtable."
        case .mistral: note = "Roundtable: choose Launch browser and sign in to Mistral AI Studio. Return to Roundtable when Vibe reports that setup is complete."
        default: note = ""
        }
        guard Self.runInTerminal(cmd, note: note, tag: s.rawValue) else { return }
        info[s]?.state = .terminal
        info[s]?.detail = "Finish the sign-in in Terminal, then return to this window."
        stopPolling(s)
        polls[s] = Task { [weak self] in
            for _ in 0..<300 {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled, let self else { return }
                await self.detect(s)
                if self.info[s]?.state == .ready { return }
            }
            // 15 minutes without a sign-in: offer Sign In again.
            guard !Task.isCancelled else { return }
            await self?.leaveTerminal(s)
        }
    }

    /// Check Again: look once more, and if the sign-in is still missing, stop waiting for
    /// Terminal so the row offers Sign In again.
    func checkAgain(_ s: Speaker) async {
        await detect(s)
        if info[s]?.state == .terminal { await leaveTerminal(s) }
    }

    private func leaveTerminal(_ s: Speaker) async {
        stopPolling(s)
        if info[s]?.state == .terminal { info[s]?.state = .signedOut }
        await detect(s)
    }

    func stopPolling(_ s: Speaker) {
        polls[s]?.cancel()
        polls[s] = nil
    }

    /// Runs a command in a new Terminal window through a .command file (Terminal needs no
    /// automation permission for that). Returns false if the file could not be opened.
    @discardableResult
    static func runInTerminal(_ command: String, note: String = "", tag: String = "command") -> Bool {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Roundtable", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(tag).command")
        var script = "#!/bin/zsh -l\ncd \"$HOME\"\nclear\n"
        if !note.isEmpty { script += "print -r -- \(shellQuote(note))\necho\n" }
        script += "\(command)\necho\nprint -r -- 'Done. You can close this window.'\n"
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        } catch { return false }
        return NSWorkspace.shared.open(url)
    }

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    /// Saves a key the user pasted. Gemini and Mistral keys go to Roundtable's keychain entry
    /// (passed to the CLI in its environment); an OpenAI key goes to Codex's own sign-in through
    /// `codex login --with-api-key`, and Roundtable keeps no copy. Returns an error, or nil.
    func saveKey(_ key: String, for s: Speaker) async -> String? {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return "Paste a key first." }
        switch s {
        case .gemini: Keychain.set(k, account: "gemini-api-key")
        case .mistral: Keychain.set(k, account: "mistral-api-key")
        case .gpt:
            guard let exe = Shell.which("codex") else { return "Codex is not installed." }
            let r = await StreamingProcess().run(executable: exe, arguments: ["login", "--with-api-key"], cwd: home,
                                                 env: Shell.environment(), timeout: 30, stdin: Data((k + "\n").utf8)) { _ in }
            if !r.ok {
                let msg = (r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
                return msg.isEmpty ? "Codex did not accept the key." : String(msg.prefix(300))
            }
        default: return nil
        }
        await detect(s)
        return nil
    }

    // MARK: Local model

    /// The saved address if there is one, else the first of the usual local ports that answers.
    func findLocalServer() async {
        if !localURL.trimmingCharacters(in: .whitespaces).isEmpty {
            await checkLocal()
            return
        }
        localCheck += 1
        let mine = localCheck
        localStage = .scanning
        for port in Self.usualLocalPorts {
            let url = "http://localhost:\(port)/v1"
            let r = await Self.listModels(url, key: "")
            guard mine == localCheck else { return }   // a newer check started meanwhile
            if r.status != .unreachable {
                localURL = url
                apply(r, url: url)
                return
            }
        }
        localStage = .notFound
    }

    func checkLocal() async {
        if !keyLoaded {
            keyLoaded = true
            if localKey.isEmpty { localKey = Keychain.get(account: "local-api-key") ?? "" }
        }
        let url = localURL.trimmingCharacters(in: .whitespaces)
        localCheck += 1
        let mine = localCheck
        guard !url.isEmpty else { localStage = .empty; return }
        localStage = .scanning
        let r = await Self.listModels(url, key: localKey)
        guard mine == localCheck else { return }   // a newer check started meanwhile
        apply(r, url: url)
    }

    private func apply(_ r: (status: LocalStage, models: [String]), url: String) {
        let wasReady = localReady
        localHost = URL(string: url)?.host.map { h in URL(string: url)?.port.map { "\(h):\($0)" } ?? h } ?? url
        localStage = r.status
        localModels = r.models
        if r.status == .listed {
            let saved = Prefs.localModel
            if localModel.isEmpty || !r.models.contains(localModel) {
                localModel = r.models.contains(saved) ? saved : (r.models.first ?? "")
            }
            if localNameTrimmed.isEmpty {
                let existing = UserDefaults.standard.string(forKey: "local.name") ?? ""
                // A server set up before names existed keeps "Qwen"; a new one gets a name from its model.
                localName = !existing.isEmpty ? existing : (!Prefs.localURL.isEmpty ? Prefs.localName : Self.suggestedName(localModel))
            }
            // Seat it only when it has just become ready (not on every Check), and only when a
            // model would be seated without asking (see autoSeat).
            if !wasReady && localReady && detected && autoSeat(.local) && !seats.contains(.local) {
                seats.insert(.local); place(.local, on: true)
            }
        }
    }

    func pickLocalModel(_ m: String) {
        let oldSuggestion = Self.suggestedName(localModel)
        localModel = m
        if localNameTrimmed.isEmpty || localNameTrimmed == oldSuggestion { localName = Self.suggestedName(m) }
    }

    /// GET <base>/models. 401 or 403 means the server wants a key.
    static func listModels(_ base: String, key: String) async -> (status: LocalStage, models: [String]) {
        let b = base.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: b.hasSuffix("/") ? b + "models" : b + "/models"), url.scheme?.hasPrefix("http") == true else {
            return (.unreachable, [])
        }
        var req = URLRequest(url: url, timeoutInterval: 3)
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        guard let (data, resp) = try? await URLSession.shared.data(for: req), let http = resp as? HTTPURLResponse else {
            return (.unreachable, [])
        }
        if http.statusCode == 401 || http.statusCode == 403 { return (.needsKey, []) }
        guard http.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = o["data"] as? [[String: Any]] else { return (.unreachable, []) }
        let ids = list.compactMap { $0["id"] as? String }
        return ids.isEmpty ? (.unreachable, []) : (.listed, ids)
    }

    // MARK: Paper

    func checkTeX() async {
        texInstalled = Shell.which("pdflatex") != nil && Shell.which("latexmk") != nil
    }

    func chooseFolder() {
        guard let url = Orchestrator.choosePaperFolder() else { return }
        setFolder(url)
    }

    func setFolder(_ url: URL?) {
        folder = url
        facts = []
        if rerun { adoptGraph(for: url) }
        guard url != nil else { return }
        Task { await checkFolder() }
    }

    /// On a rerun, the Table step starts from the chosen folder's saved graph: the window's
    /// project graph, or another folder's own. Seats follow that graph, with the seats the user
    /// already changed here applied on top.
    private func adoptGraph(for url: URL?) {
        let g: InteractionGraph?
        if let url, url.standardizedFileURL.path == currentProject?.standardizedFileURL.path {
            g = initialGraph
        } else if let url, !Self.holdsHome(url) {
            g = InteractionGraph.saved(for: url)
        } else {
            g = nil
        }
        guard let g else { baseline = nil; return }
        let chosenOn = touched.filter { seats.contains($0) }, chosenOff = touched.subtracting(seats)
        graph = g
        arrangement = Self.arrangement(of: g)
        noEditor = g.editor == nil
        baseline = g
        seats = Set(Speaker.agents.filter { g.contains($0) })
        for s in chosenOn where isReady(s) && !seats.contains(s) { seats.insert(s); place(s, on: true) }
        for s in chosenOff where seats.contains(s) { seats.remove(s); place(s, on: false) }
    }

    var homePath: String { FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath().path }
    /// The folder is the home folder or contains it (/Users, /): setup never opens such a folder.
    static func holdsHome(_ url: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath().path
        let p = url.standardizedFileURL.resolvingSymlinksInPath().path
        return p == home || home.hasPrefix(p.hasSuffix("/") ? p : p + "/")
    }
    /// The chosen folder is the home folder or contains it.
    var folderIsHome: Bool { folder.map(Self.holdsHome) ?? false }

    func checkFolder() async {
        guard let url = folder else { return }
        checkingFolder = true
        defer { checkingFolder = false }
        var out: [PaperFact] = []
        if folderIsHome {
            facts = [PaperFact(kind: .warn, text: "This is your home folder, or a folder that contains it. Roundtable reads every file in the folder it opens and, in a git repository, commits there, so setup does not open it. Choose the paper’s own folder.")]
            return
        }
        let top = await runCommand("git", ["rev-parse", "--show-toplevel"], cwd: url, timeout: 15)
        let topPath = top.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let here = url.standardizedFileURL.resolvingSymlinksInPath().path
        let topStd = URL(fileURLWithPath: topPath).standardizedFileURL.resolvingSymlinksInPath().path
        if top.ok && topStd == here {
            let branch = await runCommand("git", ["branch", "--show-current"], cwd: url, timeout: 15).stdout
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let remotes = await runCommand("git", ["remote", "-v"], cwd: url, timeout: 15).stdout
            let remoteURL = remotes.split(separator: "\n").first.map { $0.split(whereSeparator: { $0 == "\t" || $0 == " " }) }
                .flatMap { $0.count > 1 ? String($0[1]) : nil }
            let on = branch.isEmpty ? "with a detached HEAD" : "on branch \(branch)"
            if let r = remoteURL {
                let host = r.contains("overleaf.com") ? "Overleaf" : (URL(string: r)?.host ?? r)
                out.append(PaperFact(kind: .ok, text: "Git repository \(on), with \(host) as its remote."))
                out.append(PaperFact(kind: .info, text: "Each edit turn is committed under the model’s name. Roundtable pulls from the remote when it opens the paper, and pushes when you press Sync and confirm."))
            } else {
                out.append(PaperFact(kind: .ok, text: "Git repository \(on), with no remote. Each edit turn is committed under the model’s name; nothing is pushed."))
            }
            let status = await runCommand("git", ["status", "--porcelain"], cwd: url, timeout: 30).stdout
            let changed = status.split(separator: "\n").filter { !$0.hasSuffix(DiscussionFile.fileName) }.count
            if changed > 0 {
                let files = changed == 1 ? "1 file has changes that are not" : "\(changed) files have changes that are not"
                out.append(PaperFact(kind: .info, text: "\(files) committed. If a model edits one of them in Edit mode, that turn’s commit also includes your earlier changes to the file. Commit your own work first to keep it separate."))
            }
        } else if top.ok {
            let shown = (topPath as NSString).abbreviatingWithTildeInPath
            if topStd == homePath || homePath.hasPrefix(topStd.hasSuffix("/") ? topStd : topStd + "/") {
                out.append(PaperFact(kind: .warn, text: "This folder is inside the git repository at \(shown), your home folder. Roundtable will not commit or push there, because a commit would include the whole repository, so edits in this folder will not be committed. To have edits committed, keep the paper in a repository of its own."))
            } else {
                out.append(PaperFact(kind: .warn, text: "This folder is inside the git repository at \(shown). Roundtable will not commit or push there, because a commit would include the whole repository, so edits in this folder will not be committed.",
                                     action: .useRoot(URL(fileURLWithPath: topPath)), actionLabel: "Use \(shown) Instead"))
            }
        } else if !top.stderr.localizedCaseInsensitiveContains("not a git repository") {
            // git failed for another reason (not installed, a safe.directory refusal, ...):
            // do not offer git init, which could run inside an existing repository.
            let why = top.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            out.append(PaperFact(kind: .warn, text: "git could not read this folder, so Roundtable cannot tell whether it is a repository: \(why.isEmpty ? "git exited with status \(top.status)" : String(why.prefix(300)))"))
        } else {
            out.append(PaperFact(kind: .warn, text: "This folder is not a git repository. Roundtable can work in it, but edits will not be committed and cannot be reverted from the app.",
                                 action: .makeRepository, actionLabel: "Make This Folder a Repository…"))
            out.append(PaperFact(kind: .info, text: "Making it a repository runs git init and commits the folder’s current files as Before Roundtable, so that the first edit turn can be reverted. Files listed in .gitignore are left out. The file count and size are shown before you confirm."))
        }
        let discussion = DiscussionFile(repo: url)
        if FileManager.default.fileExists(atPath: discussion.url.path) {
            let n = discussion.load().count
            out.append(PaperFact(kind: .ok, text: n == 1 ? "DISCUSSION.md already holds 1 entry. Roundtable continues it." : "DISCUSSION.md already holds \(n) entries. Roundtable continues it."))
        } else {
            out.append(PaperFact(kind: .ok, text: "Roundtable creates DISCUSSION.md in this folder with your first message."))
        }
        let docs = ProjectScan.documents(in: url).map(\.path)
        let first = Prefs.compiledDocuments(url)?.first ?? docs.first { $0 == "main.tex" } ?? docs.first
        if docs.isEmpty {
            out.append(PaperFact(kind: .info, text: "No .tex file with \\documentclass was found, so nothing is compiled. The models can still read and discuss the folder’s files."))
        } else if docs.count == 1 {
            out.append(PaperFact(kind: .ok, text: "Found one document, \(docs[0]). It is compiled after each edit turn that changes it or a file it uses."))
        } else {
            out.append(PaperFact(kind: .ok, text: "Found \(docs.count) documents. \(first ?? docs[0]) is compiled after each edit turn that changes it or a file it uses; the others can be checked for compiling in the window."))
        }
        guard folder == url else { return }   // the folder changed meanwhile
        facts = out
    }

    /// Files `git add -A` would commit in a new repository at `url` (honoring .gitignore), and
    /// their total size, found with a scratch git directory so the folder is not touched.
    func preview(_ url: URL) async -> (count: Int, bytes: Int)? {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("roundtable-preview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard await runCommand("git", ["init", "-q", tmp.path], cwd: home, timeout: 15).ok else { return nil }
        let r = await runCommand("git", ["--git-dir=\(tmp.appendingPathComponent(".git").path)", "--work-tree=\(url.path)",
                                         "ls-files", "-z", "--others", "--exclude-standard"], cwd: url, timeout: 60)
        guard r.ok else { return nil }
        let files = r.stdout.split(separator: "\0").map(String.init)
        var bytes = 0
        for f in files {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent(f).path)[.size] as? Int) ?? 0
            bytes += size ?? 0
        }
        return (files.count, bytes)
    }

    /// git init, then commit everything not ignored as "Before Roundtable". Asks first.
    func makeRepository() async {
        guard !gitBusy, let url = folder else { return }
        gitBusy = true
        defer { gitBusy = false }
        // Check again right before: never git init inside an existing repository.
        let top = await runCommand("git", ["rev-parse", "--show-toplevel"], cwd: url, timeout: 15)
        guard !top.ok, top.stderr.localizedCaseInsensitiveContains("not a git repository"),
              !FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) else {
            await checkFolder()
            return
        }
        guard let p = await preview(url) else { return }
        let size = ByteCountFormatter.string(fromByteCount: Int64(p.bytes), countStyle: .file)
        let alert = NSAlert()
        alert.messageText = "Make \(url.lastPathComponent) a git repository?"
        var text = "Roundtable runs git init in \((url.path as NSString).abbreviatingWithTildeInPath) and commits its \(p.count) files (\(size)) as Before Roundtable. Files listed in .gitignore are left out."
        if p.count > 5000 || p.bytes > 500_000_000 {
            text += " That is a large commit; add a .gitignore for build output and data first if they do not belong in the repository."
        }
        alert.informativeText = text
        alert.addButton(withTitle: "Make Repository")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let initialized = await runCommand("git", ["init", "-q"], cwd: url, timeout: 30)
        guard initialized.ok else {
            showError("git init did not finish.", initialized)
            return
        }
        let added = await runCommand("git", ["add", "-A"], cwd: url, timeout: 300)
        guard added.ok else {
            showError("git add did not finish. The folder now has a repository with no commits; delete its .git folder to start again.", added)
            await checkFolder()
            return
        }
        var commit = await runCommand("git", ["commit", "-q", "-m", "Before Roundtable"], cwd: url, timeout: 300)
        if !commit.ok && (commit.stderr.contains("user.email") || commit.stderr.contains("identity")) {
            // No git identity on this Mac: commit this one as Roundtable.
            commit = await runCommand("git", ["-c", "user.name=Roundtable", "-c", "user.email=roundtable@localhost",
                                              "commit", "-q", "-m", "Before Roundtable"], cwd: url, timeout: 300)
        }
        if !commit.ok { showError("The first commit did not finish.", commit) }
        await checkFolder()
    }

    private func showError(_ title: String, _ r: ProcessResult) {
        let a = NSAlert()
        a.messageText = title
        let detail = (r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        a.informativeText = detail.isEmpty ? "git exited with status \(r.status)." : String(detail.prefix(600))
        a.runModal()
    }

    func perform(_ a: PaperFact.Action) {
        switch a {
        case .useRoot(let u): setFolder(u)
        case .makeRepository: Task { await makeRepository() }
        }
    }

    /// The folder Overleaf's git URL clones into: the last path component of the URL.
    var overleafClone: String? {
        let u = overleafURL.trimmingCharacters(in: .whitespaces)
        guard u.hasPrefix("https://"), let last = URL(string: u)?.lastPathComponent, !last.isEmpty, last != "/" else { return nil }
        return "cd ~/Documents && git clone \(Self.shellQuote(u))"
    }

    // MARK: Table

    func setArrangement(_ a: Arrangement) {
        arrangement = a
        tableChanged = true
        rebuildGraph()
    }

    /// The graph for the current arrangement over the seated models, keeping the chosen editor
    /// when it is still seated.
    func rebuildGraph() {
        let ms = graphModels
        guard !ms.isEmpty else {
            graph = InteractionGraph.make(.round, models: []).centered()
            return
        }
        let keep = graph.editor
        let a = arrangement ?? .round
        if arrangement == nil { arrangement = .round }
        switch a {
        case .round: graph = InteractionGraph.make(.round, models: ms)
        case .lead:
            // Keep the current lead if it is still on the board.
            let current = graph.youChildren.count == 1 ? graph.youChildren.first : nil
            let lead = current.flatMap { ms.contains($0) ? $0 : nil } ?? ms.first { $0.canEdit } ?? ms[0]
            graph = InteractionGraph.make(.lead(lead), models: ms)
        case .review: graph = InteractionGraph.make(.review, models: ms)
        }
        if noEditor { graph.editor = nil }
        else if let keep, ms.contains(keep), keep.canEdit, graph.editor != nil { graph.editor = keep }
    }

    /// The board was edited on the Table step. A model taken off the board is unseated, as if
    /// its seat had been clicked, so a later rebuild does not put it back.
    func setBoard(_ g: InteractionGraph) {
        for s in Speaker.agents where graph.contains(s) && !g.contains(s) {
            seats.remove(s)
            touched.insert(s)
        }
        graph = g
        tableChanged = true
    }

    /// Leaving Seats: rebuild the graph only if its models are not the seated ones, so a graph
    /// of the user's own (on a rerun) survives when the seats did not change.
    func rebuildGraphIfStale() {
        guard !rerunGraph || !touched.isEmpty else { return }
        let onBoard = Set(Speaker.agents.filter { graph.contains($0) })
        guard onBoard != Set(graphModels) else { return }
        if arrangement == nil {
            // A graph of the user's own: add and remove blocks, keep the rest.
            for s in graphModels where !onBoard.contains(s) { place(s, on: true) }
            for s in onBoard where !graphModels.contains(s) { place(s, on: false) }
        } else {
            rebuildGraph()
        }
    }

    func setEditor(_ s: Speaker?) {
        graph.editor = s
        noEditor = s == nil
        tableChanged = true
    }

    // MARK: Finish

    /// Saves every choice. Returns the folder to open, if one was chosen.
    func finish() -> URL? {
        // A seat that stopped being ready (or a local name made invalid) leaves the board.
        rebuildGraphIfStale()
        let d = UserDefaults.standard
        let n = trimmedName
        d.set(n == Prefs.defaultHumanName ? "" : n, forKey: "humanName")
        // On a rerun, a model that is not ready now (a server switched off, say) keeps its saved choice.
        // Before detection has finished, an untouched seat is not known yet and keeps its choice.
        for s in Self.seatOrder where !rerun || (isReady(s) && (detected || rerunGraph || touched.contains(s))) {
            d.set(seated.contains(s), forKey: "enabled.\(s.rawValue)")
        }
        if localStage == .listed {
            d.set(localURL.trimmingCharacters(in: .whitespaces), forKey: "local.url")
            d.set(localModel, forKey: "local.model")
            if localNameError == nil { Prefs.setLocalName(localNameTrimmed) }
            if keyLoaded && localKey != (Keychain.get(account: "local-api-key") ?? "") { Keychain.set(localKey, account: "local-api-key") }
        }
        d.set(rounds, forKey: "roundLimit")
        let target = folderIsHome ? nil : folder
        let changed = tableChanged || !touched.isEmpty
        let save: Bool
        if !rerun {
            save = true                                   // first run: the graph built here
        } else if target != nil {
            // The folder's saved graph (loaded as the baseline) is kept unless it was changed here.
            save = baseline.map { graph != $0 } ?? true
        } else {
            save = changed                                // no folder: the starting graph, if changed
        }
        if save { graph.normalized().centered().save(for: target) }
        d.set(2, forKey: "setup.version")
        // The note on what a message does, for a paper that has no discussion yet.
        if let target, target != currentProject, DiscussionFile(repo: target).load().isEmpty {
            d.set(true, forKey: "setup.firstRunNote")
        }
        for t in polls.values { t.cancel() }
        polls = [:]
        return target
    }

    /// Finish Now. On a first run: seat every ready model (GPT excepted) and use Round with
    /// the first model that may edit as editor. On a rerun: save what was chosen so far.
    func finishNow() -> URL? {
        if !rerun {
            for s in Self.seatOrder where isReady(s) && autoSeat(s) { seats.insert(s) }
            if arrangement == nil { arrangement = .round }
            rebuildGraphIfStale()
        }
        return finish()
    }

    /// Whether Continue can move on from the current step.
    var canContinue: Bool {
        switch step {
        case .seats: return nameError == nil && (rerun || detected)
        case .paper: return !folderIsHome && !gitBusy
        case .table: return true
        }
    }
}

extension Prefs {
    /// Setup has been finished at least once on this Mac (or the app was in use before setup
    /// existed: a saved graph or a recent project means so).
    static var setupNeeded: Bool {
        let d = UserDefaults.standard
        if d.integer(forKey: "setup.version") > 0 { return false }
        if d.data(forKey: InteractionGraph.defaultsKey) != nil || lastProject != nil { return false }
        return true
    }
}
