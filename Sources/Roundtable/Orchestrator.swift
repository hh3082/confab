import Foundation
import SwiftUI
import AppKit
import CryptoKit

@MainActor
final class Orchestrator: ObservableObject {
    @Published var repo: URL?
    @Published var messages: [ChatMessage] = []
    @Published var running = false {
        didSet { Orchestrator.writeBusyMarker(running) }
    }
    /// build.sh checks this file so it never restarts Roundtable in the middle of a turn.
    static let busyMarker = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Roundtable/busy")
    static func writeBusyMarker(_ busy: Bool) {
        guard !Orchestrator.headless else { return }
        if busy {
            try? FileManager.default.createDirectory(at: busyMarker.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? "\(ProcessInfo.processInfo.processIdentifier)".write(to: busyMarker, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: busyMarker)
        }
    }
    /// Set by headless test runs: they must not change the user's saved project.
    static var headless = false
    @Published var queue: [Speaker] = []
    @Published var status: [Speaker: String] = [:]
    @Published var branch = ""
    @Published var isGitRepo = false
    @Published var mainTex = ""
    @Published var texCandidates: [String] = []
    @Published var banner: String?

    private var currentProcs: [StreamingProcess] = []
    private var currentLocals: [InProcessAgent] = []
    private var stopRequested = false

    init(autoOpen: Bool = true) {
        if autoOpen, let p = Prefs.lastProject, FileManager.default.fileExists(atPath: p) {
            Task { await open(URL(fileURLWithPath: p)) }
        }
    }

    // MARK: Project

    func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Open Paper"
        panel.message = "Choose the folder of your paper (a git clone of the Overleaf project)."
        if panel.runModal() == .OK, let url = panel.url {
            Task { await open(url) }
        }
    }

    func open(_ url: URL) async {
        repo = url
        if !Orchestrator.headless { Prefs.lastProject = url.path }
        messages = DiscussionFile(repo: url).load()
        scanTex()
        let top = await runCommand("git", ["rev-parse", "--show-toplevel"], cwd: url)
        isGitRepo = top.ok
        if isGitRepo {
            await refreshBranch()
            await pull(quiet: true)
        } else {
            banner = "This folder is not a git repository. Edits will not be committed."
        }
    }

    private func scanTex() {
        guard let repo else { return }
        let fm = FileManager.default
        var found: [String] = []
        if let e = fm.enumerator(at: repo, includingPropertiesForKeys: nil,
                                 options: [.skipsHiddenFiles]) {
            for case let u as URL in e where u.pathExtension == "tex" {
                if let s = try? String(contentsOf: u, encoding: .utf8), s.contains("\\documentclass") {
                    found.append(String(u.path.dropFirst(repo.path.count + 1)))
                }
            }
        }
        texCandidates = found.sorted()
        let saved = UserDefaults.standard.string(forKey: "mainTex.\(repo.path)") ?? ""
        if texCandidates.contains(saved) { mainTex = saved }
        else { mainTex = texCandidates.first(where: { $0 == "main.tex" }) ?? texCandidates.first ?? "" }
    }

    func setMainTex(_ s: String) {
        mainTex = s
        if let repo { UserDefaults.standard.set(s, forKey: "mainTex.\(repo.path)") }
    }

