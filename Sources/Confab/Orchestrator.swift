import Foundation
import SwiftUI
import AppKit
import CryptoKit

@MainActor
final class Orchestrator: ObservableObject {
    @Published var repo: URL?
    @Published var messages: [ChatMessage] = []
    @Published var running = false {
        didSet {
            // One orchestrator per window: the marker stays while any window is running.
            guard running != oldValue else { return }
            Orchestrator.runningCount += running ? 1 : -1
            Orchestrator.writeBusyMarker(Orchestrator.runningCount > 0)
        }
    }
    private static var runningCount = 0

    /// Every live orchestrator (one per project window, plus any whose window closed while its
    /// last turn finishes). Used to keep one project in one window, and one run per work tree.
    private static var live: [WeakOrchestrator] = []
    private final class WeakOrchestrator { weak var o: Orchestrator?; init(_ o: Orchestrator) { self.o = o } }
    static var all: [Orchestrator] {
        live.removeAll { $0.o == nil }
        return live.compactMap(\.o)
    }
    /// The orchestrator showing the project at `path`, if any.
    static func showing(_ path: String) -> Orchestrator? {
        let key = Orchestrator.key(path)
        return all.first { $0.repo.map { Orchestrator.key($0.path) } == key }
    }
    static func key(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
    /// Set when the window closed; the orchestrator may still be finishing a turn.
    private(set) var windowClosed = false
    func windowReopened() { windowClosed = false }
    /// Set by open() when another window already shows the project; the window then gives the
    /// project back to that window.
    @Published var duplicateOf: String?
    /// The git work tree (toplevel) of the project, also for a folder inside a larger repository.
    private var workTree: String?
    /// Runs, pulls, syncs and reverts hold their work tree for their whole duration, so two
    /// windows on one repository never run git or agent turns at the same time.
    private static var busyTrees: [String: Int] = [:]
    private var heldTrees = 0
    /// Another window holds this project's work tree.
    var workTreeBusy: Bool {
        guard let workTree else { return false }
        return (Orchestrator.busyTrees[workTree] ?? 0) - heldTrees > 0
    }
    private func holdTree() {
        guard let workTree else { return }
        Orchestrator.busyTrees[workTree, default: 0] += 1
        heldTrees += 1
    }
    private func releaseTree() {
        guard let workTree, heldTrees > 0 else { return }
        heldTrees -= 1
        Orchestrator.busyTrees[workTree, default: 1] -= 1
        if Orchestrator.busyTrees[workTree] == 0 { Orchestrator.busyTrees[workTree] = nil }
    }
    /// build.sh checks this file so it never restarts Confab in the middle of a turn.
    static let busyMarker = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Roundtable/busy")   // cache folder keeps the old name (build.sh reads it)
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
    @Published var banner: String?
    /// Every .tex with \documentclass in the project, with the files it uses.
    @Published var documents: [PaperDocument] = []
    /// Documents that compile after an edit turn touches them.
    @Published var compiled: Set<String> = []
    /// Files the models are told to concentrate on.
    @Published var focus: [String] = []
    /// Who talks to whom, per project (edited in the graph column).
    @Published var graph = InteractionGraph.load() {
        didSet { if !Orchestrator.headless && graph != oldValue { graph.save(for: repo) } }
    }
    /// Set by the window: how to open another project (in place when this window is empty,
    /// otherwise in a new tab).
    var requestOpen: ((URL) -> Void)?
    /// Round summaries for this project (on-device model; never sent to the paid models).
    let summarizer = Summarizer()
    /// Arrows along which work is in flight (drawn animated in the graph pane).
    @Published var liveEdges: Set<InteractionGraph.Edge> = []

    /// Presets use the models in the graph, or the seated models (setup and Settings) if fewer
    /// than two are there, so a preset never adds a model that was not set up.
    var presetModels: [Speaker] {
        let on = Speaker.agents.filter { graph.contains($0) }
        if on.count >= 2 { return on }
        let seated = Speaker.agents.filter { Prefs.enabled($0) || graph.contains($0) }
        return seated.isEmpty ? on : seated
    }

    /// Rebuilds the graph from a preset (block positions come from the preset).
    func applyPreset(_ p: InteractionGraph.Preset) {
        graph = InteractionGraph.make(p, models: presetModels)
    }

    private var currentProcs: [StreamingProcess] = []
    private var currentLocals: [InProcessAgent] = []
    private var stopRequested = false

    /// One orchestrator per window, for the project at `project` (nil: an empty window).
    init(project: String? = nil) {
        Orchestrator.live.append(WeakOrchestrator(self))
        if let p = project, FileManager.default.fileExists(atPath: p) {
            Task { await open(URL(fileURLWithPath: p)) }
        }
    }

    // MARK: Project

    static func choosePaperFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Open Paper"
        panel.message = "Choose the folder of your paper (a git clone of the Overleaf project)."
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Open Paper: in this window if it is empty, otherwise in a new tab.
    func chooseProject() {
        guard let url = Orchestrator.choosePaperFolder() else { return }
        if let requestOpen { requestOpen(url) } else { Task { await open(url) } }
    }

    func open(_ url: URL) async {
        // One project, one window: two orchestrators on one folder would undo each other's edits.
        if let other = Orchestrator.showing(url.path), other !== self {
            duplicateOf = other.repo?.path ?? url.path
            return
        }
        duplicateOf = nil
        repo = url
        summarizer.setProject(url)
        if !Orchestrator.headless {
            Prefs.lastProject = url.path
            Prefs.noteRecent(url.path)
        }
        graph = InteractionGraph.load(for: url)
        // From now on the project keeps its own copy of the graph, even if it is never edited.
        if !Orchestrator.headless { graph.save(for: url) }
        messages = DiscussionFile(repo: url).load()
        // ROUNDTABLE_TEST_LIVE: add a reply still being written to the last round (layout checks).
        if !(ProcessInfo.processInfo.environment["ROUNDTABLE_TEST_LIVE"] ?? "").isEmpty {
            messages.append(ChatMessage(speaker: .claude, name: "Claude", date: Date(), mode: .discuss,
                                        text: "I am checking the bound for $M_-$ against equation (4), and", activity: "Reading main.tex",
                                        isStreaming: true))
        }
        focus = Prefs.focusFiles(url)
        scanDocuments()
        let top = await runCommand("git", ["rev-parse", "--show-toplevel"], cwd: url)
        let topPath = top.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let home = Orchestrator.key(FileManager.default.homeDirectoryForCurrentUser.path)
        let topKey = Orchestrator.key(topPath)
        if top.ok && Orchestrator.key(url.path) == topKey && (topKey == home || home.hasPrefix(topKey.hasSuffix("/") ? topKey : topKey + "/")) {
            // The home folder's repository, or one that contains the home folder: never commit or push there.
            isGitRepo = false
            workTree = Orchestrator.key(topPath)
            banner = "This is your home folder, which is a git repository. Edits will not be committed or pushed here; keep the paper in a repository of its own."
        } else if top.ok && Orchestrator.key(topPath) != Orchestrator.key(url.path) {
            // A folder inside a larger repository (for example the home folder): committing or
            // pushing there would touch the whole repository, so edits are not committed.
            isGitRepo = false
            workTree = Orchestrator.key(topPath)   // still guarded against a window on the root
            banner = "This folder is inside the git repository at \((topPath as NSString).abbreviatingWithTildeInPath). Edits will not be committed; open the repository's root folder to commit them."
        } else if top.ok {
            isGitRepo = true
            workTree = Orchestrator.key(topPath)
            await refreshBranch()
            await pull(quiet: true)
        } else {
            isGitRepo = false
            workTree = nil
            banner = "This folder is not a git repository. Edits will not be committed."
        }
    }

    /// Finds the project's documents and which of them compile. The first time, only the old
    /// main file (or main.tex, or the first document) compiles.
    func scanDocuments() {
        guard let repo else { return }
        documents = ProjectScan.documents(in: repo)
        let paths = documents.map(\.path)
        if let saved = Prefs.compiledDocuments(repo) {
            compiled = Set(saved).intersection(paths)
        } else {
            let legacy = Prefs.legacyMainTex(repo)
            let first = paths.first { $0 == legacy } ?? paths.first { $0 == "main.tex" } ?? paths.first
            compiled = Set([first].compactMap { $0 })
            // Save the default at once, so a later rescan (after a turn adds a document) cannot
            // move it. An empty default is not saved: the first document to appear gets it.
            if !compiled.isEmpty && !Orchestrator.headless { Prefs.setCompiledDocuments(compiled.sorted(), repo) }
        }
        let files = Workspace.files(repo)
        let present = Set(files)
        focus = focus.filter { present.contains($0) }
        focusCandidates = files.filter { ProjectScan.focusExts.contains(($0 as NSString).pathExtension.lowercased()) }
            .filter { $0 != DiscussionFile.fileName }
    }

    func setCompiled(_ path: String, _ on: Bool) {
        guard let repo else { return }
        if on { compiled.insert(path) } else { compiled.remove(path) }
        if !Orchestrator.headless { Prefs.setCompiledDocuments(compiled.sorted(), repo) }
    }

    func toggleFocus(_ path: String) {
        guard let repo else { return }
        if focus.contains(path) { focus.removeAll { $0 == path } } else { focus.append(path) }
        if !Orchestrator.headless { Prefs.setFocusFiles(focus, repo) }
    }

    /// Files that can be marked as focus: the project's text files (updated by scanDocuments).
    @Published private(set) var focusCandidates: [String] = []

    /// The window is closing: stop any run. The orchestrator stays registered until its last
    /// turn has finished, so the project cannot be reopened on top of it meanwhile.
    func shutdown() {
        windowClosed = true
        requestOpen = nil
        if running { stop() }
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

    /// The seats' names for @mentions and briefs: current names, the local model's earlier
    /// names and "Qwen" (its name before names were set), longest first so that a longer name
    /// wins over a shorter one it starts with.
    @MainActor static func nameAlternation() -> String {
        var seen = Set<String>()
        return (Speaker.agents.map(\.agentName) + Prefs.localNameHistory + ["Qwen"])
            .filter { seen.insert($0.lowercased()).inserted }
            .sorted { $0.count > $1.count }
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: "|")
    }
    @MainActor private static var regexCache: [String: NSRegularExpression] = [:]
    @MainActor private static func cached(_ pattern: String, _ options: NSRegularExpression.Options) -> NSRegularExpression {
        if let r = regexCache[pattern] { return r }
        let r = try! NSRegularExpression(pattern: pattern, options: options)
        regexCache[pattern] = r
        return r
    }

    /// "@Name", "@all" or "@everyone". A name ends where no letter, digit, underscore or hyphen
    /// follows, so "@GPT-OSS" is not a mention of GPT.
    @MainActor static var mentionRegex: NSRegularExpression {
        cached(#"@("# + nameAlternation() + #"|all|everyone)(?![\w-])"#, [.caseInsensitive])
    }

    static func mentions(in text: String) -> [String] {
        let ns = text as NSString
        return mentionRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 1)).lowercased() }
    }

    /// Models @mentioned in a text, in order, without repeats.
    static func mentionedModels(_ text: String) -> [Speaker] {
        var out: [Speaker] = []
        for m in mentions(in: text) {
            let s = Speaker.from(name: m)
            if s.isAgent && !out.contains(s) { out.append(s) }
        }
        return out
    }

    /// Posts the message and starts a run. Returns false, posting nothing, when it cannot run.
    @discardableResult
    func send(_ raw: String, mode: TurnMode) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, repo != nil, !running else { return false }
        if workTreeBusy {
            banner = "Another window is running in this repository. Your message was kept; send it when that finishes."
            return false
        }
        post(ChatMessage(speaker: .human, name: Prefs.humanName, date: Date(), text: text))

        let kids = graph.youChildren
        guard !kids.isEmpty else {
            system("No model is connected to You. Open the interaction graph and draw an arrow from You to a model.", error: true)
            return true
        }
        var recipients = kids
        let ms = Orchestrator.mentions(in: text)
        if !ms.isEmpty && !ms.contains("all") && !ms.contains("everyone") {
            let named = Orchestrator.mentionedModels(text)
            let picked = kids.filter { named.contains($0) }
            if !picked.isEmpty { recipients = picked }
            let outside = named.filter { !kids.contains($0) }
            if !outside.isEmpty {
                system("\(joinNames(outside.map(\.agentName))) \(outside.count == 1 ? "is" : "are") not connected to You in the interaction graph, so the message went to \(joinNames(recipients.map(\.agentName))).")
            }
        }
        startRun(mode) { await self.runGroup(recipients, from: .human, parallel: false) }
        return true
    }

    /// Let the models continue without a new message from the human: send the latest
    /// unanswered briefs, else give a turn to the peers last @mentioned, else ask the
    /// models connected to You again.
    func continueDiscussion() {
        guard !running, repo != nil else { return }
        let g = graph
        let kids = g.youChildren
        guard !kids.isEmpty else {
            system("No model is connected to You. Open the interaction graph and draw an arrow from You to a model.", error: true)
            return
        }
        startRun(.discuss) {
            if let i = self.messages.lastIndex(where: { $0.speaker.isAgent && !$0.isError && !$0.isStreaming }) {
                let x = self.messages[i].speaker
                let text = self.messages[i].text
                if g.reachable.contains(x) {
                    let answered = Set(self.messages[(i + 1)...].filter { !$0.isError }.map(\.speaker))
                    let pending = Orchestrator.briefs(in: text)
                        .filter { g.helpers(of: x).contains($0.0) && !answered.contains($0.0) }
                    if !pending.isEmpty {
                        await self.runModel(x, from: g.origin(of: x), parallel: false, resume: pending)
                        return
                    }
                    let named = Orchestrator.mentionedModels(text).filter { g.peers(of: x).contains($0) }
                    if !named.isEmpty {
                        await self.runDiscussion(named, from: g.origin(of: named[0]), parallel: false, mentionedBy: x)
                        return
                    }
                }
            }
            let last = self.messages.last(where: { $0.speaker.isAgent })?.speaker
            let next = kids.count > 1 ? kids.filter { $0 != last } : kids
            await self.runGroup(next, from: .human, parallel: false)
        }
    }

    func stop() {
        stopRequested = true
        queue.removeAll()
        currentProcs.forEach { $0.cancel() }
        currentLocals.forEach { $0.cancel() }
    }

    // MARK: Interaction graph scheduler

    /// What one turn knows about its place in the graph.
    struct TurnContext {
        enum Phase { case first, combine }
        var from: Speaker              // .human, or the model whose brief this answers
        var mentionedBy: Speaker? = nil
        var phase: Phase = .first
        var helpers: [Speaker] = []    // models this one may brief now
        var peers: [Speaker] = []      // models it shares the conversation with
        var combining: [Speaker] = []  // helpers whose replies it is combining
    }

    nonisolated static let maxTurnsPerRun = 60
    private var runGraph = InteractionGraph(nodes: [], edges: [], editor: nil)
    private var runMode: TurnMode = .discuss
    private var turnsThisRun = 0
    private var turnLimitHit = false
    private var activeModels: Set<Speaker> = []
    private var halted: Bool { stopRequested || turnLimitHit }

    /// Freezes the graph for this run and runs `body`; the graph can be edited meanwhile.
    private func startRun(_ mode: TurnMode, _ body: @escaping @MainActor () async -> Void) {
        if workTreeBusy {
            banner = "Another window is running in this repository. Wait for it to finish."
            return
        }
        holdTree()
        running = true
        stopRequested = false
        reloadIfChangedOutside()
        runGraph = graph
        runMode = mode
        turnsThisRun = 0
        turnLimitHit = false
        activeModels = []
        simMentioned = []
        if mode == .edit {
            if let e = runGraph.editor, runGraph.reachable.contains(e) {} else {
                system("No model connected to You may edit files, so this message runs as Discuss. In the interaction graph, select a block and tick May edit files.")
                runMode = .discuss
            }
        }
        Task { @MainActor in
            if let repo = self.repo { await Workspace.preparePDFs(repo) }
            await body()
            if self.stopRequested { self.system("Stopped by \(Prefs.humanName).") }
            self.releaseTree()
            self.scanDocuments()   // files may have changed during the run (and the Focus list)
            // Summarize the round that just finished, in the background.
            if let last = Round.split(self.messages).last { self.summarizer.request(last.replies) }
            self.queue.removeAll()
            self.liveEdges.removeAll()
            self.running = false
            for a in Speaker.agents { self.status[a] = nil }
        }
    }

    /// Prompts are built from `messages`, so pick up entries another process (a headless run,
    /// a second window) wrote to DISCUSSION.md. Agent errors are never written to the file;
    /// they are dropped from the view when this reloads.
    private func reloadIfChangedOutside() {
        guard let repo else { return }
        let onFile = DiscussionFile(repo: repo).load()
        let inMemory = messages.filter { !$0.isStreaming && !($0.speaker.isAgent && $0.isError) }
        if onFile.count != inMemory.count { messages = onFile }
    }

    private func enqueue(_ s: [Speaker]) { for a in s where !queue.contains(a) { queue.append(a) } }
    private func dequeue(_ s: Speaker) { queue.removeAll { $0 == s } }

    /// Models handed the same task by `from`. Models joined by two-way arrows take turns and
    /// see each other; separate groups work at the same time.
    private func runGroup(_ members: [Speaker], from: Speaker, parallel: Bool) async {
        let gs = runGraph.groups(members)
        if gs.count == 1 {
            await runDiscussion(gs[0], from: from, parallel: parallel)
            return
        }
        await withTaskGroup(of: Void.self) { group in
            for g in gs {
                group.addTask { @MainActor in await self.runDiscussion(g, from: from, parallel: true) }
            }
        }
    }

    /// Members take turns in order. A member's @mention of a peer (two-way arrow) gives that
    /// peer a turn next, up to the rounds limit.
    private func runDiscussion(_ members: [Speaker], from: Speaker, parallel: Bool,
                               mentionedBy first: Speaker? = nil) async {
        var pending: [(Speaker, Speaker?)] = members.map { ($0, first) }
        var budget = Prefs.roundLimit   // nil: no limit
        var warned = false
        enqueue(members)
        while !pending.isEmpty && !halted {
            let (x, by) = pending.removeFirst()
            dequeue(x)
            let edge = InteractionGraph.Edge(from: by ?? from, to: x)
            let lit = runGraph.has(edge.from, edge.to)
            if lit { liveEdges.insert(edge) }
            let reply = await runModel(x, from: from, parallel: parallel, mentionedBy: by)
            if lit { liveEdges.remove(edge) }
            guard let said = reply, !halted else { continue }
            for p in Orchestrator.mentionedModels(said)
            where p != x && runGraph.mutual(x, p) && !pending.contains(where: { $0.0 == p }) && !activeModels.contains(p) {
                if let b = budget, b <= 0 {
                    if !warned {
                        system("Follow-up limit (\(Prefs.roundLimit ?? 0)) reached; \(p.agentName) was not given another turn. Press Continue or raise Rounds.")
                        warned = true
                    }
                    break
                }
                budget = budget.map { $0 - 1 }
                pending.append((p, x))
                enqueue([p])
            }
        }
        for (p, _) in pending { dequeue(p) }
    }

    /// One model's turn. If it briefs models it points to one way, they work (in parallel
    /// when they do not share a conversation) and it then combines their replies, for up
    /// to the rounds limit. Returns everything it wrote, or nil if it failed.
    @discardableResult
    private func runModel(_ x: Speaker, from: Speaker, parallel: Bool, mentionedBy: Speaker? = nil,
                          resume: [(Speaker, String)]? = nil) async -> String? {
        guard !activeModels.contains(x), !halted, let repo else { return nil }
        activeModels.insert(x)
        defer { activeModels.remove(x) }
        let g = runGraph
        let mode: TurnMode = (runMode == .edit && g.editor == x) ? .edit : .discuss
        let helpers = g.helpers(of: x)
        let rounds = Prefs.roundLimit   // nil: no limit
        var said = ""
        var phase = TurnContext.Phase.first
        var combining: [Speaker] = []
        var briefRounds = 0
        var resume = resume
        while !halted {
            var briefsNow: [(Speaker, String)] = []
            if let r = resume {
                briefsNow = r      // Continue: x already wrote these briefs
                resume = nil
            } else {
                guard turnsThisRun < Orchestrator.maxTurnsPerRun else {
                    system("This message reached the backstop of \(Orchestrator.maxTurnsPerRun) turns; stopping here. Press Continue to go on.")
                    turnLimitHit = true
                    break
                }
                turnsThisRun += 1
                let ctx = TurnContext(from: from, mentionedBy: phase == .first ? mentionedBy : nil, phase: phase,
                                      helpers: helpers.filter { !activeModels.contains($0) },
                                      peers: g.peers(of: x), combining: combining)
                guard let reply = await takeTurn(x, mode: mode, prompt: turnPrompt(x, ctx, mode: mode, repo: repo),
                                                 trackGit: !parallel || mode == .edit, sim: ctx) else { break }
                said += reply + "\n\n"
                if ctx.helpers.isEmpty { break }
                // After helpers reply, only explicit "@Name:" sections count as new briefs.
                briefsNow = Orchestrator.briefs(in: reply, strict: phase == .combine)
            }
            var assigned: [Speaker] = []
            for (w, _) in briefsNow where w != x && w != from && !assigned.contains(w) {
                if helpers.contains(w) {
                    if activeModels.contains(w) {
                        system("\(w.agentName) is waiting on its own briefs, so \(x.agentName)'s brief to it was not sent.")
                    } else {
                        assigned.append(w)
                    }
                } else if !g.peers(of: x).contains(w) {
                    system("\(x.agentName) briefed \(w.agentName), but the interaction graph has no arrow from \(x.agentName) to \(w.agentName); that brief was not sent.")
                }
            }
            if assigned.isEmpty { break }
            if let rounds, briefRounds >= rounds {
                system("Round limit (\(rounds)) reached; \(x.agentName)'s new briefs were not sent. Press Continue or raise Rounds.")
                break
            }
            briefRounds += 1
            await runGroup(assigned, from: x, parallel: parallel || assigned.count > 1)
            combining = assigned
            phase = .combine
        }
        return said.isEmpty ? nil : said
    }

    // MARK: Prompts

    private func transcriptBudget(_ agent: Speaker) -> Int {
        // Gemini via Antigravity also carries the paper (up to 40% of its budget).
        agent == .gemini && Prefs.geminiViaAntigravity ? Prefs.promptChars(agent) * 3 / 5 : Prefs.promptChars(agent)
    }

    /// "@Name:" at the start of a line, for the seats' names (the local model's name is a
    /// setting). Built once per set of names.
    @MainActor static func briefRegex(strict: Bool) -> NSRegularExpression {
        let names = nameAlternation()
        let pattern = strict ? #"^[ \t>*_-]*@("# + names + #")[*_]*[ \t]*:"#
                             : #"^[ \t>*_-]*@("# + names + #")(?![\w-])[*_]*[ \t]*:?"#
        return cached(pattern, [.anchorsMatchLines, .caseInsensitive])
    }

    /// Sections of a message that start with "@Name:" on their own line, keyed by model.
    static func briefs(in text: String, strict: Bool = false) -> [(Speaker, String)] {
        let ns = text as NSString
        let ms = briefRegex(strict: strict).matches(in: text, range: NSRange(location: 0, length: ns.length))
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

    /// One prompt for every turn; the graph decides what the model is told and what it sees.
    private func turnPrompt(_ x: Speaker, _ c: TurnContext, mode: TurnMode, repo: URL) -> String {
        let human = Prefs.humanName
        let docs = documents.map(\.path)
        let built = docs.filter { compiled.contains($0) }
        var main = ""
        if docs.count == 1 {
            main = "The document is \(docs[0]). "
        } else if !docs.isEmpty {
            main = "The project's documents are \(joinNames(docs))"
            main += built.isEmpty ? ". " : "; \(joinNames(built)) \(built.count == 1 ? "is" : "are") compiled after edits. "
        }
        if !focus.isEmpty {
            main += "\(human) asked the group to concentrate on \(joinNames(focus)); read other files when you need them. "
        }
        var setup: [String] = []
        if c.from == .human {
            setup.append("- \(human)'s latest message is for you. Address \(human) as @\(human).")
        } else {
            let b = c.from.agentName
            setup.append("- \(b) briefed you; the briefs addressed to you are in the conversation below. Answer \(b)'s latest brief thoroughly and precisely, pointing to file and line numbers, and start your reply with \"@\(b)\". Say plainly what you checked and what you could not verify.")
        }
        if let m = c.mentionedBy {
            setup.append("- \(m.agentName) @mentioned you. Reply to what \(m.agentName) asked of you.")
        }
        if !c.peers.isEmpty {
            let p = c.peers.map(\.agentName)
            let who = p.count == 1 ? p[0] : "one of them (for example @\(p[0]))"
            setup.append("- You share this conversation with \(joinNames(p)): you see each other's messages. @mention \(p.count == 1 ? "@" : "")\(who) only when you want them to answer or check something; that gives them a turn after yours.")
        }
        if !c.helpers.isEmpty {
            let h = c.helpers.map(\.agentName)
            let editing = runMode == .edit ? runGraph.editor.flatMap { c.helpers.contains($0) ? $0 : nil } : nil
            var s = "- You can delegate to \(joinNames(h)). To assign work, start a section on its own line with \"@Name:\" (for example \"@\(h[0]):\") followed by a self-contained brief: what to check or produce, which file and lines, and what to report back. "
            s += h.count > 1 ? "Briefed models work at the same time" : "\(h[0]) works on its brief"
            s += editing.map { ", and only \($0.agentName) may edit files. " } ?? " and can only read. "
            s += "They see \(human)'s messages and your brief to them, not your other text, so each brief must stand on its own. You get another turn after they reply."
            if mode == .edit { s += " If you delegate, do not edit files in this turn." }
            setup.append(s)
        }
        setup.append("- Be specific and concise; point to file and line or section numbers when you refer to the paper. Do not repeat points already made; build on them, or disagree and say why.")
        setup.append("- The app records your reply in DISCUSSION.md; do not edit that file.")

        let task: String
        if c.phase == .combine {
            let to = c.from == .human ? human : c.from.agentName
            task = """
            \(joinNames(c.combining.map(\.agentName))) replied to your briefs (their replies are the latest messages above). Write your reply to \(to): \
            say where they agree, where they disagree and who is right, and what you recommend. Check a claim yourself before relying on it. \
            If something still needs checking, you may write new briefs in the same "@Name:" format instead; otherwise write no briefs.
            """
        } else if !c.helpers.isEmpty {
            task = "It is your turn, \(x.agentName). Decide whether to delegate. If the request needs no help, answer directly and write no briefs."
        } else if c.from.isAgent && c.mentionedBy == nil {
            task = "It is your turn, \(x.agentName). Answer \(c.from.agentName)'s latest brief."
        } else {
            task = "It is your turn, \(x.agentName). Reply to the latest messages, especially anything addressed to you."
        }

        return """
        You are \(x.agentName), one of the AI co-authors working with \(human) (the human lead author) on the LaTeX paper in the current directory, a git clone of an Overleaf project. \
        \(main)\(paperNote(x))

        How the group works:
        \(setup.joined(separator: "\n"))

        Ground rules from \(human):
        \(Prefs.groundRules)

        \(modeRules(mode))

        ===== WHAT YOU CAN SEE OF THE CONVERSATION (DISCUSSION.md) =====
        \(visibleTranscript(for: x, limit: transcriptBudget(x)))
        ===== END OF CONVERSATION =====

        \(task)
        """
    }

    /// What x may see: the human's and the app's messages, its own, everything from models it
    /// has an arrow to, and only the briefs from models that brief it one way.
    private func visibleTranscript(for x: Speaker, limit: Int) -> String {
        let g = runGraph
        var parts: [String] = []
        for m in messages where !m.isStreaming && !m.isError {
            let tag = m.mode == .edit ? " · edit" : ""
            switch m.speaker {
            case .human, .system:
                parts.append("### \(m.name) · \(m.date.stamp)\n\n\(m.text)")
            case x:
                parts.append("### \(m.name) (you) · \(m.date.stamp)\(tag)\n\n\(m.text)")
            case let y where g.has(x, y):
                parts.append("### \(m.name) · \(m.date.stamp)\(tag)\n\n\(m.text)")
            case let y where g.has(y, x):
                let mine = Orchestrator.briefs(in: m.text).filter { $0.0 == x }.map { "@\(x.agentName): \($0.1)" }
                if !mine.isEmpty {
                    parts.append("### \(m.name) (brief to you) · \(m.date.stamp)\n\n" + mine.joined(separator: "\n\n"))
                }
            default:
                break
            }
        }
        var text = parts.joined(separator: "\n\n")
        if text.count > limit {
            let tail = String(text.suffix(limit))
            let cut = tail.range(of: "\n### ").map { String(tail[$0.lowerBound...]) } ?? tail
            text = "[Earlier messages omitted for length; the full thread is in DISCUSSION.md.]\n" + cut
        }
        return text.isEmpty ? "(Nothing yet.)" : text
    }

    // MARK: Simulation (headless --simulate: scripted replies, no models are called)

    static var simulate = false
    private var simMentioned: Set<String> = []
    private var simCount = 0

    private func simulatedReply(_ x: Speaker, _ c: TurnContext) -> String {
        var s: String
        if c.phase == .first && !c.helpers.isEmpty {
            s = "\(x.agentName) delegates.\n\n" + c.helpers.map { "@\($0.agentName): check one item for \(x.agentName)." }.joined(separator: "\n\n")
        } else if c.phase == .combine {
            s = "\(x.agentName) combines the replies of \(joinNames(c.combining.map(\.agentName)))."
        } else if c.from.isAgent {
            s = "@\(c.from.agentName) \(x.agentName) checked it."
        } else {
            s = "\(x.agentName) answers."
        }
        if c.phase == .combine || c.helpers.isEmpty,
           let p = c.peers.first(where: { !simMentioned.contains("\(x.rawValue)>\($0.rawValue)") }) {
            simMentioned.insert("\(x.rawValue)>\(p.rawValue)")
            s += " @\(p.agentName) please check."
        }
        return s
    }

    /// Runs one agent turn. Returns the reply text, or nil on error/stop.
    private func takeTurn(_ agent: Speaker, mode: TurnMode, prompt: String,
                          trackGit: Bool = true, sim: TurnContext? = nil) async -> String? {
        guard let repo else { return nil }
        if Orchestrator.simulate, let sim {
            simCount += 1
            if let dir = ProcessInfo.processInfo.environment["ROUNDTABLE_SIM_DIR"] {
                try? prompt.write(toFile: "\(dir)/\(String(format: "%02d", simCount))-\(agent.agentName).txt",
                                  atomically: true, encoding: .utf8)
            }
            let reply = simulatedReply(agent, sim)
            post(ChatMessage(speaker: agent, name: agent.agentName, date: Date(), mode: mode, text: reply))
            return reply
        }
        await Workspace.preparePDFs(repo)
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
        // Look the message up by id: the array can be replaced while the turn runs (a reload),
        // and a stored position would then point past the end or at another message.
        let liveID = live.id
        let hint = messages.count - 1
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
                guard let self else { return }
                parser.consume(line)
                guard let i = self.messageIndex(liveID, hint: hint) else { return }
                self.messages[i].text = parser.liveText
                self.messages[i].activity = parser.activity
                if let a = parser.activity { self.status[agent] = a }
            }
            currentProcs.removeAll { $0 === proc }
            cancelled = proc.wasCancelled
        } else {
            let local: InProcessAgent = agent == .local ? LocalAgent() : AntigravityAgent()
            parser = local
            currentLocals.append(local)
            await local.run(prompt: prompt, mode: mode, repo: repo) { [weak self] in
                guard let self, let i = self.messageIndex(liveID, hint: hint) else { return }
                self.messages[i].text = local.liveText
                self.messages[i].activity = local.activity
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

        let at = messageIndex(liveID, hint: hint)
        if let at { live = messages[at] }
        live.text = reply
        live.isStreaming = false
        live.activity = nil
        live.isError = failed
        if let at { messages[at] = live } else { messages.append(live) }
        // Errors are shown but not written to DISCUSSION.md, so other models do not read them.
        if !failed {
            DiscussionFile(repo: repo).append(live)
            // Summarize this reply now, while the next model takes its turn.
            summarizer.request([live])
        }

        if isGitRepo && trackGit {
            await afterTurn(agent: agent, mode: mode, before: before, reply: reply)
        }
        return failed ? nil : reply
    }

    /// Where the message with `id` is now; `hint` is where it was put.
    private func messageIndex(_ id: ChatMessage.ID, hint: Int) -> Int? {
        if hint < messages.count, messages[hint].id == id { return hint }
        return messages.lastIndex { $0.id == id }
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
        case .gpt: return "Install Codex (`npm install -g @openai/codex` or `brew install codex`), then run `codex login`."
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

        // Edit turn: compile the documents the changed files belong to, then commit exactly the
        // files this turn touched.
        let beforeDocs = documents
        scanDocuments()   // the turn may have added an \input or a document
        var notes: [String] = []
        var compileFailed = false
        // Files a document used before the turn count too: deleting a figure must recompile.
        let merged = documents.map { d -> PaperDocument in
            let old = beforeDocs.first { $0.path == d.path }?.uses ?? []
            return PaperDocument(path: d.path, uses: Array(Set(d.uses).union(old)).sorted())
        }
        let pick = ProjectScan.toCompile(changed: all, documents: merged, checked: compiled)
        if pick.fallback && !pick.compile.isEmpty {
            notes.append("A changed file is not used by any document I could trace, so every checked document compiles.")
        }
        for doc in pick.compile {
            let (ok, note) = await compile(doc)
            if !ok { compileFailed = true }
            notes.append(note)
        }
        if !pick.skipped.isEmpty {
            notes.append("Not compiled (unchecked in Documents): \(joinNames(pick.skipped)).")
        }
        if pick.compile.isEmpty && pick.skipped.isEmpty && pick.fallback {
            notes.append("A changed file is not used by any document I could trace, and no document is checked, so nothing was compiled.")
        }
        let compileNote = notes.joined(separator: "\n")
        _ = await runCommand("git", ["add", "-A", "--"] + all, cwd: repo)
        let firstLine = reply.split(separator: "\n").first.map(String.init) ?? "edits"
        let subject = "\(agent.agentName): \(firstLine.prefix(60))" + (compileFailed ? " [compile failed]" : "")
        let email = "\(agent.rawValue)@confab.local"
        let commit = await runCommand("git", ["commit", "-m", subject, "--author", "\(agent.agentName) (Confab) <\(email)>", "--"] + all, cwd: repo)
        if commit.ok {
            let sha = await runCommand("git", ["rev-parse", "--short", "HEAD"], cwd: repo)
                .stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let files = all.joined(separator: ", ")
            system("\(compileNote)\nCommitted \(sha) by \(agent.agentName): \(files).", error: compileFailed, sha: sha)
        } else {
            system("\(compileNote)\nCould not commit \(agent.agentName)'s edits: \(commit.stderr.prefix(400))", error: true)
        }
    }

    private func compile(_ doc: String) async -> (Bool, String) {
        guard let repo else { return (true, "") }
        // One build folder per document, so documents with the same file name do not collide.
        let outDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Roundtable/build/" + SHA256.hash(data: Data(repo.path.utf8))
                .prefix(8).map { String(format: "%02x", $0) }.joined())
            .appendingPathComponent(doc.replacingOccurrences(of: "/", with: "__"))
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        // \include{dir/file} writes dir/file.aux under the output folder; create those folders.
        // The name may be written relative to the document's folder or to the project root, so
        // create the folder under both readings.
        let docDir = (doc as NSString).deletingLastPathComponent
        for used in documents.first(where: { $0.path == doc })?.uses ?? [] {
            let dir = (used as NSString).deletingLastPathComponent
            guard !dir.isEmpty else { continue }
            var dirs = [dir]
            if !docDir.isEmpty, dir.hasPrefix(docDir + "/") { dirs.append(String(dir.dropFirst(docDir.count + 1))) }
            for d in dirs { try? FileManager.default.createDirectory(at: outDir.appendingPathComponent(d), withIntermediateDirectories: true) }
        }
        // Compile in the document's own folder (-cd), as LaTeX resolves \input there, and keep
        // the project root on the search path for paths written relative to it.
        var env = Shell.environment()
        let sep = ":"
        env["TEXINPUTS"] = "." + sep + repo.path + sep + (env["TEXINPUTS"] ?? "")
        env["BIBINPUTS"] = "." + sep + repo.path + sep + (env["BIBINPUTS"] ?? "")
        env["BSTINPUTS"] = "." + sep + repo.path + sep + (env["BSTINPUTS"] ?? "")
        // $bibtex_fudge=0: latexmk otherwise runs bibtex inside the output folder, where a
        // bibliography named with ../ cannot be found.
        let r = await runCommand("latexmk", ["-cd", "-e", "$bibtex_fudge=0", "-pdf", "-interaction=nonstopmode", "-halt-on-error",
                                             "-file-line-error", "-outdir=\(outDir.path)", doc],
                                 cwd: repo, timeout: 180, env: env)
        let mainTex = doc
        let log = (try? String(contentsOf: outDir.appendingPathComponent(
            (mainTex as NSString).lastPathComponent.replacingOccurrences(of: ".tex", with: ".log")), encoding: .utf8)) ?? r.stdout
        let undefined = log.split(separator: "\n").filter {
            $0.contains("undefined on input line") || $0.contains("There were undefined")
        }.prefix(6).map { "  " + $0 }
        if r.ok {
            var note = "Compile OK (\(mainTex))."
            // \include of a missing file is not an error for LaTeX, but the section is gone.
            let missing = log.split(separator: "\n").filter { $0.hasPrefix("No file ") && $0.hasSuffix(".tex.") }.prefix(6)
            if !missing.isEmpty { note += " Missing included files: " + missing.map { String($0.dropFirst(8).dropLast()) }.joined(separator: ", ") + "." }
            if !undefined.isEmpty { note += " Undefined references or citations:\n" + undefined.joined(separator: "\n") }
            return (true, note)
        }
        let errs = log.split(separator: "\n").filter { $0.hasPrefix("!") || $0.contains(".tex:") && $0.contains(":") }
            .prefix(8).map { "  " + $0 }
        let detail = errs.isEmpty ? String((r.stdout + r.stderr).suffix(600)) : errs.joined(separator: "\n")
        return (false, "Compile FAILED (\(mainTex)):\n\(detail)")
    }

    func revert(_ sha: String) {
        guard let repo, !running, isGitRepo else { return }
        if workTreeBusy { banner = "Another window is running in this repository; revert after it finishes."; return }
        holdTree()
        Task {
            defer { self.releaseTree() }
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
        if workTreeBusy {
            if !quiet { banner = "Another window is running in this repository; pull after it finishes." }
            return
        }
        holdTree()
        defer { releaseTree() }
        let hasUpstream = await runCommand("git", ["rev-parse", "--abbrev-ref", "@{u}"], cwd: repo).ok
        guard hasUpstream else {
            if !quiet { banner = "No upstream branch; nothing to pull." }
            return
        }
        let r = await runCommand("git", ["pull", "--rebase", "--autostash"], cwd: repo, timeout: 90)
        if r.ok {
            banner = quiet ? nil : "Pulled from Overleaf."
            messages = DiscussionFile(repo: repo).load()
            scanDocuments()
        } else {
            banner = "Pull failed: \(r.stderr.prefix(300))"
        }
    }

    func syncAndPush() {
        guard let repo, isGitRepo, !running else { return }
        if workTreeBusy { banner = "Another window is running in this repository; sync after it finishes."; return }
        holdTree()
        Task {
            defer { self.releaseTree() }
            // 1. Commit the discussion.
            let dirty = await runCommand("git", ["status", "--porcelain", "--", DiscussionFile.fileName], cwd: repo)
            if !dirty.stdout.isEmpty {
                _ = await runCommand("git", ["add", "--", DiscussionFile.fileName], cwd: repo)
                _ = await runCommand("git", ["commit", "-m", "Confab: discussion", "--", DiscussionFile.fileName], cwd: repo)
            }
            // 2. Pull --rebase (Overleaf autosaves create remote commits).
            await pull(quiet: true)
            if let b = banner, b.hasPrefix("Pull failed") { return }
            // 3. Confirm, then push.
            let ahead = await runCommand("git", ["log", "--oneline", "@{u}..HEAD"], cwd: repo)
            let lines = ahead.stdout.split(separator: "\n")
            guard ahead.ok, !lines.isEmpty else { banner = "Nothing to push."; return }
            let alert = NSAlert()
            alert.messageText = "Push \(lines.count) commit\(lines.count == 1 ? "" : "s") of \(repo.lastPathComponent) to Overleaf?"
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
