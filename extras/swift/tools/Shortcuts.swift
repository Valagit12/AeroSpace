// Shows every AeroSpace shortcut in one window, read from the running config so the
// list never goes stale: change a binding in aerospace.toml and the next popup has it.
// Bound to Option+Command+? (alt-cmd-shift-slash). Any key, a click, or pressing the
// shortcut again closes it.
import Cocoa

// The extras' folder on this machine; AEROSPACE_EXTRAS_DIR points it elsewhere for testing.
let kitDir = ProcessInfo.processInfo.environment["AEROSPACE_EXTRAS_DIR"] ?? NSHomeDirectory() + "/.config/aerospace-extras"
let pidPath = kitDir + "/.shortcuts.pid"
let defaultPath = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/local/sbin:/usr/bin:/bin:/usr/sbin:/sbin"

// MARK: - Reading the config

struct Binding {
    let mode: String
    let modifiers: [String]   // as written in the config, e.g. ["alt", "cmd", "shift"]
    let key: String           // e.g. "1", "left", "leftSquareBracket"
    let commands: [String]
}

func aerospace(_ args: [String]) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["aerospace"] + args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = defaultPath + ":" + (env["PATH"] ?? "")
    process.environment = env
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return nil }
    return String(data: data, encoding: .utf8)
}

func loadBindings() -> [Binding] {
    let modes = (aerospace(["config", "--get", "mode", "--keys"]) ?? "main")
        .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    var bindings: [Binding] = []
    for mode in modes {
        guard let json = aerospace(["config", "--get", "mode.\(mode).binding", "--json"])?.data(using: .utf8),
              let table = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { continue }
        for (combo, value) in table {
            // AeroSpace prints a list of commands as one string joined by "; ".
            let joined = (value as? String) ?? (value as? [String])?.joined(separator: "; ") ?? ""
            var commands = joined.components(separatedBy: "; ")
                .map { $0.split(separator: " ").joined(separator: " ") }
                .filter { !$0.isEmpty }
            // Every key in a side mode ends by going back to main; that's said once in
            // the column heading instead of on every row.
            if mode != "main", commands.count > 1, commands.last == "mode main" { commands.removeLast() }
            let parts = combo.split(separator: "-").map(String.init)
            bindings.append(Binding(mode: mode, modifiers: Array(parts.dropLast()), key: parts.last ?? combo, commands: commands))
        }
    }
    return bindings
}

// MARK: - Collapsing rows
//
// ⌥⌘1 … ⌥⌘9 all do "workspace N", so they show as one row "⌥⌘ 1–9  Go to that
// workspace". The part that changes (digit, arrow, bracket) becomes "#" in the command,
// and bindings that end up with the same command and modifiers share a row.

let directionKeys = ["left": "left", "down": "down", "up": "up", "right": "right",
                     "h": "left", "j": "down", "k": "up", "l": "right"]
let prevNextKeys = ["leftSquareBracket": "prev", "rightSquareBracket": "next"]
let keyOrder = ["left", "h", "down", "j", "up", "k", "right", "l", "leftSquareBracket", "rightSquareBracket"]

/// The word in the command that the key stands for, if there is one.
func slotWord(_ binding: Binding) -> String? {
    guard binding.commands.count == 1 else { return nil }
    let words = binding.commands[0].split(separator: " ").map(String.init)
    let candidate: String?
    if binding.key.count == 1, binding.key.first!.isNumber {
        candidate = binding.key
    } else {
        candidate = directionKeys[binding.key] ?? prevNextKeys[binding.key]
    }
    guard let word = candidate, words.contains(word) else { return nil }
    return word
}

struct Row {
    let mode: String
    let keys: String
    let commands: [String]   // with "#" where a collapsed row's keys differ
}

func rows(from bindings: [Binding]) -> [Row] {
    var groups: [String: (template: [String], members: [Binding])] = [:]
    for binding in bindings {
        var template = binding.commands
        var id = binding.key   // a binding with no slot only groups with itself
        if let word = slotWord(binding) {
            template = [template[0].split(separator: " ").map { $0 == word ? "#" : String($0) }.joined(separator: " ")]
            id = "#"
        }
        id = [binding.mode, binding.modifiers.joined(separator: "-"), template.joined(separator: "; "), id].joined(separator: "|")
        groups[id, default: (template, [])].members.append(binding)
    }
    return groups.values.map { group in
        let members = group.members.sorted { a, b in
            if let x = Int(a.key), let y = Int(b.key) { return x < y }
            return (keyOrder.firstIndex(of: a.key) ?? 99) < (keyOrder.firstIndex(of: b.key) ?? 99)
        }
        let first = members[0]
        return Row(mode: first.mode, keys: keyLabel(modifiers: first.modifiers, keys: members.map(\.key)),
                   commands: members.count > 1 ? group.template : first.commands)
    }
}

