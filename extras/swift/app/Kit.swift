import Foundation

// Where the extras live on this machine (workflow.py's CONFIG_DIR).
// AEROSPACE_EXTRAS_DIR points everything elsewhere, for testing.
let kitDir = ProcessInfo.processInfo.environment["AEROSPACE_EXTRAS_DIR"]
    ?? NSHomeDirectory() + "/.config/aerospace-extras"
// The link install.sh puts in kitDir, pointing into the repo.
let workflowPath = kitDir + "/workflow.py"
// Profile launchers hand their restore to this app over this scheme rather than
// running workflow.py themselves. A launcher whose executable is a shell script
// sends its Apple Events as /bin/sh, so macOS asks to let "sh" control Ghostty,
// records the answer against a binary every script on the machine shares, and
// asks again for the next launcher. Routed through here there is one app with
// one identity, so each target app is approved once for all profiles.
let urlScheme = "aerospace-extras"
let defaultPath = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/local/sbin:/usr/bin:/bin:/usr/sbin:/sbin"

/// Runs workflow.py, which does all the real work for the app, and switch.sh.
enum WorkflowRunner {
    static func pythonPath() -> String {
        for path in ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"] {
            if FileManager.default.fileExists(atPath: path) { return path }
        }
        return "/usr/bin/env"
    }

    /// workflow.py's output; throws with its error message if it fails.
    static func run(_ args: [String], input: Data? = nil) throws -> String {
        let python = pythonPath()
        return try execute(python, (python == "/usr/bin/env" ? ["python3", workflowPath] : [workflowPath]) + args, input: input)
    }

    /// Runs switch.sh on or off: restarts AeroSpace with the extras' config or
    /// its own. Returns what it reports.
    static func switchSetup(on: Bool) throws -> String {
        let output = try execute("/bin/bash", [kitDir + "/switch.sh", on ? "on" : "off"], input: nil)
        let lines = output.split(separator: "\n").map { $0.replacingOccurrences(of: "==> ", with: "") }
        return lines.last ?? ""
    }

    private static func execute(_ executable: String, _ arguments: [String], input: Data?) throws -> String {
        let task = Process()
        let output = Pipe()
        let error = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        // An app opened from the Finder gets a bare PATH; put Homebrew's on it.
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = defaultPath + (environment["PATH"].map { ":" + $0 } ?? "")
        task.environment = environment
        task.standardOutput = output
        task.standardError = error
        let stdin = input.map { _ in Pipe() }
        if let stdin { task.standardInput = stdin }
        try task.run()
        if let stdin, let input {
            stdin.fileHandleForWriting.write(input)
            try? stdin.fileHandleForWriting.close()
        }
        let stdout = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: error.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        task.waitUntilExit()
        if task.terminationStatus != 0 {
            var message = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            for prefix in ["workflow.py: ", "switch.sh: "] { message = message.replacingOccurrences(of: prefix, with: "") }
            throw NSError(domain: "AeroSpace Extras", code: Int(task.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: message.isEmpty ? stdout : message
            ])
        }
        return stdout
    }
}
