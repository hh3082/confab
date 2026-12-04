import Foundation
import SwiftUI
import AppKit

/// Entry point. `Roundtable --headless <repo> <discuss|edit> "<message>"` runs one exchange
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
            RoundtableApp.main()
        }
    }
}
