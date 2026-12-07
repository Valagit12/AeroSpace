// Pauses AeroSpace's focus-follows-mouse while a system permission/alert dialog is
// on screen. Hovering would otherwise focus the window under the cursor and bury the
// dialog behind a tiled window.
import CoreGraphics
import Foundation

// The extras' folder on this machine; AEROSPACE_EXTRAS_DIR points it elsewhere for testing.
let kitDir = ProcessInfo.processInfo.environment["AEROSPACE_EXTRAS_DIR"] ?? NSHomeDirectory() + "/.config/aerospace-extras"
let configPath = kitDir + "/aerospace.toml"
let markerPath = kitDir + "/.ffm-paused"
let lockPath = kitDir + "/.ffm-guard.lock"
let logPath = kitDir + "/ffm-guard.log"
let pollSeconds: TimeInterval = 0.4

// Owners of the alert windows macOS puts up for permission and security prompts.
let alertOwners: Set<String> = [
    "universalAccessAuthWarn",   // "<App> would like to record this computer's screen", Accessibility
    "UserNotificationCenter",    // older TCC prompts, some app alerts
    "CoreServicesUIAgent",       // Gatekeeper / quarantine
    "SecurityAgent",             // authentication prompts
    "coreauthd",                 // Touch ID / password sheets
    "ScreenSaverEngine"
]

func log(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    let line = "[\(stamp)] \(message)\n"
    if !FileManager.default.fileExists(atPath: logPath) {
        FileManager.default.createFile(atPath: logPath, contents: nil)
    }
    if let handle = FileHandle(forWritingAtPath: logPath) {
        handle.seekToEndOfFile()
        handle.write(line.data(using: .utf8)!)
        try? handle.close()
    }
    if isatty(STDOUT_FILENO) == 1 { print(line, terminator: "") }
}

/// Owners of on-screen alert windows, if any.
func alertWindowsOnScreen() -> [String] {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    return windows.compactMap { window in
        guard let owner = window[kCGWindowOwnerName as String] as? String, alertOwners.contains(owner) else { return nil }
        return owner
    }
}

enum Ffm {
    static let pattern = try! NSRegularExpression(pattern: #"(focus-follows-mouse(?:\.enabled)?\s*=\s*)(true|false)"#)

    static func read() -> Bool? {
        guard let text = try? String(contentsOfFile: configPath, encoding: .utf8) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = pattern.firstMatch(in: text, range: range),
              let valueRange = Range(match.range(at: 2), in: text) else { return nil }
        return text[valueRange] == "true"
    }

    /// Rewrites the single enabled= value and reloads AeroSpace. Returns false if nothing changed.
    @discardableResult
    static func write(_ enabled: Bool) -> Bool {
        guard let text = try? String(contentsOfFile: configPath, encoding: .utf8) else { return false }
        let range = NSRange(text.startIndex..., in: text)
        let updated = pattern.stringByReplacingMatches(in: text, range: range, withTemplate: "$1\(enabled)")
        if updated == text { return false }
        do {
            try updated.write(toFile: configPath, atomically: true, encoding: .utf8)
        } catch {
            log("could not write config: \(error.localizedDescription)")
            return false
        }
        reloadAerospace()
        return true
    }

    static func reloadAerospace() {
        for path in ["/opt/homebrew/bin/aerospace", "/usr/local/bin/aerospace"] where FileManager.default.fileExists(atPath: path) {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: path)
            task.arguments = ["reload-config", "--no-gui"]
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            try? task.run()
            task.waitUntilExit()
            return
        }
    }
}

var pausedByGuard = FileManager.default.fileExists(atPath: markerPath)

func setPaused(_ paused: Bool) {
    if paused {
        FileManager.default.createFile(atPath: markerPath, contents: nil)
    } else {
        try? FileManager.default.removeItem(atPath: markerPath)
    }
    pausedByGuard = paused
}

func tick() {
    let alerts = alertWindowsOnScreen()
    if !alerts.isEmpty {
        if !pausedByGuard && Ffm.read() == true {
            setPaused(true)
            Ffm.write(false)
            log("paused focus-follows-mouse for \(Set(alerts).sorted().joined(separator: ", "))")
        }
    } else if pausedByGuard {
        setPaused(false)
        if Ffm.write(true) { log("restored focus-follows-mouse") }
    }
}

// --print lists what the guard currently sees, for checking detection against a real prompt.
if CommandLine.arguments.contains("--print") {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    for window in windows {
        let owner = window[kCGWindowOwnerName as String] as? String ?? "?"
        let layer = window[kCGWindowLayer as String] as? Int ?? 0
        let bounds = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
        let mark = alertOwners.contains(owner) ? "ALERT" : "     "
        print("\(mark)  layer \(layer)\t\(owner)\t\(bounds["Width"] ?? "?")x\(bounds["Height"] ?? "?")")
    }
    print("\nfocus-follows-mouse.enabled = \(Ffm.read().map(String.init(describing:)) ?? "not found")")
    exit(0)
}

// One instance only: AeroSpace restarts and relaunches should not stack up guards.
let lockDescriptor = open(lockPath, O_CREAT | O_RDWR, 0o644)
if lockDescriptor < 0 || flock(lockDescriptor, LOCK_EX | LOCK_NB) != 0 {
    exit(0)
}

// A guard that died while paused leaves the config off; put it back before watching.
if pausedByGuard && alertWindowsOnScreen().isEmpty {
    setPaused(false)
    if Ffm.write(true) { log("restored focus-follows-mouse after restart") }
}

log("watching for permission dialogs")
if CommandLine.arguments.contains("--once") {
    tick()
    exit(0)
}
Timer.scheduledTimer(withTimeInterval: pollSeconds, repeats: true) { _ in tick() }
RunLoop.main.run()
