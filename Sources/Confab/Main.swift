import Foundation
import SwiftUI
import AppKit

/// Entry point. `Confab --headless <repo> <discuss|edit> "<message>"` runs one exchange
/// without the window and prints the chat (used for testing).
@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--qwen-probe") {
            Task { print(await LocalAgent.probe()); exit(0) }
            RunLoop.main.run()
        }
        if args.contains("--check-summaries") {
            // The name backstop: a summary that opens with the wrong model's name is fixed at
            // sentence starts; other models named inside sentences are left alone.
            let cases: [(String, String, String)] = [
                ("Claude found the bound. Claude checked line 4.", "Qwen", "Qwen found the bound. Qwen checked line 4."),
                ("Qwen found that Claude checked Y.", "Qwen", "Qwen found that Claude checked Y."),
                ("Claude found the bound. Gemini's note is right.", "Qwen", "Qwen found the bound. Gemini's note is right."),
                ("The author found X.", "Gemini", "Gemini found X."),
                ("Claude\u{2019}s check holds. Claude found Y.", "Mistral", "Mistral\u{2019}s check holds. Mistral found Y."),
            ]
            var fails = 0
            for (input, speaker, want) in cases {
                let got = OnDeviceModel.named(input, speaker)
                if got != want { print("FAIL: \(input) [\(speaker)] -> \(got)"); fails += 1 }
            }
            print("summary name check: \(fails) failures")
            exit(fails == 0 ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--resummarize"), i + 1 < args.count {
            // Summarize the replies not written by Claude afresh (no cache), at most 8, and print
            // each with its speaker; for checking that summaries name the right model.
            Task { @MainActor in
                let repo = URL(fileURLWithPath: args[i + 1])
                print("on-device model: \(OnDeviceModel.unavailableReason ?? "available")")
                let replies = DiscussionFile(repo: repo).load().filter { $0.speaker.isAgent && $0.speaker != .claude && !$0.isError }
                for m in replies.suffix(8) {
                    let t = (try? await OnDeviceModel.summarize(m.text, speaker: m.name)) ?? "(failed)"
                    print("[\(m.name)] \(t.prefix(220).replacingOccurrences(of: "\n", with: " "))")
                }
                exit(0)
            }
            RunLoop.main.run()
        }
        if let i = args.firstIndex(of: "--dump-summaries"), i + 1 < args.count {
            // Each reply's cached summary, with the reply's speaker (read only).
            Task { @MainActor in
                let repo = URL(fileURLWithPath: args[i + 1])
                let s = Summarizer()
                s.setProject(repo)
                for m in DiscussionFile(repo: repo).load() where m.speaker.isAgent {
                    let sum = s.summary(for: m)
                    print("[\(m.name) / \(m.speaker.rawValue)] \(sum.method): \(sum.text.prefix(160).replacingOccurrences(of: "\n", with: " "))")
                }
                exit(0)
            }
            RunLoop.main.run()
        }
        if let i = args.firstIndex(of: "--check-tex"), i + 1 < args.count {
            // Typeset every math span in a project's DISCUSSION.md with TeX; report what fell back.
            Task { @MainActor in exit(await MathTeX.selfCheck(repo: URL(fileURLWithPath: args[i + 1])) ? 0 : 1) }
            RunLoop.main.run()
        }
        if let i = args.firstIndex(of: "--summary-ab"), i + 1 < args.count {
            Task { await SummaryAB.run(dir: args[i + 1]); exit(0) }
            RunLoop.main.run()
        }
        if args.contains("--list-models") {
            Task {
                let r = await LocalAgent.listModels()
                print(r.error.map { "ERROR: " + $0 } ?? r.ids.joined(separator: "\n"))
                exit(0)
            }
            RunLoop.main.run()
        }
        if let i = args.firstIndex(of: "--check-math"), i + 1 < args.count {
            // Every math span in a DISCUSSION.md must render verbatim.
            let msgs = DiscussionFile(repo: URL(fileURLWithPath: args[i + 1])).load().map(\.text)
            let (n, spans, fails) = RichText.selfCheck(msgs)
            print("\(n) messages, \(spans) math spans, \(fails.count) failures")
            for f in fails.prefix(10) { print("FAIL: \(f)") }
            exit(fails.isEmpty ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--summarize"), i + 1 < args.count {
            // Print the last rounds of a project's discussion as summaries (cache untouched).
            Task { @MainActor in
                Summarizer.noCache = true
                let repo = URL(fileURLWithPath: args[i + 1])
                let rounds = Round.split(DiscussionFile(repo: repo).load())
                let s = Summarizer()
                s.setProject(repo)
                print("on-device model: \(OnDeviceModel.unavailableReason ?? "available")")
                for r in rounds.suffix(2) {
                    print("\n=== Round: \(r.human.map { String($0.text.prefix(80)) } ?? "(no message from you)")")
                    let directed = r.replies.flatMap({ DirectedLine.lines(in: $0, human: Prefs.humanName) })
                    for d in directed { print("TO YOU (\(d.message.name)): \(d.text.prefix(300))") }
                    for m in r.replies {
                        for u in UnverifiedLine.lines(in: m, skipping: directed.filter { $0.message.id == m.id }.map(\.text)) {
                            print("NOT VERIFIED (\(m.name)): \(u.text.prefix(300))")
                        }
                    }
                    for m in r.replies where !m.isError {
                        var text = OnDeviceModel.firstSentences(m.text, human: Prefs.humanName), how = "first sentences"
                        if OnDeviceModel.unavailableReason == nil {
                            let t0 = Date()
                            if let t = try? await OnDeviceModel.summarize(m.text, speaker: m.name) {
                                text = t; how = String(format: "model, %.1f s, %d chars in", Date().timeIntervalSince(t0), m.text.count)
                            }
                        }
                        print("- \(m.name) [\(how)]: \(text)")
                    }
                }
                exit(0)
            }
            RunLoop.main.run()
        }
        if let i = args.firstIndex(of: "--render-board"), i + 2 < args.count {
            // Draw setup's board for a step offscreen (layout check): --render-board <step> <out.png> [folder]
            let step = args[i + 1], out = args[i + 2], folder = i + 3 < args.count ? args[i + 3] : nil
            Task { @MainActor in
                let m = SetupModel(project: nil, graph: nil)
                for s in [Speaker.claude, .gemini, .mistral] { m.info[s] = SeatInfo(state: .ready, version: "1", detail: "") }
                m.info[.gpt] = SeatInfo(state: .signedOut, version: "1", detail: "")
                m.seats = [.claude, .gemini, .mistral]
                m.rebuildGraph()
                if let folder { m.setFolder(URL(fileURLWithPath: folder)); await m.checkFolder() }
                m.step = step == "paper" ? .paper : step == "table" ? .table : .seats
                let r = ImageRenderer(content: SetupBoard(m: m).frame(width: SetupView.boardWidth, height: SetupView.size.height - 52)
                    .environment(\.colorScheme, .dark))
                r.scale = 2
                if let img = r.nsImage, let t = img.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: out)); print("Wrote \(out)")
                }
                exit(0)
            }
            RunLoop.main.run()
        }
        if args.contains("--check-names") {
            // Seat names, @mentions, the Codex parser and GPT's no-edit rule. Uses this build's own
            // preferences (an unbundled binary has its own domain) and restores the local name.
            MainActor.assumeIsolated {
                let fails = SeatCheck.run()
                print("seat self-check: \(fails.count) failures")
                for f in fails { print("FAIL: \(f)") }
                exit(fails.isEmpty ? 0 : 1)
            }
        }
        if args.contains("--check-docs") {
            let fails = ProjectScan.selfCheck()
            print("documents self-check: \(fails.count) failures")
            for f in fails { print("FAIL: \(f)") }
            exit(fails.isEmpty ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--docs"), i + 1 < args.count {
            // List a project's documents and the files each uses.
            for d in ProjectScan.documents(in: URL(fileURLWithPath: args[i + 1])) {
                print("\(d.path): \(d.uses.isEmpty ? "(no other files)" : d.uses.joined(separator: ", "))")
            }
            exit(0)
        }
        if args.contains("--check-render") {
            let fails = RichText.renderSelfCheck()
            print("render self-check: \(fails.count) failures")
            for f in fails.prefix(20) { print("FAIL: \(f)") }
            exit(fails.isEmpty ? 0 : 1)
        }
        if args.contains("--board-check") {
            var fails: [String] = []
            for p in [InteractionGraph.Preset.round, .lead(.claude), .review] {
                fails += BoardTransform.selfCheck(InteractionGraph.make(p, models: Speaker.agents))
            }
            print("board self-check: \(fails.count) failures")
            for f in fails.prefix(20) { print("FAIL: \(f)") }
            exit(fails.isEmpty ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--headless"), args.count >= i + 4 {
            let repo = URL(fileURLWithPath: args[i + 1])
            let mode = TurnMode(rawValue: args[i + 2]) ?? .discuss
            let message = args[i + 3]
            // Optional: --graph <round|lead|lead:gemini|review|file.json>, --simulate (scripted replies, no models called).
            let simulate = args.contains("--simulate")
            let graphArg = args.firstIndex(of: "--graph").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
            Task { @MainActor in
                Orchestrator.headless = true
                Orchestrator.simulate = simulate
                let o = Orchestrator()
                o.graph = InteractionGraph.load(for: repo)   // the project's graph (headless: never saved)
                if let graphArg {
                    let models = simulate || o.graph.models.count < 2 ? Speaker.agents : o.graph.models
                    guard let g = InteractionGraph.parse(graphArg, models: models) else {
                        print("Unknown --graph \(graphArg)"); exit(2)
                    }
                    o.graph = g
                }
                if let r = args.firstIndex(of: "--render"), r + 1 < args.count {
                    // Draw the graph editor sheet to a PNG (layout check; controls may render as placeholders).
                    let renderer = ImageRenderer(content: GraphCanvas(g: .constant(o.graph), selNode: .constant(nil), selEdge: .constant(nil),
                                                                  hint: .constant(nil), status: [.claude: "reading main.tex"], queued: [.local],
                                                                  liveEdges: Set(o.graph.edges.filter { $0.from == .claude }.prefix(1)), animate: false)
                        .frame(width: 864, height: 594))
                    renderer.scale = 2
                    if let img = renderer.nsImage, let tiff = img.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: args[r + 1]))
                        print("Wrote \(args[r + 1])")
                    } else { print("Render failed") }
                    exit(0)
                }
                if args.contains("--plan") {
                    print(o.graph.plan(rounds: Prefs.roundLimit).map { "- " + $0 }.joined(separator: "\n"))
                    exit(0)
                }
                let override = o.graph
                await o.open(repo)
                // open() loads the project's saved graph; a --graph argument wins over it.
                if graphArg != nil { o.graph = override }
                if message == "--continue" { o.continueDiscussion() } else { o.send(message, mode: mode) }
                try? await Task.sleep(nanoseconds: 500_000_000)
                while o.running || o.messages.last?.speaker == .human { try? await Task.sleep(nanoseconds: 200_000_000) }
                for m in o.messages {
                    print("[\(m.name)\(m.mode == .edit ? " · edit" : "")\(m.isError ? " · ERROR" : "")]\n\(m.text)\n")
                }
                exit(0)
            }
            RunLoop.main.run()
        } else {
            ConfabApp.main()
        }
    }
}

