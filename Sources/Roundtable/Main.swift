import Foundation
import SwiftUI

/// Entry point. `Roundtable --headless <repo> <discuss|edit> "<message>"` runs one exchange
/// without the window and prints the chat (used for testing).
@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--headless"), args.count >= i + 4 {
            let repo = URL(fileURLWithPath: args[i + 1])
            let mode = TurnMode(rawValue: args[i + 2]) ?? .discuss
            let message = args[i + 3]
            Task { @MainActor in
                let o = Orchestrator(autoOpen: false)
                await o.open(repo)
                o.send(message, mode: mode)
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
