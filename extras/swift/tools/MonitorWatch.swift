// Keeps the rendered aerospace.toml matched to this machine.
//
// aerospace.toml can only pin each workspace number to a fixed monitor, so it
// cannot say "1, 4, 7 on the first monitor with three plugged in but 1, 3, 5
// with two". This watches for a monitor being plugged in or unplugged (or the
// lid closing), and for edits to the shared template or settings.json, and then
// runs `workflow.py monitor-layout`, which re-renders aerospace.toml for the
// monitors now connected and reloads AeroSpace.
import CoreGraphics
import Foundation

// The extras' folder on this machine; AEROSPACE_EXTRAS_DIR points it elsewhere for testing.
let kitDir = ProcessInfo.processInfo.environment["AEROSPACE_EXTRAS_DIR"] ?? NSHomeDirectory() + "/.config/aerospace-extras"
let workflowPath = kitDir + "/workflow.py"
let settingsPath = kitDir + "/settings.json"
// The shared template in the repo, found through the workflow.py link that
// install.sh makes: <repo>/extras/scripts/workflow.py -> <repo>/extras/config.
let templatePath = URL(fileURLWithPath: workflowPath).resolvingSymlinksInPath()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("config/aerospace.toml").path
let lockPath = kitDir + "/.monitor-watch.lock"
let logPath = kitDir + "/monitor-watch.log"
let pollSeconds: TimeInterval = 2
// AeroSpace notices a new monitor a moment after macOS does; the second run
// catches the case where the first one still saw the old list.
let runDelays: [TimeInterval] = [2, 8]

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

/// The displays macOS is drawing to right now. Only compared with the last
/// reading to notice a change; the monitor names come from AeroSpace.
func activeDisplays() -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
    return Array(ids.prefix(Int(count))).sorted()
}

/// When the template and settings.json were last saved; nil for a missing file.
func configEdits() -> [Date?] {
    [templatePath, settingsPath].map { path in
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}

func python() -> String {
    for path in ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
    where FileManager.default.isExecutableFile(atPath: path) {
        return path
    }
    return "/usr/bin/python3"
}

func runLayout() {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: python())
    task.arguments = [workflowPath, "monitor-layout"]
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = pipe
    do {
        try task.run()
    } catch {
        log("could not run workflow.py: \(error.localizedDescription)")
        return
    }
    let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    task.waitUntilExit()
    let summary = output.trimmingCharacters(in: .whitespacesAndNewlines)
    log(task.terminationStatus == 0 ? summary : "monitor-layout failed (\(task.terminationStatus)): \(summary)")
}

// --once runs the layout a single time, for checking the watcher by hand.
if CommandLine.arguments.contains("--once") {
    runLayout()
    exit(0)
}

// One instance only, so relaunches do not stack up watchers.
let lockDescriptor = open(lockPath, O_CREAT | O_RDWR, 0o644)
if lockDescriptor < 0 || flock(lockDescriptor, LOCK_EX | LOCK_NB) != 0 {
    exit(0)
}

var lastSeen = activeDisplays()
var lastEdits = configEdits()
log("watching monitors (\(lastSeen.count) connected) and \(templatePath)")
runLayout()

Timer.scheduledTimer(withTimeInterval: pollSeconds, repeats: true) { _ in
    let edits = configEdits()
    if edits != lastEdits {
        lastEdits = edits
        log("template or settings.json changed")
        runLayout()
    }
    let now = activeDisplays()
    guard now != lastSeen else { return }
    log("monitors changed: \(lastSeen.count) -> \(now.count)")
    lastSeen = now
    for delay in runDelays {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { runLayout() }
    }
}
RunLoop.main.run()
