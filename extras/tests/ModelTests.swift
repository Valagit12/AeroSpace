// Tests for the app's models: what each Settings control does to settings.json,
// and the setup window's shortcuts and gaps. Built and run by tests/run.sh.
import Foundation

/// A model loaded as if from `workflow.py settings show`.
func model(settings: [String: Any] = [:], connected: [String] = ["Laptop", "Left"]) -> SettingsModel {
    let show: [String: Any] = [
        "settings": settings,
        "shared": [
            "gaps.outer.top": 2,
            "accordion-padding": 30,
            "focus-follows-mouse.enabled": false,
            "default-root-container-layout": "tiles",
            "persistent-workspaces": ["1", "2"],
            "mode.main.binding.alt-cmd-1": "workspace 1",
            "mode.service.binding.r": ["flatten-workspace-tree", "mode main"],
        ],
        "connected_monitors": connected,
        "aerospace_running": true,
        "active": false,
    ]
    let model = SettingsModel()
    try! model.apply(show: try! JSONSerialization.data(withJSONObject: show))
    return model
}

func payload(_ model: SettingsModel) -> [String: Any] {
    try! JSONSerialization.jsonObject(with: model.payload()) as! [String: Any]
}

// Values: this Mac's own, or the shared one.
do {
    let m = model(settings: ["aerospace": ["gaps.outer.top": 8, "mode.main.binding.alt-cmd-1": NSNull()]])
    check(m.value("gaps.outer.top") == .integer(8), "override wins")
    check(m.value("accordion-padding") == .integer(30), "shared value shows through")
    check(m.source("gaps.outer.top") == .changed, "changed source")
    check(m.source("mode.main.binding.alt-cmd-1") == .removed, "removed source")
    check(m.value("mode.main.binding.alt-cmd-1") == nil, "removed has no value")
    check(!m.hasChanges, "nothing changed yet")
}

// Setting, resetting, removing.
do {
    let m = model()
    m.set("accordion-padding", .integer(50))
    check(m.hasChanges && m.source("accordion-padding") == .changed, "set marks a change")
    m.set("accordion-padding", .integer(30))
    check(!m.hasChanges && m.overrides["accordion-padding"] == nil, "setting the shared value again drops the override")
    m.set("focus-follows-mouse.enabled", .bool(true))
    m.reset("focus-follows-mouse.enabled")
    check(m.overrides.isEmpty, "reset drops the override")
    m.remove("persistent-workspaces")
    check(m.overrides["persistent-workspaces"] == .null, "removing a shared key writes null")
    m.set("brand-new.option", .string("x"))
    check(m.source("brand-new.option") == .added, "a key the shared config lacks is added")
    m.remove("brand-new.option")
    check(m.overrides["brand-new.option"] == nil, "removing an added key just drops it")
    m.revert()
    check(!m.hasChanges, "revert goes back to what was saved")
}

// Monitors.
do {
    let m = model(settings: ["monitor_order": ["Desk", "Left"]])
    check(m.monitors == ["Desk", "Left", "Laptop"], "saved order, then unlisted connected monitors: \(m.monitors)")
    check(m.workspaces(for: "Left") == "1, 3, 5, \u{2026}", "Left is first connected: \(m.workspaces(for: "Left") ?? "nil")")
    check(m.workspaces(for: "Laptop") == "2, 4, 6, \u{2026}", "Laptop second: \(m.workspaces(for: "Laptop") ?? "nil")")
    check(m.workspaces(for: "Desk") == nil, "a disconnected monitor gets no workspaces")
    m.moveMonitor("Laptop", by: -1)
    check(m.monitorOrder == ["Desk", "Laptop", "Left"], "move up lists everything: \(m.monitorOrder)")
    m.moveMonitors(from: IndexSet(integer: 0), to: 3)
    check(m.monitorOrder == ["Laptop", "Left", "Desk"], "drag to the end: \(m.monitorOrder)")
    m.forgetMonitor("Laptop")
    check(m.monitors == ["Left", "Desk", "Laptop"], "a forgotten connected monitor goes after the listed ones: \(m.monitors)")
    m.addMonitor("  Office  ")
    check(m.monitorOrder.last == "Office", "added by name, trimmed")
    m.addMonitor("Office")
    check(m.monitorOrder.filter { $0 == "Office" }.count == 1, "no duplicates")
}

