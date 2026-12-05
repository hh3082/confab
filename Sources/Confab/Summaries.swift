import SwiftUI
import CryptoKit
#if canImport(FoundationModels)
import FoundationModels
#endif

// Round summaries: what was said to the human, verbatim, and a short summary of each model's
// reply, made by Apple's on-device model (no tokens, nothing leaves the Mac). Summaries are
// cached outside the repository and never written to DISCUSSION.md, so no model reads them.

/// One round: a message from the human and every message after it until the next one.
struct Round: Identifiable {
    var id: ChatMessage.ID
    var human: ChatMessage?
    /// Model replies (errors and streaming messages included, so the view can show them).
    var replies: [ChatMessage]
    /// Compile and commit notes.
    var notes: [ChatMessage]

    static func split(_ messages: [ChatMessage]) -> [Round] {
        var out: [Round] = []
        for m in messages {
            if m.speaker == .human || out.isEmpty {
                out.append(Round(id: m.id, human: m.speaker == .human ? m : nil, replies: [], notes: []))
                if m.speaker == .human { continue }
            }
            if m.speaker == .system { out[out.count - 1].notes.append(m) } else if m.speaker.isAgent { out[out.count - 1].replies.append(m) }
        }
        return out
    }
}

/// A paragraph of a model's reply addressed to the human, copied exactly.
struct DirectedLine: Identifiable {
    var id: String { "\(message.id)-\(index)" }
    var message: ChatMessage
    var index: Int
    var text: String

    /// Paragraphs (blocks between blank lines) that mention @Name for the human. Exact text,
    /// never rewritten: what a model says to you is shown as it said it.
    static func lines(in m: ChatMessage, human: String) -> [DirectedLine] {
        guard m.speaker.isAgent, !m.isError, !human.isEmpty else { return [] }
        let pattern = "@" + NSRegularExpression.escapedPattern(for: human) + "\\b"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let blocks = m.text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var out: [DirectedLine] = []
        for (i, b) in blocks.enumerated() where !b.isEmpty {
            if re.firstMatch(in: b, range: NSRange(location: 0, length: (b as NSString).length)) != nil {
                out.append(DirectedLine(message: m, index: i, text: b))
            }
        }
        return out
    }
}

/// A passage of a model's reply about what it did not verify, copied exactly.
struct UnverifiedLine: Identifiable {
    var id: String { "\(message.id)-\(index)" }
    var message: ChatMessage
    var index: Int
    var text: String

    /// The first line of a block that is about what was not verified (a heading or a lead-in).
    static let header = try! NSRegularExpression(
        pattern: #"^[\s#>*_\-\d.)]*(not verified|unverified|what i (actually )?(could|did) not|what i (actually )?read vs\.? (could|did) not|could not verify|not checked|caveats?\b)"#,
        options: [.caseInsensitive])
    /// A sentence or list item saying that something was not verified, read, checked, run.
    static let phrase = try! NSRegularExpression(
        pattern: #"not verif|unverif|did not (independently )?(re-?derive|verify|check|read|test|run|simulate|confirm|open|reproduce|try)|could not (verify|check|confirm|reproduce|find|read|open)|have not (read|verified|checked|tried|run)|cannot (verify|check|open)|can't (verify|check)|unable to (verify|check)"#,
        options: [.caseInsensitive])

    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    /// Exact passages of `m` about what was not verified, skipping text already shown as a
    /// line addressed to the human.
    static func lines(in m: ChatMessage, skipping shown: [String]) -> [UnverifiedLine] {
        guard m.speaker.isAgent, !m.isError else { return [] }
        let blocks = m.text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var out: [String] = []
        var i = 0
        while i < blocks.count {
            let b = blocks[i]
            defer { i += 1 }
            if b.isEmpty || shown.contains(where: { $0.contains(b) }) { continue }
            let first = b.components(separatedBy: "\n").first ?? b
            if matches(header, first) {
                out.append(b)
                // A heading on its own line: its content is the next block.
                if !b.contains("\n"), first.trimmingCharacters(in: .whitespaces).hasPrefix("#") || b.hasSuffix(":"), i + 1 < blocks.count {
                    out.append(blocks[i + 1])
                    i += 1
                }
                continue
            }
            for line in b.components(separatedBy: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard matches(phrase, trimmed) else { continue }
                if trimmed.hasPrefix("-") || trimmed.hasPrefix("*") || trimmed.hasPrefix("•") || trimmed.first?.isNumber == true {
                    out.append(trimmed)   // a list item is one unit
                } else {
                    out += OnDeviceModel.sentences(trimmed).filter { matches(phrase, $0) }
                }
            }
        }
        return out.enumerated().map { UnverifiedLine(message: m, index: $0.offset, text: $0.element) }
    }
}