// MARK: - Key glyphs

let modifierGlyphs = ["alt": "⌥", "cmd": "⌘", "shift": "⇧", "ctrl": "⌃"]
let keyGlyphs = ["left": "←", "right": "→", "up": "↑", "down": "↓",
                 "leftSquareBracket": "[", "rightSquareBracket": "]", "slash": "/", "backslash": "\\",
                 "comma": ",", "period": ".", "semicolon": ";", "quote": "'", "backtick": "`",
                 "minus": "−", "equal": "=", "tab": "Tab", "esc": "Esc", "space": "Space",
                 "enter": "Return", "backspace": "Delete"]

func keyLabel(modifiers: [String], keys: [String]) -> String {
    let mods = modifiers.map { modifierGlyphs[$0] ?? $0 }.joined()
    let glyphs = keys.map { keyGlyphs[$0] ?? $0.uppercased() }
    let digits = keys.compactMap(Int.init)
    let body: String
    if digits.count == keys.count, digits.count > 2, digits.last! - digits.first! == digits.count - 1 {
        body = "\(digits.first!)–\(digits.last!)"
    } else if keys.allSatisfy({ ["left", "right", "up", "down"].contains($0) }) {
        body = glyphs.joined()
    } else {
        body = glyphs.joined(separator: " ")
    }
    return mods.isEmpty ? body : mods + " " + body
}

// MARK: - Plain words

enum Section: Int, CaseIterable {
    case windows, workspaces, monitors, layout, other
    var title: String { ["Windows", "Workspaces", "Monitors", "Layout", "Other"][rawValue] }
}

func section(of command: String) -> Section {
    let words = command.split(separator: " ").map(String.init)
    switch words.first ?? "" {
    case "focus", "move", "swap", "join-with", "fullscreen", "resize", "close", "close-all-windows-but-current":
        return .windows
    case "workspace", "move-node-to-workspace", "workspace-back-and-forth":
        return .workspaces
    case "focus-monitor", "move-node-to-monitor", "move-workspace-to-monitor":
        return .monitors
    case "layout":
        return words.contains("floating") ? .windows : .layout
    case "flatten-workspace-tree", "balance-sizes":
        return .layout
    case "exec-and-forget":
        return command.contains("ws-group.sh") ? .workspaces : .other
    default:
        return .other
    }
}