// Without AeroSpace running, as during setup, macOS says which screens are connected.
do {
    SettingsModel.screenNames = { ["Built-in Retina Display", "Desk"] }
    let m = SettingsModel()
    let show: [String: Any] = ["settings": ["monitor_order": ["Desk", "Away"]], "connected_monitors": [], "aerospace_running": false]
    try! m.apply(show: try! JSONSerialization.data(withJSONObject: show))
    check(m.connected == ["Built-in Retina Display", "Desk"], "screens from macOS: \(m.connected)")
    check(m.workspaces(for: "Desk") == "1, 3, 5, \u{2026}", "Desk is first in the order: \(m.workspaces(for: "Desk") ?? "nil")")
    check(m.workspaces(for: "Built-in Retina Display") == "2, 4, 6, \u{2026}", "the laptop screen counts as connected")
    check(m.workspaces(for: "Away") == nil, "a monitor macOS does not have is still not connected")
    check(model(connected: ["Left"]).connected == ["Left"], "while AeroSpace runs, its own list is used")
}

// Key bindings.
do {
    let m = model()
    check(m.bindings.map(\.shortcut) == ["alt-cmd-1", "r"], "main mode first: \(m.bindings.map(\.shortcut))")
    check(m.bindings.last?.commands == ["flatten-workspace-tree", "mode main"], "a list of commands")
    m.setBinding(mode: "main", shortcut: "alt-cmd-2", commands: ["workspace 2"], replacing: nil)
    check(m.overrides["mode.main.binding.alt-cmd-2"] == .string("workspace 2"), "one command is a string")
    m.setBinding(mode: "main", shortcut: "alt-cmd-9", commands: ["workspace 1", "mode main"], replacing: "mode.main.binding.alt-cmd-1")
    check(m.overrides["mode.main.binding.alt-cmd-1"] == .null, "renaming a shared binding removes the old one")
    check(m.overrides["mode.main.binding.alt-cmd-9"] == .array([.string("workspace 1"), .string("mode main")]), "several commands are a list")
    m.setBinding(mode: "resize", shortcut: "h", commands: ["resize width -50"], replacing: nil)
    check(m.modes == ["main", "resize", "service"], "new modes appear: \(m.modes)")
    check(m.bindings.first { $0.key == "mode.main.binding.alt-cmd-1" }?.source == .removed, "removed bindings stay listed")
}

// Advanced lists everything the other tabs do not.
do {
    let m = model()
    let keys = m.advanced.map(\.key)
    check(keys == ["persistent-workspaces"], "only options without a tab of their own: \(keys)")
    m.set("on-window-detected", .array([]))
    check(m.advanced.map(\.key) == ["on-window-detected", "persistent-workspaces"], "added options appear")
}

// JSON text as the Advanced editor reads and writes it.
do {
    check(JSONValue(jsonText: "\"tiles\"") == .string("tiles"), "a string")
    check(JSONValue(jsonText: "8") == .integer(8), "an integer stays an integer")
    check(JSONValue(jsonText: "2.5") == .number(2.5), "a float")
    check(JSONValue(jsonText: "true") == .bool(true), "a bool is not the number 1")
    check(JSONValue(jsonText: "tiles") == nil, "text without quotes is refused")
    check(JSONValue.array([.string("a"), .integer(1)]).jsonText == "[\"a\",1]", "written back as JSON")
}

// What Save sends.
do {
    let m = model(settings: ["monitor_order": ["Left"]])
    m.set("gaps.outer.top", .integer(12))
    m.remove("mode.service.binding.r")
    let sent = payload(m)
    check(sent["monitor_order"] as? [String] == ["Left"], "order sent")
    let aerospace = sent["aerospace"] as? [String: Any]
    check(aerospace?["gaps.outer.top"] as? Int == 12, "value sent")
    check(aerospace?["mode.service.binding.r"] is NSNull, "a removal is sent as null")
}