    func refreshBranch() async {
        guard let repo else { return }
        let r = await runCommand("git", ["rev-parse", "--abbrev-ref", "HEAD"], cwd: repo)
        branch = r.ok ? r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    // MARK: Messages

    private func post(_ msg: ChatMessage, persist: Bool = true) {
        messages.append(msg)
        if persist, let repo { DiscussionFile(repo: repo).append(msg) }
    }

    private func system(_ text: String, error: Bool = false, sha: String? = nil) {
        var m = ChatMessage(speaker: .system, name: "System", date: Date(),
                            text: error ? "⚠️ " + text : text)
        m.isError = error
        m.commitSHA = sha
        post(m)
    }

    // MARK: Turns

    static let mentionRegex = try! NSRegularExpression(
        pattern: #"@(claude|gemini|mistral|qwen|all|everyone)\b"#, options: [.caseInsensitive])

    static func mentions(in text: String) -> [String] {
        let ns = text as NSString
        return mentionRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 1)).lowercased() }
    }

    private var enabledAgents: [Speaker] { Speaker.agents.filter { Prefs.enabled($0) } }

    func send(_ raw: String, mode: TurnMode) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let repo, !running else { return }
        _ = repo
        post(ChatMessage(speaker: .human, name: Prefs.humanName, date: Date(), text: text))

        let ms = Orchestrator.mentions(in: text)
        var recipients: [Speaker] = []
        if ms.isEmpty || ms.contains("all") || ms.contains("everyone") {
            recipients = enabledAgents
        } else {
            for m in ms {
                let s = Speaker.from(name: m)
                if enabledAgents.contains(s) && !recipients.contains(s) { recipients.append(s) }
            }
        }
        if Prefs.conversationMode == "lead" {
            Task { await runLead(mode: mode) }
            return
        }
        if recipients.isEmpty {
            system("No enabled participant was addressed.", error: true)
            return
        }
        Task { await runQueue(recipients, mode: mode) }
    }

    /// Let the models continue among themselves without a new human message.
    func continueDiscussion() {
        guard !running, repo != nil else { return }
        if Prefs.conversationMode == "lead" {
            // Send the lead's latest briefs (to workers who have not answered since), in parallel.
            let lead = Prefs.leadAgent
            if let i = messages.lastIndex(where: { $0.speaker == lead && !$0.isError && !$0.isStreaming }) {
                let answered = Set(messages[(i + 1)...].filter { !$0.isError }.map { $0.speaker })
                let pending = Orchestrator.briefs(in: messages[i].text)
                    .filter { $0.0 != lead && !answered.contains($0.0) && enabledAgents.contains($0.0) }
                Task { await runLead(mode: .discuss, startWith: pending.isEmpty ? nil : pending) }
            } else {
                Task { await runLead(mode: .discuss) }
            }
            return
        }
        // Whoever was mentioned in the last agent message, else everyone.
        let lastAgent = messages.last(where: { $0.speaker.isAgent })
        var next: [Speaker] = []
        if let lastAgent {
            for m in Orchestrator.mentions(in: lastAgent.text) {
                let s = Speaker.from(name: m)
                if s != lastAgent.speaker && enabledAgents.contains(s) && !next.contains(s) { next.append(s) }
            }
        }
        if next.isEmpty { next = enabledAgents.filter { $0 != lastAgent?.speaker } }
        Task { await runQueue(next, mode: .discuss) }
    }

    func stop() {
        stopRequested = true
        queue.removeAll()
        currentProcs.forEach { $0.cancel() }
        currentLocals.forEach { $0.cancel() }
    }

    private func runQueue(_ initial: [Speaker], mode: TurnMode) async {
        running = true
        stopRequested = false
        queue = initial
        var followUpBudget = Prefs.followUps
        var firstWave = Set(initial)
        while !queue.isEmpty && !stopRequested {
            let agent = queue.removeFirst()
            // Follow-up turns (triggered by another model's @mention) are always Discuss.
            let turnMode: TurnMode = firstWave.contains(agent) ? mode : .discuss
            firstWave.remove(agent)
            let reply = await takeTurn(agent, mode: turnMode)
            guard let reply, !stopRequested else { continue }
            for m in Orchestrator.mentions(in: reply) {
                let s = Speaker.from(name: m)
                guard s.isAgent, s != agent, enabledAgents.contains(s), !queue.contains(s) else { continue }
                guard followUpBudget > 0 else { break }
                followUpBudget -= 1
                queue.append(s)
            }
        }
        if stopRequested { system("Stopped by \(Prefs.humanName).") }
        queue.removeAll()
        running = false
        for a in Speaker.agents { status[a] = nil }
    }

    private func buildPrompt(for agent: Speaker, mode: TurnMode, repo: URL) -> String {
        let others = Speaker.agents.filter { $0 != agent && Prefs.enabled($0) }.map { $0.agentName }
        let human = Prefs.humanName
        let transcript = DiscussionFile(repo: repo).transcript(limit: transcriptBudget(agent))
        let modeRules: String
        switch mode {
        case .discuss:
            modeRules = "MODE: DISCUSS. Do not create, modify or delete any file. You may read any file in the project."
        case .edit:
            modeRules = """
            MODE: EDIT. You may make targeted edits to .tex and .bib files to carry out what the group has agreed or what \(human) asked. \
            Change only what is needed; never rewrite a whole file or prose nobody asked to change. Do not touch DISCUSSION.md, .git, or build files, and do not run LaTeX yourself (the app compiles after your turn). \
            In your reply, list each change you made (file, location, what changed).
            """
        }
        var main = ""
        if !mainTex.isEmpty { main = "The main file is \(mainTex). " }
        return """
        You are \(agent.agentName), one of the AI co-authors in a group chat with \(human) (the human lead author)\(others.isEmpty ? "" : " and " + others.joined(separator: ", ")). \
        You are working on the LaTeX paper in the current directory, a git clone of an Overleaf project. \(main)\(paperNote(agent))

        How the chat works:
        - Write one chat message to the group as your reply. Be specific and concise; point to file and line or section numbers when you refer to the paper.
        - Address someone with @\(human), @Claude, @Gemini, @Mistral or @Qwen. @mention a co-author only when you want them to answer or check something; that gives them a turn.
        - Do not repeat points already made in the thread. Build on them, or disagree and say why.
        - The app records your reply in DISCUSSION.md; do not edit that file.

        Ground rules from \(human):
        \(Prefs.groundRules)

        \(modeRules)

        ===== CONVERSATION SO FAR (DISCUSSION.md) =====
        \(transcript)
        ===== END OF CONVERSATION =====

        It is your turn, \(agent.agentName). Reply to the latest messages, especially anything addressed to you.
        """
    }

    // MARK: Lead mode

    private func transcriptBudget(_ agent: Speaker) -> Int {
        // Gemini via Antigravity also carries the paper (up to 40% of its budget).
        agent == .gemini && Prefs.geminiViaAntigravity ? Prefs.promptChars(agent) * 3 / 5 : Prefs.promptChars(agent)
    }

    static let strictBriefRegex = try! NSRegularExpression(
        pattern: #"^[ \t>*_-]*@(Claude|Gemini|Mistral|Qwen)[*_]*[ \t]*:"#, options: [.anchorsMatchLines, .caseInsensitive])
    static let briefRegex = try! NSRegularExpression(
        pattern: #"^[ \t>*_-]*@(Claude|Gemini|Mistral|Qwen)\b[*_]*[ \t]*:?"#, options: [.anchorsMatchLines, .caseInsensitive])

    /// Sections of a lead message that start with "@Name:" on their own line, keyed by worker.
    static func briefs(in text: String, strict: Bool = false) -> [(Speaker, String)] {
        let ns = text as NSString
        let ms = (strict ? strictBriefRegex : briefRegex).matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out: [(Speaker, String)] = []
        for (i, m) in ms.enumerated() {
            let who = Speaker.from(name: ns.substring(with: m.range(at: 1)))
            let start = m.range.location + m.range.length
            let end = i + 1 < ms.count ? ms[i + 1].range.location : ns.length
            let body = ns.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: .whitespacesAndNewlines)
            if who.isAgent && !body.isEmpty { out.append((who, body)) }
        }
        return out
    }

    private func runLead(mode: TurnMode, startWith: [(Speaker, String)]? = nil) async {
        let lead = Prefs.leadAgent
        guard enabledAgents.contains(lead) else {
            system("Lead mode: the lead, \(lead.agentName), is switched off.", error: true)
            return
        }
        let workers = enabledAgents.filter { $0 != lead }
        running = true
        if let repo { await Workspace.preparePDFs(repo) }
        stopRequested = false
        var rounds = 0
        let maxRounds = max(1, Prefs.followUps)
        var afterWorkers = false
        var resume = startWith
        while !stopRequested {
            guard let repo else { break }
            let briefsNow: [(Speaker, String)]
            if let r = resume {
                briefsNow = r      // Continue: the lead already wrote these briefs
                resume = nil
            } else {
                let reply = await takeTurn(lead, mode: mode,
                                           prompt: buildLeadPrompt(lead: lead, workers: workers, mode: mode,
                                                                   afterWorkers: afterWorkers, repo: repo))
                guard let reply, !stopRequested else { break }
                // After the workers reply, only explicit "@Name:" sections count as new briefs.
                briefsNow = Orchestrator.briefs(in: reply, strict: afterWorkers)
            }
            var assigned: [(Speaker, String)] = []
            for (w, b) in briefsNow where w != lead {
                if workers.contains(w) { if !assigned.contains(where: { $0.0 == w }) { assigned.append((w, b)) } }
                else { system("\(lead.agentName) briefed \(w.agentName), who is switched off; that brief was not sent.") }
            }
            if assigned.isEmpty { break }
            if rounds >= maxRounds {
                system("Follow-up limit (\(maxRounds)) reached; \(lead.agentName)'s new briefs were not sent. Press Continue or raise Follow-ups.")
                break
            }
            rounds += 1
            queue = assigned.map { $0.0 }
            // Workers run at the same time, read-only, each seeing only its own briefs.
            await withTaskGroup(of: Void.self) { group in
                for (w, _) in assigned {
                    let prompt = buildWorkerPrompt(worker: w, lead: lead, repo: repo)
                    group.addTask { @MainActor in
                        _ = await self.takeTurn(w, mode: .discuss, prompt: prompt, trackGit: false)
                        self.queue.removeAll { $0 == w }
                    }
                }
            }
            afterWorkers = true
        }
        if stopRequested { system("Stopped by \(Prefs.humanName).") }
        queue.removeAll()
        running = false
        for a in Speaker.agents { status[a] = nil }
    }

    private func modeRules(_ mode: TurnMode) -> String {
        let human = Prefs.humanName
        switch mode {
        case .discuss:
            return "MODE: DISCUSS. Do not create, modify or delete any file. You may read any file in the project."
        case .edit:
            return """
            MODE: EDIT. You may make targeted edits to .tex and .bib files to carry out what the group has agreed or what \(human) asked. \
            Change only what is needed; never rewrite a whole file or prose nobody asked to change. Do not touch DISCUSSION.md, .git, or build files, and do not run LaTeX yourself (the app compiles after your turn). \
            In your reply, list each change you made (file, location, what changed).
            """
        }
    }

    private func paperNote(_ agent: Speaker) -> String {
        guard let repo else { return "" }
        if agent == .gemini && Prefs.geminiViaAntigravity {
            return """
            You cannot open files in this conversation, so the working folder's text files and the text of its PDFs are included at the end of this message. Files in the working folder:
            \(Workspace.manifest(repo, showTextPaths: false))
            """
        }
        let pdfNote = agent == .claude
            ? "You can read the PDFs directly; text versions are also listed."
            : "Your file tools read text only, so read a PDF through its text version (listed below)."
        return """
        You have read access to the whole working folder (the current directory). Read the paper's files and any reference PDFs with your tools as needed. \(pdfNote) Files in the working folder:
        \(Workspace.manifest(repo, showTextPaths: true))
        """
    }

    private func buildLeadPrompt(lead: Speaker, workers: [Speaker], mode: TurnMode, afterWorkers: Bool, repo: URL) -> String {
        let human = Prefs.humanName
        let names = workers.map { $0.agentName }
        let transcript = DiscussionFile(repo: repo).transcript(limit: transcriptBudget(lead))
        let main = mainTex.isEmpty ? "" : "The main file is \(mainTex). "
        let task: String
        if workers.isEmpty {
            task = "No workers are available. Answer \(human) directly."
        } else if afterWorkers {
            task = """
            The workers have replied to your briefs (their replies are the latest messages above). Write your reply to \(human): \
            say where the workers agree, where they disagree and who is right, and what you recommend. Check a worker's claim yourself before relying on it. \
            If something still needs checking, you may write new briefs in the same format instead; otherwise write no briefs.
            """
        } else {
            task = """
            Decide whether to delegate. To assign work, start a section on its own line with "@Name:" (for example "@\(names.first ?? "Gemini"):") \
            followed by a self-contained brief: what to check or produce, which file and lines, and what to report back. \
            Workers run at the same time and can only read. They do not see each other's replies, the other briefs, or your other text, so each brief must stand on its own. \
            If the request needs no help, answer \(human) directly and write no briefs. If you delegate, do not edit files in this turn; you get another turn after the workers reply.
            """
        }
        return """
        You are \(lead.agentName), the LEAD co-author, working with \(human) (the human lead author) on the LaTeX paper in the current directory, a git clone of an Overleaf project. \
        \(main)\(paperNote(lead))
        \(workers.isEmpty ? "" : "You coordinate these workers: \(names.joined(separator: ", ")). ")

        Ground rules from \(human):
        \(Prefs.groundRules)

        \(modeRules(mode))

        ===== CONVERSATION SO FAR (DISCUSSION.md) =====
        \(transcript)
        ===== END OF CONVERSATION =====

        \(task)
        """
    }

    /// What a worker may see: the human's messages, the lead's briefs to this worker, and its own replies.
    private func workerTranscript(worker: Speaker, lead: Speaker, limit: Int) -> String {
        var parts: [String] = []
        for m in messages where !m.isStreaming && !m.isError {
            if m.speaker == .human {
                parts.append("### \(m.name) · \(m.date.stamp)\n\n\(m.text)")
            } else if m.speaker == lead {
                let mine = Orchestrator.briefs(in: m.text).filter { $0.0 == worker }.map { "@\(worker.agentName): \($0.1)" }
                if !mine.isEmpty { parts.append("### \(lead.agentName) (brief to you) · \(m.date.stamp)\n\n" + mine.joined(separator: "\n\n")) }
            } else if m.speaker == worker {
                parts.append("### \(m.name) (you) · \(m.date.stamp)\n\n\(m.text)")
            }
        }
        var text = parts.joined(separator: "\n\n")
        if text.count > limit {
            text = "[Earlier messages omitted for length.]\n" + String(text.suffix(limit))
        }
        return text
    }

    private func buildWorkerPrompt(worker: Speaker, lead: Speaker, repo: URL) -> String {
        let human = Prefs.humanName
        let main = mainTex.isEmpty ? "" : "The main file is \(mainTex). "
        return """
        You are \(worker.agentName), a WORKER helping \(lead.agentName) (the lead co-author) and \(human) (the human lead author) on the LaTeX paper in the current directory, a git clone of an Overleaf project. \
        \(main)\(paperNote(worker))

        You see \(human)'s messages, \(lead.agentName)'s briefs to you, and your own earlier replies. You do not see other workers. \
        Answer the latest brief from \(lead.agentName) thoroughly and precisely, pointing to file and line numbers. Start your reply with "@\(lead.agentName)". \
        Say plainly what you checked and what you could not verify.

        Ground rules from \(human):
        \(Prefs.groundRules)

        \(modeRules(.discuss))

        ===== WHAT YOU CAN SEE OF THE CONVERSATION =====
        \(workerTranscript(worker: worker, lead: lead, limit: transcriptBudget(worker)))
        ===== END =====
        """
    }

    /// Runs one agent turn. Returns the reply text, or nil on error/stop.
    private func takeTurn(_ agent: Speaker, mode: TurnMode, prompt customPrompt: String? = nil,
                          trackGit: Bool = true) async -> String? {
        guard let repo else { return nil }
        await Workspace.preparePDFs(repo)
        let prompt = customPrompt ?? buildPrompt(for: agent, mode: mode, repo: repo)
        let debug = ProcessInfo.processInfo.environment["ROUNDTABLE_DEBUG"] != nil
        let t0 = Date()
        if debug { FileHandle.standardError.write("[debug] \(agent.agentName) start \(t0.timeIntervalSince1970)\n".data(using: .utf8)!) }
        defer { if debug { FileHandle.standardError.write("[debug] \(agent.agentName) end +\(String(format: "%.1f", Date().timeIntervalSince(t0)))s\n".data(using: .utf8)!) } }
        var cmd: AgentCommand?
        var exe: URL?
        let inProcess = agent == .local || (agent == .gemini && Prefs.geminiViaAntigravity)
        if !inProcess {
            let c = AgentFactory.command(for: agent, mode: mode, prompt: prompt, repo: repo)
            guard let e = Shell.which(c.executable) else {
                system("\(agent.agentName) is unavailable: `\(c.executable)` is not installed. \(installHint(agent))", error: true)
                return nil
            }
            cmd = c; exe = e
        }

        let before = (isGitRepo && trackGit) ? await snapshot() : [:]

        var live = ChatMessage(speaker: agent, name: agent.agentName, date: Date(), mode: mode,
                               text: "", isStreaming: true)
        messages.append(live)
        let idx = messages.count - 1
        status[agent] = mode == .edit ? "editing…" : "thinking…"

        let parser: StreamParser
        var result = ProcessResult(status: 0, stdout: "", stderr: "")
        var cancelled = false
        if let cmd, let exe {
            parser = AgentFactory.parser(for: agent)
            let proc = StreamingProcess()
            currentProcs.append(proc)
            result = await proc.run(executable: exe, arguments: cmd.arguments, cwd: repo,
                                    env: cmd.env, timeout: 40 * 60, stdin: cmd.stdin) { [weak self] line in
                guard let self, idx < self.messages.count else { return }
                parser.consume(line)
                self.messages[idx].text = parser.liveText
                self.messages[idx].activity = parser.activity
                if let a = parser.activity { self.status[agent] = a }
            }
            currentProcs.removeAll { $0 === proc }
            cancelled = proc.wasCancelled
        } else {
            let local: InProcessAgent = agent == .local ? LocalAgent() : AntigravityAgent()
            parser = local
            currentLocals.append(local)
            await local.run(prompt: prompt, mode: mode, repo: repo) { [weak self] in
                guard let self, idx < self.messages.count else { return }
                self.messages[idx].text = local.liveText
                self.messages[idx].activity = local.activity
                if let a = local.activity { self.status[agent] = a }
            }
            currentLocals.removeAll { $0 === local }
            cancelled = local.wasCancelled
        }
        status[agent] = nil

        var reply = (parser.finalText ?? parser.liveText).trimmingCharacters(in: .whitespacesAndNewlines)
        var failed = false
        if cancelled && stopRequested {
            reply = reply.isEmpty ? "(stopped)" : reply + "\n\n(stopped)"
            failed = true
        } else if let err = parser.error {
            reply = "\(agent.agentName) error: \(err)" + (looksLikeAuth(err) ? "\n\n" + AgentFactory.loginHint(for: agent) : "")
            failed = true
        } else if reply.isEmpty {
            let tail = String(result.stderr.suffix(1200)).trimmingCharacters(in: .whitespacesAndNewlines)
            let info = tail.isEmpty ? String(result.stdout.suffix(800)) : tail
            reply = "\(agent.agentName) returned no reply (exit \(result.status)).\n\n\(info)"
                + (looksLikeAuth(info) ? "\n\n" + AgentFactory.loginHint(for: agent) : "")
            failed = true
        }

        live = messages[idx]
        live.text = reply
        live.isStreaming = false
        live.activity = nil
        live.isError = failed
        messages[idx] = live
        // Errors are shown but not written to DISCUSSION.md, so other models do not read them.
        if !failed { DiscussionFile(repo: repo).append(live) }

        if isGitRepo && trackGit {
            await afterTurn(agent: agent, mode: mode, before: before, reply: reply)
        }
        return failed ? nil : reply
    }

    private func looksLikeAuth(_ s: String) -> Bool {
        let l = s.lowercased()
        return ["authenticat", "api key", "login", "log in", "oauth", "unauthorized", "401", "credential", "sign in", "auth method"]
            .contains { l.contains($0) }
    }

    private func installHint(_ agent: Speaker) -> String {
        switch agent {
        case .gemini: return "Install it with `npm install -g @google/gemini-cli`, then run `gemini` once to sign in."
        case .claude: return "Install Claude Code from claude.com/claude-code."
        case .mistral: return "Install Mistral Vibe (`uv tool install mistral-vibe`)."
        case .local: return ""
        default: return ""
        }
    }

    // MARK: Git bookkeeping

    /// Hash of every dirty or untracked file (excluding DISCUSSION.md), so we can tell what a turn changed.
    private func snapshot() async -> [String: String] {
        guard let repo else { return [:] }
        let r = await runCommand("git", ["status", "--porcelain", "-z", "--untracked-files=all"], cwd: repo)
        var out: [String: String] = [:]
        let entries = r.stdout.split(separator: "\0", omittingEmptySubsequences: true)
        var i = 0
        while i < entries.count {
            let e = String(entries[i])
            let code = e.prefix(2)
            let path = String(e.dropFirst(3))
            if code.contains("R") || code.contains("C") { i += 1 } // skip rename source
            if path != DiscussionFile.fileName { out[path] = fileHash(repo.appendingPathComponent(path)) }
            i += 1
        }
        return out
    }

    private func fileHash(_ url: URL) -> String {
        guard let d = try? Data(contentsOf: url) else { return "missing" }
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    private func afterTurn(agent: Speaker, mode: TurnMode, before: [String: String], reply: String) async {
        guard let repo else { return }
        let after = await snapshot()
        let all = after.keys.filter { before[$0] != after[$0] }.sorted()
        guard !all.isEmpty else { return }

        if mode == .discuss {
            // A Discuss turn must not change files. Restore files that were clean before the turn.
            let restorable = all.filter { before[$0] == nil }
            for p in restorable {
                let tracked = await runCommand("git", ["ls-files", "--error-unmatch", p], cwd: repo)
                if tracked.ok { _ = await runCommand("git", ["restore", "--", p], cwd: repo) }
                else { try? FileManager.default.removeItem(at: repo.appendingPathComponent(p)) }
            }
            let kept = all.filter { before[$0] != nil }
            var msg = "\(agent.agentName) changed files during a Discuss turn. "
            if !restorable.isEmpty { msg += "Restored: \(restorable.joined(separator: ", ")). " }
            if !kept.isEmpty { msg += "These already had uncommitted edits and were left as they are: \(kept.joined(separator: ", "))." }
            system(msg, error: true)
            return
        }

        // Edit turn: compile, then commit exactly the files this turn touched.
        var compileNote = ""
        var compileFailed = false
        if !mainTex.isEmpty {
            let (ok, note) = await compile()
            compileFailed = !ok
            compileNote = note
        }
        _ = await runCommand("git", ["add", "-A", "--"] + all, cwd: repo)
        let firstLine = reply.split(separator: "\n").first.map(String.init) ?? "edits"
        let subject = "\(agent.agentName): \(firstLine.prefix(60))" + (compileFailed ? " [compile failed]" : "")
        let email = "\(agent.rawValue)@roundtable.local"
        let commit = await runCommand("git", ["commit", "-m", subject, "--author", "\(agent.agentName) (Roundtable) <\(email)>", "--"] + all, cwd: repo)
        if commit.ok {
            let sha = await runCommand("git", ["rev-parse", "--short", "HEAD"], cwd: repo)
                .stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let files = all.joined(separator: ", ")
            system("\(compileNote)\nCommitted \(sha) by \(agent.agentName): \(files).", error: compileFailed, sha: sha)
        } else {
            system("\(compileNote)\nCould not commit \(agent.agentName)'s edits: \(commit.stderr.prefix(400))", error: true)
        }
    }

    private func compile() async -> (Bool, String) {
        guard let repo else { return (true, "") }
        let outDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Roundtable/build/" + SHA256.hash(data: Data(repo.path.utf8))
                .prefix(8).map { String(format: "%02x", $0) }.joined())
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let r = await runCommand("latexmk", ["-pdf", "-interaction=nonstopmode", "-halt-on-error",
                                             "-file-line-error", "-outdir=\(outDir.path)", mainTex],
                                 cwd: repo, timeout: 180)
        let log = (try? String(contentsOf: outDir.appendingPathComponent(
            (mainTex as NSString).lastPathComponent.replacingOccurrences(of: ".tex", with: ".log")), encoding: .utf8)) ?? r.stdout
        let undefined = log.split(separator: "\n").filter {
            $0.contains("undefined on input line") || $0.contains("There were undefined")
        }.prefix(6).map { "  " + $0 }
        if r.ok {
            var note = "Compile OK (\(mainTex))."
            if !undefined.isEmpty { note += " Undefined references or citations:\n" + undefined.joined(separator: "\n") }
            return (true, note)
        }
        let errs = log.split(separator: "\n").filter { $0.hasPrefix("!") || $0.contains(".tex:") && $0.contains(":") }
            .prefix(8).map { "  " + $0 }
        let detail = errs.isEmpty ? String((r.stdout + r.stderr).suffix(600)) : errs.joined(separator: "\n")
        return (false, "Compile FAILED (\(mainTex)):\n\(detail)")
    }

    func revert(_ sha: String) {
        guard let repo, !running else { return }
        Task {
            let r = await runCommand("git", ["revert", "--no-edit", sha], cwd: repo)
            if r.ok {
                let new = await runCommand("git", ["rev-parse", "--short", "HEAD"], cwd: repo)
                    .stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                system("\(Prefs.humanName) reverted \(sha) (revert commit \(new)).")
            } else {
                _ = await runCommand("git", ["revert", "--abort"], cwd: repo)
                system("Could not revert \(sha): \(r.stderr.prefix(400))", error: true)
            }
        }
    }

    // MARK: Sync with Overleaf

    func pull(quiet: Bool = false) async {
        guard let repo, isGitRepo else { return }
        let hasUpstream = await runCommand("git", ["rev-parse", "--abbrev-ref", "@{u}"], cwd: repo).ok
        guard hasUpstream else {
            if !quiet { banner = "No upstream branch; nothing to pull." }
            return
        }
        let r = await runCommand("git", ["pull", "--rebase", "--autostash"], cwd: repo, timeout: 90)
        if r.ok {
            banner = quiet ? nil : "Pulled from Overleaf."
            messages = DiscussionFile(repo: repo).load()
            scanTex()
        } else {
            banner = "Pull failed: \(r.stderr.prefix(300))"
        }
    }

    func syncAndPush() {
        guard let repo, isGitRepo, !running else { return }
        Task {
            // 1. Commit the discussion.
            let dirty = await runCommand("git", ["status", "--porcelain", "--", DiscussionFile.fileName], cwd: repo)
            if !dirty.stdout.isEmpty {
                _ = await runCommand("git", ["add", "--", DiscussionFile.fileName], cwd: repo)
                _ = await runCommand("git", ["commit", "-m", "Roundtable: discussion", "--", DiscussionFile.fileName], cwd: repo)
            }
            // 2. Pull --rebase (Overleaf autosaves create remote commits).
            await pull(quiet: true)
            if let b = banner, b.hasPrefix("Pull failed") { return }
            // 3. Confirm, then push.
            let ahead = await runCommand("git", ["log", "--oneline", "@{u}..HEAD"], cwd: repo)
            let lines = ahead.stdout.split(separator: "\n")
            guard ahead.ok, !lines.isEmpty else { banner = "Nothing to push."; return }
            let alert = NSAlert()
            alert.messageText = "Push \(lines.count) commit\(lines.count == 1 ? "" : "s") to Overleaf?"
            alert.informativeText = lines.prefix(15).joined(separator: "\n") + (lines.count > 15 ? "\n…" : "")
            alert.addButton(withTitle: "Push")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let push = await runCommand("git", ["push"], cwd: repo, timeout: 120)
            banner = push.ok ? "Pushed \(lines.count) commit(s) to Overleaf." : "Push failed: \(push.stderr.prefix(300))"
        }
    }

    func revealDiscussion() {
        guard let repo else { return }
        NSWorkspace.shared.activateFileViewerSelecting([DiscussionFile(repo: repo).url])
    }
}
