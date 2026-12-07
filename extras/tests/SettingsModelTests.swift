// Tests for the Settings window's model: what each control does to settings.json.
// Built and run by tests/run.sh together with swift/app/Kit.swift and
// swift/app/SettingsModel.swift.
import Foundation

var failures = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() {
        failures += 1
        print("FAIL line \(line): \(message)")
    }
}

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

print(failures == 0 ? "SettingsModel: all checks passed" : "SettingsModel: \(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