// Setup: shortcuts written the way macOS menus write them.
do {
    check(KeyText.pretty("alt-cmd-shift-slash") == "\u{2325}\u{21E7}\u{2318}/", "modifiers in macOS order: \(KeyText.pretty("alt-cmd-shift-slash"))")
    check(KeyText.pretty("ctrl-alt-left") == "\u{2303}\u{2325}\u{2190}", "arrows")
    check(KeyText.pretty("cmd-h") == "\u{2318}H", "letters in capitals")
    check(KeyText.pretty("alt-cmd-leftSquareBracket") == "\u{2325}\u{2318}[", "named keys")
    check(KeyText.pretty("f12") == "F12", "no modifiers")
}

/// A model whose shared config binds the usual families of shortcuts.
func bound() -> SettingsModel {
    var shared: [String: Any] = ["gaps.inner.horizontal": 2, "gaps.inner.vertical": 2]
    for side in ["top", "bottom", "left", "right"] { shared["gaps.outer.\(side)"] = 2 }
    for direction in ["left", "down", "up", "right"] {
        shared["mode.main.binding.alt-cmd-\(direction)"] = "focus --wrap-around \(direction)"
        shared["mode.main.binding.alt-cmd-shift-\(direction)"] = "move \(direction)"
    }
    for n in 1...9 { shared["mode.main.binding.alt-cmd-\(n)"] = "workspace \(n)" }
    shared["mode.main.binding.alt-cmd-shift-semicolon"] = "mode service"
    shared["mode.service.binding.s"] = ["exec-and-forget open aerospace-extras://settings", "mode main"]
    let model = SettingsModel()
    try! model.apply(show: try! JSONSerialization.data(withJSONObject: ["shared": shared, "settings": [:]]))
    return model
}

// Setup: the shortcuts worth knowing, as this Mac binds them.
do {
    let m = bound()
    let setup = Setup(settings: m)
    let titles = setup.highlights.map(\.title)
    check(titles.count == 4, "focus, move, workspaces and service mode: \(titles)")
    let focus = setup.highlights.first
    check(focus?.modifiers == "\u{2325}\u{2318}" && focus?.keys == "\u{2190} \u{2193} \u{2191} \u{2192}", "focus shown once for all four arrows: \(String(describing: focus))")
    check(setup.highlights[1].modifiers == "\u{2325}\u{21E7}\u{2318}", "move uses shift too")
    check(setup.highlights[2].keys == "1 \u{2026} 9", "workspaces as a range")
    check(titles.last?.contains("S for Settings") == true, "service mode says how to open Settings: \(titles.last ?? "")")
    m.set("mode.main.binding.alt-cmd-5", .string("workspace 50"))
    check(!setup.highlights.map(\.title).contains("Go to workspace 1 to 9"), "a broken family is left out rather than shown wrong")
    m.setBinding(mode: "main", shortcut: "ctrl-up", commands: ["move up"], replacing: "mode.main.binding.alt-cmd-shift-up")
    check(!setup.highlights.map(\.title).contains("Move the window in that direction"), "a family with mixed modifiers is left out")
    m.remove("mode.service.binding.s")
    check(setup.highlights.last?.title.contains("Settings") == false, "no Settings key, no mention of it")
    m.remove("mode.main.binding.alt-cmd-shift-semicolon")
    check(!setup.highlights.contains { $0.title.hasPrefix("Service mode") }, "an unbound shortcut is not shown")
}

// Setup: one number for several gaps.
do {
    let m = bound()
    let setup = Setup(settings: m)
    check(setup.gap(Setup.edgeGapKeys) == 2 && !setup.gapsDiffer(Setup.edgeGapKeys), "edges all 2")
    setup.setGap(Setup.edgeGapKeys, 8)
    check(Setup.edgeGapKeys.allSatisfy { m.value($0) == .integer(8) }, "sets every edge")
    setup.setGap(Setup.edgeGapKeys, 2)
    check(m.overrides.isEmpty, "back to the shared value drops the changes")
    m.set("gaps.outer.top", .integer(20))
    check(setup.gapsDiffer(Setup.edgeGapKeys), "one edge different")
    m.set("gaps.outer.top", .array([.object(["monitor": .object(["main": .integer(30)])]), .integer(5)]))
    check(setup.gapsDiffer(Setup.edgeGapKeys), "per-monitor gaps count as different")
}

finishTests("Models")