/// One AeroSpace command in plain words, or nil when it isn't one this knows (the row
/// then shows the command itself). "#" is the part that changes across a collapsed row.
func phrase(_ command: String) -> String? {
    let words = command.split(separator: " ").map(String.init).filter { !$0.hasPrefix("--") }
    let arg = words.count > 1 ? words[1] : ""
    let direction = arg == "#" ? "in that direction" : "to the \(arg)"
    let monitor = arg == "#" ? "previous / next" : (arg == "prev" ? "previous" : arg)
    let workspace = arg == "#" ? "that workspace" : "workspace \(arg)"
    switch words.first ?? "" {
    case "focus": return "Focus the window \(direction)"
    case "move": return "Move the window \(direction)"
    case "swap": return "Swap places with the window \(direction)"
    case "join-with": return "Pair with the window \(direction) (a split inside the split)"
    case "workspace": return "Go to \(workspace)"
    case "move-node-to-workspace": return "Send the window to \(workspace)"
    case "workspace-back-and-forth": return "Jump back to the last workspace you were on"
    case "focus-monitor": return "Focus the \(monitor) monitor"
    case "move-node-to-monitor": return "Send the window to the \(monitor) monitor"
    case "move-workspace-to-monitor": return "Send the whole workspace to the \(monitor) monitor"
    case "resize":
        guard let amount = words.last else { return nil }
        return amount.hasPrefix("-") ? "Shrink the window" : "Grow the window"
    case "fullscreen": return "Fullscreen on / off"
    case "close": return "Close the window"
    case "close-all-windows-but-current": return "Close every other window on this workspace"
    case "balance-sizes": return "Make all windows the same size"
    case "flatten-workspace-tree": return "Reset the layout (undo all splits on this workspace)"
    case "reload-config": return "Reload aerospace.toml"
    case "layout":
        if words.contains("floating") { return "Float the window / put it back in the tiles" }
        if words.contains("tiles") { return "Tiles: windows side by side (again: flip direction)" }
        if words.contains("accordion") { return "Accordion: windows stacked (again: flip direction)" }
        return nil
    case "mode":
        return arg == "main" ? "Back to normal keys" : "Enter \(arg) mode (keys in the \(arg) column)"
    case "exec-and-forget":
        if command.contains("bin/shortcuts") { return "Show this list" }
        guard command.contains("ws-group.sh"), let last = words.last else { return nil }
        // A set has one workspace per monitor plugged in (see ws-group.sh).
        let size = max(1, NSScreen.screens.count)
        func set(_ n: Int) -> String {
            let base = (n - 1) / size * size
            return (1...size).map { String(base + $0) }.joined(separator: ", ")
        }
        if last == "#" { return "Show its set, one per monitor (5 shows \(set(5)))" }
        guard let n = Int(last) else { return nil }
        return "Show workspaces \(set(n)), one per monitor"
    default:
        return nil
    }
}

// MARK: - Window

let panelBackground = NSColor(white: 1, alpha: 0.12)

func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = NSFont.systemFont(ofSize: size, weight: weight)
    field.textColor = color
    return field
}

func keyCap(_ text: String) -> NSView {
    let field = label(text, size: 13, weight: .medium)
    field.translatesAutoresizingMaskIntoConstraints = false
    let cap = NSView()
    cap.wantsLayer = true
    cap.layer?.backgroundColor = panelBackground.cgColor
    cap.layer?.cornerRadius = 5
    cap.addSubview(field)
    NSLayoutConstraint.activate([
        field.leadingAnchor.constraint(equalTo: cap.leadingAnchor, constant: 7),
        field.trailingAnchor.constraint(equalTo: cap.trailingAnchor, constant: -7),
        field.topAnchor.constraint(equalTo: cap.topAnchor, constant: 3),
        field.bottomAnchor.constraint(equalTo: cap.bottomAnchor, constant: -3),
    ])
    return cap
}

struct Block {
    let title: String
    var note: String? = nil
    let rows: [Row]
}

/// One grid per column, so descriptions line up across the blocks in it.
func column(_ blocks: [Block]) -> NSView {
    let grid = NSGridView(numberOfColumns: 2, rows: 0)
    grid.rowSpacing = 7
    grid.columnSpacing = 12
    for (index, block) in blocks.enumerated() {
        let header = grid.addRow(with: [label(block.title.uppercased(), size: 11, weight: .bold, color: .secondaryLabelColor)])
        header.mergeCells(in: NSRange(location: 0, length: 2))
        header.topPadding = index == 0 ? 0 : 16
        header.bottomPadding = 2
        if let note = block.note {
            let noteRow = grid.addRow(with: [label(note, size: 11, color: .secondaryLabelColor)])
            noteRow.mergeCells(in: NSRange(location: 0, length: 2))
            noteRow.bottomPadding = 2
        }
        for row in block.rows {
            let text = row.commands.map { phrase($0) ?? $0 }.joined(separator: ", then ")
            let description = NSTextField(wrappingLabelWithString: text)
            description.font = NSFont.systemFont(ofSize: 13)
            description.preferredMaxLayoutWidth = 260
            grid.addRow(with: [keyCap(row.keys), description]).yPlacement = .center
        }
    }
    grid.column(at: 0).xPlacement = .leading
    // Columns are as tall as the tallest one; the spacer takes the extra height so
    // the rows don't spread apart.
    let spacer = NSView()
    spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
    let stack = NSStackView(views: [grid, spacer])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 0
    return stack
}