struct ReplySummary: Codable, Equatable {
    var text: String
    /// "model" (on-device model) or "first" (first sentences of the reply).
    var method: String
}

/// Apple's on-device language model.
enum OnDeviceModel {
    /// nil when the model can be used; otherwise why not, in words for the person.
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return nil
            case .unavailable(let reason):
                switch reason {
                case .appleIntelligenceNotEnabled: return "Apple Intelligence is turned off in System Settings"
                case .deviceNotEligible: return "this Mac cannot run Apple's on-device model"
                case .modelNotReady: return "Apple's on-device model is still being prepared"
                @unknown default: return "Apple's on-device model is unavailable"
                }
            @unknown default:
                return "Apple's on-device model is unavailable"
            }
        }
        return "Apple's on-device model needs macOS 26 or later"
        #else
        return "this copy of Confab was built without Apple's model SDK"
        #endif
    }

    /// What was not verified is quoted exactly from the reply instead, so the model is asked
    /// only for the findings (it once reported a settled step as unverified). The writer's name
    /// is put into the instructions themselves: an example with a fixed name ("Claude found
    /// ...") made the model credit other models' replies to Claude.
    static func instructions(for speaker: String) -> String {
        """
        You summarize one message from a discussion between AI co-authors and a human author about a LaTeX mathematics paper. \
        The message was written by \(speaker). \
        Write at most three plain sentences: what \(speaker) found or claims, and what \(speaker) checked. \
        Start with \(speaker)'s name and repeat it ("\(speaker) found ... \(speaker) checked ..."). \
        Other names in the message are people \(speaker) is talking about, not the writer. \
        Never write "the author", "they" or "the message". \
        Do not say what \(speaker) did not verify or could not check; that is shown separately. \
        Keep any LaTeX, file names and line numbers exactly as written. \
        Do not add opinions, praise or a preamble, and do not use bullet points.
        """
    }
    /// Changes when the instructions change, so older cached summaries are made again.
    static let promptVersion = "v5"

    /// A two-to-three-sentence summary. Long messages are summarized in parts first.
    static func summarize(_ text: String, speaker: String) async throws -> String {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else { throw SummaryError.unavailable }
        let chunks = chunk(text, limit: 4500)
        if chunks.count == 1 {
            return named(atMostThree(try await ask("Message from \(speaker):\n\n\(chunks[0])", speaker: speaker, maxTokens: 170)), speaker)
        }
        var parts: [String] = []
        for (i, c) in chunks.enumerated() {
            parts.append(try await ask("Part \(i + 1) of \(chunks.count) of a message from \(speaker). Summarize this part in one or two sentences.\n\n\(c)", speaker: speaker, maxTokens: 140))
        }
        return named(atMostThree(try await ask("These are summaries of the parts of one message from \(speaker), in order. Combine them into one summary of the whole message.\n\n" + parts.joined(separator: "\n"), speaker: speaker, maxTokens: 170)), speaker)
        #else
        throw SummaryError.unavailable
        #endif
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private static func ask(_ prompt: String, speaker: String, maxTokens: Int) async throws -> String {
        let session = LanguageModelSession(instructions: instructions(for: speaker))
        let r = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.2, maximumResponseTokens: maxTokens))
        return r.content.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    #endif

    /// Backstops for the instruction to use the writer's name: "the author" becomes the name,
    /// and when the summary opens with another model's name (it credits the reply to the wrong
    /// model), that name is replaced by the writer's at the start of every sentence. Other
    /// models named inside a sentence are left alone.
    static func named(_ text: String, _ speaker: String) -> String {
        var t = text.replacingOccurrences(of: "The author's", with: "\(speaker)'s")
            .replacingOccurrences(of: "the author's", with: "\(speaker)'s")
            .replacingOccurrences(of: "The author", with: speaker)
            .replacingOccurrences(of: "the author", with: speaker)
        let others = Speaker.agents.map(\.agentName).filter { $0 != speaker }
        guard let wrong = others.first(where: { t.hasPrefix($0 + " ") || t.hasPrefix($0 + "'s ") || t.hasPrefix($0 + "\u{2019}s ") }) else { return t }
        let parts = sentences(t)
        t = parts.map { s in
            s.hasPrefix(wrong + " ") || s.hasPrefix(wrong + "'s ") || s.hasPrefix(wrong + "\u{2019}s ")
                ? speaker + s.dropFirst(wrong.count) : s
        }.joined(separator: " ")
        return t
    }

    /// The first three sentences of the model's answer (it sometimes writes more).
    static func atMostThree(_ text: String) -> String {
        let s = sentences(text.replacingOccurrences(of: "\n", with: " "))
        return s.count > 3 ? s.prefix(3).joined(separator: " ") : text
    }

    /// Splits at paragraph breaks into pieces of at most about `limit` characters.
    static func chunk(_ text: String, limit: Int) -> [String] {
        guard text.count > limit else { return [text] }
        var out: [String] = []
        var cur = ""
        for p in text.components(separatedBy: "\n\n") {
            if !cur.isEmpty && cur.count + p.count + 2 > limit { out.append(cur); cur = "" }
            if p.count > limit {
                var rest = Substring(p)
                while rest.count > limit { out.append(String(rest.prefix(limit))); rest = rest.dropFirst(limit) }
                cur = String(rest)
            } else {
                cur += (cur.isEmpty ? "" : "\n\n") + p
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// The first one or two sentences, used when the model is unavailable. The text is cut,
    /// never rewritten, so math stays exact.
    static func firstSentences(_ text: String, human: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Drop a leading "@Name" salutation.
        if t.hasPrefix("@"), let sp = t.firstIndex(where: { $0 == " " || $0 == "\n" }) {
            t = String(t[sp...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        t = t.components(separatedBy: "\n\n").first ?? t
        t = t.replacingOccurrences(of: "\n", with: " ")
        var end = t.endIndex
        var count = 0
        var i = t.startIndex
        while i < t.endIndex {
            let c = t[i]
            let next = t.index(after: i)
            if (c == "." || c == "?" || c == "!") && (next == t.endIndex || t[next] == " ") && !isAbbreviation(t, endingAt: i) {
                // A sentence ends here only if the next word starts like a sentence.
                let after = t[next...].drop { $0 == " " }
                if after.isEmpty || after.first!.isUppercase || "\"“(*@$".contains(after.first!) {
                    count += 1
                    if count == 2 { end = next; break }
                }
            }
            i = next
        }
        var s = String(t[..<end])
        if s.count > 320 { s = String(s.prefix(320)) + "…" }
        return s
    }
}

extension OnDeviceModel {
    /// The sentences of one line of text, exactly as written (abbreviation-aware).
    static func sentences(_ t: String) -> [String] {
        var out: [String] = []
        var start = t.startIndex
        var i = t.startIndex
        while i < t.endIndex {
            let c = t[i]
            let next = t.index(after: i)
            if (c == "." || c == "?" || c == "!") && (next == t.endIndex || t[next] == " ") && !isAbbreviation(t, endingAt: i) {
                let after = t[next...].drop { $0 == " " }
                if after.isEmpty || after.first!.isUppercase || "\"“(*@$".contains(after.first!) {
                    out.append(String(t[start..<next]).trimmingCharacters(in: .whitespaces))
                    start = after.startIndex
                }
            }
            i = next
        }
        let rest = String(t[start...]).trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { out.append(rest) }
        return out
    }

    /// Abbreviations common in papers, after which a period does not end a sentence.
    static let abbreviations: Set<String> = ["p", "pp", "eq", "eqs", "fig", "figs", "sec", "secs", "thm", "prop", "lem",
                                             "cor", "def", "app", "ch", "cf", "vs", "al", "e.g", "i.e", "etc", "resp", "no", "vol", "ref", "refs"]
    static func isAbbreviation(_ t: String, endingAt dot: String.Index) -> Bool {
        guard t[dot] == "." else { return false }
        var start = dot
        while start > t.startIndex {
            let prev = t.index(before: start)
            if t[prev] == " " || t[prev] == "(" || t[prev] == "\n" { break }
            start = prev
        }
        let word = t[start..<dot].lowercased()
        if word.count == 1, word.first!.isLetter { return true }   // initials, "a." in lists
        return abbreviations.contains(word)
    }
}

enum SummaryError: Error { case unavailable }

/// Per-project summaries, made one at a time in the background and cached on disk.
@MainActor final class Summarizer: ObservableObject {
    @Published private(set) var summaries: [String: ReplySummary] = [:]
    @Published private(set) var working: Set<String> = []
    /// Why the model cannot be used (nil when it can). Checked once per project.
    @Published private(set) var unavailable: String? = OnDeviceModel.unavailableReason
    private var queue: [(key: String, text: String, speaker: String)] = []
    private var running = false
    private var cacheURL: URL?
    /// Set by headless test runs: do not touch the cache folder.
    static var noCache = false

    func setProject(_ repo: URL?) {
        queue.removeAll()
        summaries = [:]
        unavailable = OnDeviceModel.unavailableReason
        guard let repo else { cacheURL = nil; return }
        let h = SHA256.hash(data: Data(repo.standardizedFileURL.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Roundtable/summaries")   // old name: keeps cached summaries
        cacheURL = dir.appendingPathComponent("\(h).json")
        if !Summarizer.noCache, let data = try? Data(contentsOf: cacheURL!),
           let saved = try? JSONDecoder().decode([String: ReplySummary].self, from: data) {
            summaries = saved
        }
    }

    static func key(_ m: ChatMessage) -> String {
        SHA256.hash(data: Data("\(OnDeviceModel.promptVersion)\n\(m.speaker.rawValue)\n\(m.text)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The summary to show: the model's when there is one, else the first sentences.
    func summary(for m: ChatMessage) -> ReplySummary {
        if let s = summaries[Summarizer.key(m)] { return s }
        return ReplySummary(text: OnDeviceModel.firstSentences(m.text, human: Prefs.humanName), method: "first")
    }

    func isWorking(_ m: ChatMessage) -> Bool { working.contains(Summarizer.key(m)) }

    /// Queues a model summary for each finished reply that has none.
    func request(_ replies: [ChatMessage]) {
        guard unavailable == nil else { return }
        for m in replies where !m.isStreaming && !m.isError && m.speaker.isAgent {
            let k = Summarizer.key(m)
            if summaries[k] != nil || working.contains(k) || queue.contains(where: { $0.key == k }) { continue }
            queue.append((k, m.text, m.name))
        }
        pump()
    }

    private func pump() {
        guard !running, !queue.isEmpty else { return }
        running = true
        let job = queue.removeFirst()
        working.insert(job.key)
        Task { @MainActor in
            defer {
                working.remove(job.key)
                running = false
                pump()
            }
            do {
                let text = try await OnDeviceModel.summarize(job.text, speaker: job.speaker)
                guard !text.isEmpty else { return }
                summaries[job.key] = ReplySummary(text: text, method: "model")
                save()
            } catch {
                // Leave the first-sentences fallback in place; a guardrail refusal or a context
                // overflow on one reply should not stop the others.
            }
        }
    }

    private func save() {
        guard let cacheURL, !Summarizer.noCache, let data = try? JSONEncoder().encode(summaries) else { return }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
    }
}

// MARK: - Card

/// The summary of one finished round: lines addressed to the human, verbatim, then one short
/// summary per reply, each opening the full reply in place.
struct RoundSummaryCard: View {
    let round: Round
    @EnvironmentObject var summarizer: Summarizer
    @EnvironmentObject var ws: WindowState
    @State private var expanded: Set<ChatMessage.ID> = []
    @AppStorage("textSize") private var textSize = 14.0
    @AppStorage("typesetMath") private var typesetMath = true
    @ObservedObject private var tex = MathTeX.shared

    private var human: String { Prefs.humanName }

    var body: some View {
        let directed = round.replies.flatMap { DirectedLine.lines(in: $0, human: human) }
        // Each reply's "not verified" passages, shown right after that reply's summary.
        let unverified = Dictionary(uniqueKeysWithValues: round.replies.map { m in
            (m.id, UnverifiedLine.lines(in: m, skipping: directed.filter { $0.message.id == m.id }.map(\.text)))
        })
        VStack(alignment: .leading, spacing: 12) {
            if !directed.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    label("To you")
                    ForEach(directed) { d in
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 1).fill(d.message.speaker.ink).frame(width: 2)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(d.message.name)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(d.message.speaker.ink)
                                MessageBody(text: d.text)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !round.replies.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    label(round.replies.count == 1 ? "Reply" : "Replies")
                    ForEach(round.replies) { m in replyRow(m, unverified: unverified[m.id] ?? []) }
                }
            }
            if !round.notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(round.notes) { n in MessageRow(message: n) }
                }
            }
            if round.replies.contains(where: { !$0.isError }) { footer }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.paperSurface.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
        .onAppear {
            summarizer.request(round.replies)
            // ROUNDTABLE_TEST_EXPAND: open every reply (layout checks).
            if !(ProcessInfo.processInfo.environment["ROUNDTABLE_TEST_EXPAND"] ?? "").isEmpty { expanded = Set(round.replies.map(\.id)) }
            // ROUNDTABLE_TEST_FOLD=<text>: in the round whose message contains <text>, fold the
            // last reply three seconds later, as its end button would.
            if let probe = ProcessInfo.processInfo.environment["ROUNDTABLE_TEST_FOLD"], !probe.isEmpty,
               round.human?.text.contains(probe) == true, let last = round.replies.last {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    expanded.remove(last.id)
                    ws.scrollRequest = ScrollRequest(id: Self.rowID(last))
                }
            }
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink3).textCase(nil)
    }

    @ViewBuilder
    private func replyRow(_ m: ChatMessage, unverified: [UnverifiedLine]) -> some View {
        let open = expanded.contains(m.id)
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if open { expanded.remove(m.id) } else { expanded.insert(m.id) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(m.speaker.ink).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(m.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(m.speaker.ink)
                            if m.mode == .edit { Text("edit").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.ink3) }
                            if summarizer.isWorking(m) { ProgressView().controlSize(.mini) }
                        }
                        if m.isError {
                            Text(m.text).font(.system(size: 12.5)).foregroundStyle(Theme.danger).lineLimit(3)
                        } else {
                            // Same math-safe rendering as the discussion: typeset by TeX, or
                            // verbatim and set apart when TeX cannot or Typeset Math is off.
                            MathText(attr: RichText.render(summarizer.summary(for: m).text,
                                                           math: .init(font: .system(size: 12, design: .monospaced),
                                                                       color: Theme.mathInk, background: Theme.mathBG)),
                                     tex: typesetMath && tex.available ? tex : nil, texGeneration: tex.generation,
                                     scale: RichText.mathScale(size: 13, sans: true), ink: Theme.ink1)
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.ink1)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                    Label(open ? "Hide reply" : "Read reply", systemImage: open ? "chevron.up" : "chevron.down")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.ink2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(open ? "Hide the full reply" : "Read the full reply")
            if !unverified.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    label("Not verified")
                    ForEach(unverified) { u in
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 1).fill(Theme.ink3).frame(width: 2)
                            MessageBody(text: u.text)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.leading, 15)
                .padding(.top, 2)
            }
            if open {
                MessageRow(message: m)
                    .padding(.leading, 15)
                // The header's "Hide reply" is out of view at the end of a long reply, so the
                // reply can also be folded from here; the transcript then scrolls back to the summary.
                Button {
                    expanded.remove(m.id)
                    ws.scrollRequest = ScrollRequest(id: Self.rowID(m))
                } label: {
                    Label("Fold back to summary", systemImage: "chevron.up")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.ink2)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 15)
                .help("Hide the full reply and return to its summary")
            }
        }
        .id(Self.rowID(m))
    }

    /// The scroll id of a reply's row in a summary card.
    static func rowID(_ m: ChatMessage) -> String { "summary-reply-\(m.id)" }

    private var footer: some View {
        let methods = Set(round.replies.filter { !$0.isError }.map { summarizer.summary(for: $0).method })
        let text: String
        if let why = summarizer.unavailable {
            text = "Reply summaries are the first sentences of each reply (\(why)). Lines addressed to you and what was not verified are quoted exactly."
        } else if methods.contains("first") {
            text = "Summarizing on this Mac…"
        } else {
            text = "Reply summaries are made on this Mac by Apple's on-device model and can be wrong; open a reply to check. Lines addressed to you and what was not verified are quoted exactly."
        }
        return Text(text).font(.system(size: 11)).foregroundStyle(Theme.ink3)
            .fixedSize(horizontal: false, vertical: true)
    }
}
