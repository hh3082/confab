import Foundation

/// Locating executables and running child processes. A GUI app does not inherit the
/// login shell's PATH, so we ask the login shell once and add the usual locations.
enum Shell {
    static let searchPath: [String] = {
        var dirs: [String] = []
        let home = NSHomeDirectory()
        if let extra = ProcessInfo.processInfo.environment["ROUNDTABLE_EXTRA_PATH"] { dirs += extra.split(separator: ":").map(String.init) }
        // Login-shell PATH (picks up npm global prefix, nvm, etc.)
        if let p = loginShellPath() { dirs += p.split(separator: ":").map(String.init) }
        dirs += ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                 "\(home)/.npm-global/bin", "/Library/TeX/texbin", "/usr/bin", "/bin",
                 "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        return dirs.filter { seen.insert($0).inserted }
    }()

    static var pathString: String { searchPath.joined(separator: ":") }

    static func which(_ name: String) -> URL? {
        for d in searchPath {
            let p = (d as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: p) { return URL(fileURLWithPath: p) }
        }
        return nil
    }

    static func environment(removing: [String] = [], adding: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = pathString
        for k in removing { env.removeValue(forKey: k) }
        for (k, v) in adding { env[k] = v }
        return env
    }

    private static func loginShellPath() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "printf %s \"$PATH\""]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(4)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)
    }
}

struct ProcessResult {
    var status: Int32
    var stdout: String
    var stderr: String
    var ok: Bool { status == 0 }
}

/// A child process whose stdout is delivered line by line on the main queue.
final class StreamingProcess {
    private let process = Process()
    private(set) var wasCancelled = false

    func cancel() {
        wasCancelled = true
        if process.isRunning {
            process.interrupt()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in
                if process.isRunning { process.terminate() }
            }
        }
    }

    /// SIGTERM now (when the app quits, a delayed terminate would never run).
    func terminateNow() {
        wasCancelled = true
        if process.isRunning { process.terminate() }
    }

    /// Runs the process. `onLine` is called on the main queue for each stdout line.
    func run(executable: URL, arguments: [String], cwd: URL, env: [String: String],
             timeout: TimeInterval? = nil, stdin: Data? = nil,
             onLine: @escaping (String) -> Void) async -> ProcessResult {
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        process.environment = env
        let inPipe = Pipe()
        process.standardInput = stdin == nil ? FileHandle.nullDevice : inPipe
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch {
            return ProcessResult(status: -1, stdout: "", stderr: "Could not start \(executable.path): \(error.localizedDescription)")
        }

        if let stdin {
            // Large prompts go through stdin: argv is capped at about 1 MB on macOS.
            DispatchQueue.global().async {
                let h = inPipe.fileHandleForWriting
                try? h.write(contentsOf: stdin)
                try? h.close()
            }
        }
        if let timeout {
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.cancel()
            }
        }

        return await withCheckedContinuation { cont in
            let group = DispatchGroup()
            var stderrData = Data()
            group.enter()
            DispatchQueue.global().async {
                stderrData = errPipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            DispatchQueue.global().async { [process] in
                let h = outPipe.fileHandleForReading
                var buffer = Data()
                var all = Data()
                func emit(_ lineData: Data) {
                    let line = String(decoding: lineData, as: UTF8.self)
                    DispatchQueue.main.async { onLine(line) }
                }
                while true {
                    let chunk = h.availableData
                    if chunk.isEmpty { break }
                    all.append(chunk)
                    buffer.append(chunk)
                    while let nl = buffer.firstIndex(of: 0x0A) {
                        emit(buffer.subdata(in: buffer.startIndex..<nl))
                        buffer.removeSubrange(buffer.startIndex...nl)
                    }
                }
                if !buffer.isEmpty { emit(buffer) }
                exited.wait()
                group.wait()
                let result = ProcessResult(status: process.terminationStatus,
                                           stdout: String(decoding: all, as: UTF8.self),
                                           stderr: String(decoding: stderrData, as: UTF8.self))
                // Deliver after all queued lines.
                DispatchQueue.main.async { cont.resume(returning: result) }
            }
        }
    }
}

/// Convenience for short commands (git, latexmk) where we only want the final output.
func runCommand(_ name: String, _ args: [String], cwd: URL, timeout: TimeInterval = 120,
                env: [String: String]? = nil) async -> ProcessResult {
    guard let exe = Shell.which(name) else {
        return ProcessResult(status: -1, stdout: "", stderr: "\(name) not found on PATH")
    }
    let p = StreamingProcess()
    return await p.run(executable: exe, arguments: args, cwd: cwd,
                       env: env ?? Shell.environment(), timeout: timeout, onLine: { _ in })
}