func buildContent() -> NSView {
    let all = rows(from: loadBindings())
    let main = all.filter { $0.mode == "main" }
    let entryKeys = Dictionary(all.compactMap { row -> (String, String)? in
        guard row.mode == "main", let command = row.commands.first, command.hasPrefix("mode ") else { return nil }
        return (String(command.dropFirst(5)), row.keys)
    }, uniquingKeysWith: { first, _ in first })

    func mainBlock(_ wanted: Section) -> Block? {
        let picked = main.filter { section(of: $0.commands.first ?? "") == wanted }
        return picked.isEmpty ? nil : Block(title: wanted.title, rows: picked.sorted(by: rowOrder))
    }
    var columns: [NSView] = [
        column([Section.windows, .monitors].compactMap(mainBlock)),
        column([Section.workspaces, .layout, .other].compactMap(mainBlock)),
    ]
    for mode in Set(all.map(\.mode)).subtracting(["main"]).sorted() {
        let picked = all.filter { $0.mode == mode }.sorted(by: rowOrder)
        let entry = entryKeys[mode].map { "Press \($0) first, then one key. You're back to normal after it." }
        columns.append(column([Block(title: "\(mode) mode", note: entry, rows: picked)]))
    }

    let title = label("AeroSpace shortcuts", size: 17, weight: .semibold)
    let legend = label("⌥ Option    ⌘ Command    ⇧ Shift    ⌃ Control", size: 12, color: .secondaryLabelColor)
    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let top = NSStackView(views: [title, spacer, legend])
    top.orientation = .horizontal

    let body = NSStackView(views: columns)
    body.orientation = .horizontal
    body.alignment = .top
    body.spacing = 36

    let footer = label("Press any key or click to close", size: 11, color: .tertiaryLabelColor)
    let stack = NSStackView(views: [top, body, footer])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 20
    stack.edgeInsets = NSEdgeInsets(top: 22, left: 26, bottom: 18, right: 26)
    top.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
    return stack
}

/// Rows in a block go in the order of `verbs` below (focus before move, and so on),
/// then by key.
func rowOrder(_ a: Row, _ b: Row) -> Bool {
    let verbs = ["focus", "move", "swap", "join-with", "resize", "fullscreen", "layout", "close", "close-all-windows-but-current",
                 "workspace", "move-node-to-workspace", "exec-and-forget", "workspace-back-and-forth",
                 "focus-monitor", "move-node-to-monitor", "move-workspace-to-monitor",
                 "flatten-workspace-tree", "balance-sizes", "reload-config", "mode"]
    func rank(_ row: Row) -> Int {
        let verb = row.commands.first?.split(separator: " ").first.map(String.init) ?? ""
        return verbs.firstIndex(of: verb) ?? verbs.count
    }
    return rank(a) != rank(b) ? rank(a) < rank(b) : a.keys.count != b.keys.count ? a.keys.count < b.keys.count : a.keys < b.keys
}

final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) { NSApp.terminate(nil) }
    override func mouseDown(with event: NSEvent) { NSApp.terminate(nil) }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var panel: Panel!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let content = buildContent()
        let size = content.fittingSize
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main!
        let visible = screen.visibleFrame
        let frame = NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                           width: size.width, height: size.height)

        panel = Panel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.delegate = self

        let backdrop = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        backdrop.material = .hudWindow
        backdrop.state = .active
        backdrop.blendingMode = .behindWindow
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 14
        backdrop.layer?.masksToBounds = true
        content.frame = backdrop.bounds
        content.autoresizingMask = [.width, .height]
        backdrop.addSubview(content)
        panel.contentView = backdrop

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        // A click in another app never reaches this panel, so watch for it here.
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in NSApp.terminate(nil) }
    }

    func windowDidResignKey(_ notification: Notification) { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) { try? FileManager.default.removeItem(atPath: pidPath) }
}

// MARK: - Start

/// Pressing the shortcut while the list is up starts a second copy. That copy closes
/// the first and quits, so the same key both opens and closes the list.
func closeRunningCopy() -> Bool {
    guard let text = try? String(contentsOfFile: pidPath, encoding: .utf8),
          let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid != getpid() else { return false }
    var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0,
          URL(fileURLWithPath: String(cString: buffer)).lastPathComponent == "shortcuts" else { return false }
    kill(pid, SIGTERM)
    try? FileManager.default.removeItem(atPath: pidPath)
    return true
}

if closeRunningCopy() { exit(0) }
try? String(getpid()).write(toFile: pidPath, atomically: true, encoding: .utf8)

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