@MainActor enum SeatCheck {
    static func run() -> [String] {
        var fails: [String] = []
        func check(_ ok: Bool, _ what: String) { if !ok { fails.append(what) } }
        // This check writes preferences: only in the unbundled debug build's own domain, never
        // in the installed app's.
        guard Bundle.main.bundleIdentifier == nil else { return ["run --check-names from .build/debug, not the installed app"] }
        let d = UserDefaults.standard
        let domain = ProcessInfo.processInfo.processName
        let snapshot = d.persistentDomain(forName: domain) ?? [:]
        defer { d.setPersistentDomain(snapshot, forName: domain) }
        d.removeObject(forKey: "local.name"); d.removeObject(forKey: "local.nameHistory")
        check(Speaker.from(name: "Qwen") == .local, "Qwen maps to the local seat by default")
        check(Speaker.from(name: "GPT") == .gpt && Speaker.from(name: "gpt") == .gpt, "GPT maps to .gpt")
        check(Speaker.local.agentName == "Qwen", "default local name is Qwen")
        Prefs.setLocalName("Llama")
        check(Speaker.local.agentName == "Llama", "renamed local seat")
        check(Speaker.from(name: "Llama") == .local && Speaker.from(name: "Qwen") == .local, "new and old local names map to .local")
        Prefs.setLocalName("Mixtral")
        check(Speaker.from(name: "Llama") == .local && Speaker.from(name: "Qwen") == .local && Speaker.from(name: "Mixtral") == .local,
              "every earlier local name maps to .local")
        check(Speaker.from(name: "Harsha") == .human, "a person's name maps to .human")
        let b = Orchestrator.briefs(in: "Intro.\n@Mixtral: check eq. 3\n@GPT: read Sec. 2\n@Llama: old name\n@Claude: fix it", strict: true)
        check(b.map(\.0) == [.local, .gpt, .local, .claude], "briefs parse current, GPT and old names: \(b.map(\.0))")
        check(Prefs.isReservedName("gpt", forLocal: true) && Prefs.isReservedName("Claude", forLocal: false), "reserved names")
        check(Prefs.isReservedName("Qwen", forLocal: false) && Prefs.isReservedName("Llama", forLocal: false)
              && Prefs.isReservedName("mixtral", forLocal: false), "a person cannot take any local name, old or new")
        check(!Prefs.isValidLocalName("GPT-OSS") && !Prefs.isValidLocalName("two words") && Prefs.isValidLocalName("Llama3"), "local name is one word of letters and digits")
        check(Orchestrator.mentions(in: "@GPT, please check; @Mixtral too") == ["gpt", "mixtral"], "mentions of GPT and the local name")
        check(Orchestrator.mentions(in: "@Llama: old name") == ["llama"], "an old local name is a mention")
        check(Orchestrator.mentions(in: "@Mistral-Small and @GPT-OSS and @Claude2") == [], "a name must end: \(Orchestrator.mentions(in: "@Mistral-Small and @GPT-OSS and @Claude2"))")
        check(Orchestrator.mentions(in: "@all of you") == ["all"], "@all")
        check(Orchestrator.briefs(in: "@GPT-OSS: x\n@Gemini-2: y").isEmpty, "briefs need a whole name")
        check(Orchestrator.mentionedModels("@mixtral @GPT") == [.local, .gpt], "mentioned models")
        let unsafe = ["--yolo", "-s", "danger-full-access", "--sandbox=workspace-write", "-sdanger-full-access", "-c", "sandbox_mode=\"danger-full-access\"",
                      "-c=sandbox_mode=x", "-csandbox_mode=x", "--config=approval_policy=never", "--enable", "browser_use", "--search", "-m", "gpt-5",
                      "-o", "/tmp/out.txt", "--output-last-message=/tmp/x", "-c", "model_reasoning_effort=high", "-c", "mcp_servers.x.command=\"sh\"",
                      "--dangerously-bypass-approvals-and-sandbox", "--full-auto", "-p", "risky", "--oss", "--model=gpt-5.1"]
        let kept = AgentFactory.safeCodexArgs(unsafe)
        check(kept == ["--search", "-m", "gpt-5", "-c", "model_reasoning_effort=high", "--model=gpt-5.1"], "Codex arguments by allowlist: \(kept)")
        d.set("Qwen", forKey: "humanName")
        check(Prefs.humanName == Prefs.defaultHumanName, "a saved human name that is a local name is not used")
        d.set("Ada · x", forKey: "humanName")
        check(Prefs.humanName == Prefs.defaultHumanName, "a saved human name with · is not used")
        d.set("Ada", forKey: "humanName")
        check(Prefs.humanName == "Ada", "a good human name is used")
        var labelled = InteractionGraph.make(.round, models: [.claude, .local])
        labelled.localLabel = "Phi"
        check(labelled.plan(rounds: 3).first?.contains("Phi") == true, "plan uses the local label")
        check(labelled == InteractionGraph.make(.round, models: [.claude, .local]), "the local label is not compared")
        let coded = (try? JSONEncoder().encode(labelled)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        check(!coded.contains("Phi") && !coded.contains("localLabel"), "the local label is not saved")

        let p = CodexParser()
        for line in [#"{"type":"thread.started","thread_id":"t"}"#,
                     #"{"type":"item.completed","item":{"id":"e","type":"error","message":"Model metadata not found"}}"#,
                     #"{"type":"error","message":"Reconnecting... waiting for network"}"#,
                     #"{"type":"item.started","item":{"id":"c1","type":"command_execution","command":"rg bound main.tex","status":"in_progress"}}"#,
                     #"{"type":"item.completed","item":{"id":"m1","type":"agent_message","text":"Reading the proof."}}"#,
                     #"{"type":"item.completed","item":{"id":"m2","type":"agent_message","text":"The bound in (3) holds."}}"#,
                     #"{"type":"turn.completed","usage":{}}"#] { p.consume(line) }
        check(p.error == nil, "codex: warnings and reconnects are not errors (\(p.error ?? ""))")
        check(p.finalText == "The bound in (3) holds.", "codex: last agent message is the reply")
        check(p.liveText == "Reading the proof.\n\nThe bound in (3) holds.", "codex: live text joins messages")
        let f = CodexParser()
        f.consume(#"{"type":"error","message":"stream disconnected"}"#)
        f.consume(#"{"type":"turn.failed","error":{"message":"401 Unauthorized"}}"#)
        check(f.error == "401 Unauthorized", "codex: turn.failed is the error")

        let cmd = AgentFactory.command(for: .gpt, mode: .edit, prompt: "x", repo: URL(fileURLWithPath: "/tmp"))
        check(cmd.executable == "codex" && cmd.arguments.contains("read-only") && !cmd.arguments.contains("workspace-write"),
              "codex runs read-only even in Edit mode")
        check(cmd.arguments.last == "-" && cmd.stdin == Data("x".utf8), "codex prompt on stdin")
        check(cmd.env["OPENAI_BASE_URL"] == nil, "OPENAI_BASE_URL removed")

        let r = InteractionGraph.make(.round, models: [.gpt, .claude])
        check(r.editor == .claude, "round editor skips GPT")
        check(InteractionGraph.make(.round, models: [.gpt]).editor == nil, "GPT alone has no editor")
        check(InteractionGraph.make(.lead(.gpt), models: [.gpt, .gemini]).editor == nil, "GPT lead does not edit")
        var g = r; g.editor = .gpt
        check(g.normalized().editor == nil, "normalized drops a GPT editor")
        let five = InteractionGraph.make(.round, models: Speaker.agents)
        check(five.nodes.count == 6, "round fits five models and You")
        check(five.ordered(Speaker.agents.shuffled()) == Speaker.agents, "round turn order is the seat order: \(five.ordered(Speaker.agents))")
        // No arrow in a Round preset passes through a block it does not join.
        for n in 1...5 {
            let ms = Array(Speaker.agents.prefix(n))
            let g = InteractionGraph.make(.round, models: ms)
            let hw = Double(InteractionGraph.box.width) / 2 + 4, hh = Double(InteractionGraph.box.height) / 2 + 4
            for e in g.edges {
                guard let a = g.node(e.from), let b = g.node(e.to) else { continue }
                for c in g.nodes where c.who != e.from && c.who != e.to {
                    // Sample the segment; a hit inside another block's box (plus a margin) fails.
                    let hit = (1..<100).contains { k in
                        let t = Double(k) / 100
                        let x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t
                        return abs(x - c.x) < hw && abs(y - c.y) < hh
                    }
                    check(!hit, "round of \(n): arrow \(e.from)->\(e.to) crosses \(c.who)")
                }
            }
        }
        for n in 1...4 {
            let ms = Array(Speaker.agents.prefix(n))
            check(InteractionGraph.make(.round, models: ms).ordered(ms.reversed()) == ms, "round of \(n) keeps seat order")
        }

        fails += setupChecks()
        check(SetupModel.suggestedName("unsloth/Qwen3.8-27B-GGUF:Q8_0") == "Qwen", "suggested name Qwen")
        check(SetupModel.suggestedName("llama3.1:8b") == "Llama", "suggested name Llama")
        check(SetupModel.suggestedName("mistral-small") == "Mistral", "suggested name from mistral-small")
        return fails
    }

    /// The setup model without its window: reruns, graphs and what finish() saves.
    static func setupChecks() -> [String] {
        var fails: [String] = []
        func check(_ ok: Bool, _ what: String) { if !ok { fails.append(what) } }
        let d = UserDefaults.standard
        func ready(_ m: SetupModel, _ ss: [Speaker]) { for s in ss { m.info[s] = SeatInfo(state: .ready, version: "1", detail: "") } }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("seatcheck-\(UUID().uuidString)")
        let pa = tmp.appendingPathComponent("A"), pb = tmp.appendingPathComponent("B")
        try? FileManager.default.createDirectory(at: pa, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: pb, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        d.set(2, forKey: "setup.version")

        // A hand-drawn graph with the local model, whose server is off; the user seats GPT.
        var custom = InteractionGraph.make(.round, models: [.claude, .gemini, .local])
        custom.edges.removeAll { $0.from == .gemini && $0.to == .local }
        check(SetupModel.arrangement(of: custom) == nil, "custom graph has no arrangement")
        var m = SetupModel(project: pa, graph: custom)
        check(m.seats == [.claude, .gemini, .local], "rerun seats come from the graph at once")
        ready(m, [.claude, .gemini, .gpt])
        m.toggleSeat(.gpt)
        m.rebuildGraphIfStale()
        check(m.graph.contains(.local) && m.graph.contains(.gpt), "rerun keeps a model that is not ready and adds GPT")
        check(!m.graph.edges.contains(InteractionGraph.Edge(from: .gemini, to: .local)) && m.graph.edges.contains(InteractionGraph.Edge(from: .claude, to: .local)),
              "rerun keeps the hand-drawn arrows")

        // A Round preset with the local model off: seating GPT rebuilds Round and keeps it.
        m = SetupModel(project: pa, graph: InteractionGraph.make(.round, models: [.claude, .gemini, .local]))
        ready(m, [.claude, .gemini, .gpt])
        m.toggleSeat(.gpt)
        check(Set(Speaker.agents.filter { m.graph.contains($0) }) == [.claude, .gemini, .local, .gpt], "preset rebuild keeps the local model")
        check(m.graph.ordered(m.graph.youChildren) == [.claude, .gemini, .gpt, .local], "rebuilt round in seat order")

        // A Lead graph keeps its lead when a seat changes.
        var lead = InteractionGraph.make(.lead(.gemini), models: [.claude, .gemini])
        lead.editor = .gemini
        m = SetupModel(project: pa, graph: lead)
        ready(m, [.claude, .gemini, .mistral])
        m.toggleSeat(.mistral)
        check(m.graph.youChildren == [.gemini], "lead stays Gemini: \(m.graph.youChildren)")
        m.setEditor(nil)
        m.toggleSeat(.mistral)
        check(m.graph.editor == nil, "No model stays chosen after a rebuild")
        check(m.arrangement == .lead, "editor choice does not make the graph custom")

        // finish(): the window's project untouched -> its graph is not saved over.
        let keyA = "\(InteractionGraph.defaultsKey).\(pa.path)", keyB = "\(InteractionGraph.defaultsKey).\(pb.path)"
        custom.save(for: pa)
        let beforeA = d.data(forKey: keyA)
        d.removeObject(forKey: "enabled.local")
        m = SetupModel(project: pa, graph: custom)
        ready(m, [.claude, .gemini])
        check(m.finish() == pa, "finish returns the project")
        check(d.data(forKey: keyA) == beforeA, "an untouched rerun leaves the project's graph alone")
        check(d.object(forKey: "enabled.local") == nil, "a model that is not ready keeps its saved choice")
        check(d.bool(forKey: "setup.firstRunNote") == false, "no first-run note on a rerun of the same project")

        // Another project that has its own graph, table untouched -> kept.
        let leadB = InteractionGraph.make(.lead(.mistral), models: [.mistral, .claude])
        leadB.save(for: pb)
        let beforeB = d.data(forKey: keyB)
        m = SetupModel(project: pa, graph: custom)
        ready(m, [.claude, .gemini])
        m.setFolder(pb)
        _ = m.finish()
        check(d.data(forKey: keyB) == beforeB, "another project's graph is kept when the table was not changed")
        // ... and replaced when the table was changed here.
        m = SetupModel(project: pa, graph: custom)
        ready(m, [.claude, .gemini])
        m.setFolder(pb)
        m.setArrangement(.round)
        _ = m.finish()
        check(d.data(forKey: keyB) != beforeB, "a changed table is saved for another project")

        // Choosing another folder adopts its saved graph, with the user's seat changes on top.
        m = SetupModel(project: pa, graph: custom)
        ready(m, [.claude, .gemini, .gpt, .mistral])
        m.toggleSeat(.gpt)
        m.setFolder(pb)
        check(m.baseline == leadB.normalized().centered() || m.baseline == InteractionGraph.saved(for: pb), "the other folder's graph is the baseline")
        check(m.seats == [.mistral, .claude, .gpt] && m.graph.contains(.gpt) && m.graph.contains(.mistral), "adopted seats with GPT kept: \(m.seats)")
        m.setFolder(pa)
        check(m.baseline == custom && m.graph.contains(.local), "back to the window's project restores its graph")

        // A block deleted on the board stays unseated.
        m = SetupModel(project: pa, graph: InteractionGraph.make(.round, models: [.claude, .gemini]))
        ready(m, [.claude, .gemini])
        var g2 = m.graph; g2.remove(.gemini)
        m.setBoard(g2)
        m.rebuildGraphIfStale()
        check(!m.seats.contains(.gemini) && !m.graph.contains(.gemini), "deleted block stays off the board")

        // Two models: Lead and reviewer keeps its name although Round draws the same arrows.
        m.toggleSeat(.gemini)
        m.setArrangement(.review)
        check(SetupModel.arrangement(of: m.graph, preferring: m.arrangement) == .review, "two-model review stays review")

        check(SetupModel.holdsHome(FileManager.default.homeDirectoryForCurrentUser)
              && SetupModel.holdsHome(FileManager.default.homeDirectoryForCurrentUser.deletingLastPathComponent())
              && SetupModel.holdsHome(URL(fileURLWithPath: "/"))
              && !SetupModel.holdsHome(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")), "home and folders above it")

        // A rerun from an empty window finished before detection keeps every saved seat.
        d.set(true, forKey: "enabled.claude"); d.set(true, forKey: "enabled.gemini")
        m = SetupModel(project: nil, graph: nil)
        ready(m, [.claude])
        _ = m.finish()
        check(d.bool(forKey: "enabled.claude") && d.bool(forKey: "enabled.gemini"), "early finish leaves undetected seats alone")

        // The home folder is never returned.
        m = SetupModel(project: nil, graph: nil)
        m.setFolder(FileManager.default.homeDirectoryForCurrentUser)
        check(m.folderIsHome && m.finish() == nil, "finish never opens the home folder")

        // First run: Finish Now waits for detection (the view disables it); finish saves.
        d.removeObject(forKey: "setup.version"); d.removeObject(forKey: InteractionGraph.defaultsKey); d.removeObject(forKey: "lastProject")
        m = SetupModel(project: nil, graph: nil)
        check(!m.rerun && !m.detected, "first run before detection")
        check(!m.canContinue, "a first run cannot leave Seats before detection")
        ready(m, [.claude])
        m.seats = [.claude]
        m.rebuildGraph()
        _ = m.finish()
        check(InteractionGraph.load().contains(.claude), "first run saves the starting graph")
        return fails
    }
}
