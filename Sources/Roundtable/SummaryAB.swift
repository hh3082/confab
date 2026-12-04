import Foundation

/// Test hook: `Roundtable --summary-ab <dir>` summarizes <dir>/claude.txt and <dir>/qwen.txt
/// with the local model (Settings > Local), using the same prompts as the on-device A/B.
/// The server key is read from the Keychain by the app, as for a Qwen turn.
enum SummaryAB {
    static let neutral = """
    You summarize one message from a discussion about a LaTeX mathematics paper. \
    Write at most three plain sentences stating the conclusions of the message. \
    Refer to the writer by the name given with the message. \
    Keep any LaTeX, file names and line numbers exactly as written. \
    Do not add opinions, praise or a preamble, and do not use bullet points.
    """

    static let extractive = """
    You select sentences from one message in a discussion about a LaTeX mathematics paper. \
    Copy, word for word, the two or three sentences of the message that best state its conclusions. \
    Do not rewrite, shorten or combine them, and output nothing else.
    """

    static func ask(_ system: String, _ user: String) async -> (String, Double) {
        let base = Prefs.localURL
        guard let url = URL(string: base.hasSuffix("/") ? base + "chat/completions" : base + "/chat/completions") else { return ("No URL", 0) }
        var req = URLRequest(url: url, timeoutInterval: 600)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = Keychain.get(account: "local-api-key"), !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let body: [String: Any] = ["model": Prefs.localModel, "stream": false, "temperature": 0.2, "max_tokens": 400,
                                   "chat_template_kwargs": ["enable_thinking": false],
                                   "messages": [["role": "system", "content": system], ["role": "user", "content": user]]]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let t0 = Date()
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return ("request failed", 0) }
        let dt = Date().timeIntervalSince(t0)
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ("HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0): \(String(decoding: data, as: UTF8.self).prefix(200))", dt)
        }
        if let e = o["error"] { return ("ERROR \(e)", dt) }
        let msg = ((o["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]) ?? [:]
        return (LocalAgent.stripThinking(msg["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), dt)
    }

    static func run(dir: String) async {
        print("model \(Prefs.localModel) at \(URL(string: Prefs.localURL)?.host ?? "?"), thinking off, temperature 0.2")
        for (file, who) in [("claude.txt", "Claude"), ("qwen.txt", "Qwen")] {
            guard let text = try? String(contentsOfFile: "\(dir)/\(file)", encoding: .utf8) else { print("missing \(file)"); continue }
            print("\n######## \(who) (\(text.count) chars)")
            let variants: [(String, String, String)] = [
                ("B current prompt, whole message", OnDeviceModel.instructions(for: who), "Message from \(who). Refer to \(who) by name.\n\n\(text)"),
                ("C neutral prompt, whole message", neutral, "Message from \(who).\n\n\(text)"),
                ("D extractive, whole message", extractive, text),
            ]
            for (name, system, user) in variants {
                print("\n== \(name)")
                for k in 1...3 {
                    let (r, dt) = await ask(system, user)
                    print(String(format: "  %d (%.1fs): ", k, dt) + r.replacingOccurrences(of: "\n", with: " "))
                }
            }
        }
    }
}
