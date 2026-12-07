// Drives the Settings window end to end against a fake AeroSpace: loads through
// workflow.py, edits like a person would, saves, and checks what reached
// settings.json and aerospace.toml. Renders every tab and editor to PNGs along
// the way, so what the window looks like can be checked too.
//
// Built and run by tests/run.sh, which sets AEROSPACE_EXTRAS_DIR to an empty
// folder and AEROSPACE_BIN to tests/fake-aerospace.
//   SettingsWindowTest IMAGE_DIR
import AppKit
import SwiftUI

let imageDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
var failures = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() {
        failures += 1
        print("FAIL line \(line): \(message)")
    }
}

/// Lets the async work the window does (workflow.py runs) finish.
func wait(until condition: () -> Bool, timeout: TimeInterval = 30) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    return condition()
}

func render<V: View>(_ view: V, _ name: String, size: NSSize = NSSize(width: 780, height: 620)) {
    print("rendering \(name)")
    let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    hosting.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = hosting
    // SwiftUI lays out and fills tables over a few run loop turns.
    for _ in 0..<4 {
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    }
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
        return check(false, "could not render \(name)")
    }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    let url = imageDir.appendingPathComponent("\(name).png")
    check((try? bitmap.representation(using: .png, properties: [:])?.write(to: url)) != nil, "could not write \(url.path)")
}

func file(_ name: String) -> String {
    (try? String(contentsOfFile: kitDir + "/" + name, encoding: .utf8)) ?? ""
}

NSApplication.shared.setActivationPolicy(.prohibited)
NSApp.appearance = NSAppearance(named: .aqua)

// 1. Open: everything comes from workflow.py settings show.
let model = SettingsModel()
model.load()
check(wait { model.isLoaded || model.error != nil }, "loads")
check(model.error == nil, "loads without an error: \(model.error ?? "")")
check(model.connected == ["Built-in Display", "Desk Monitor"], "sees the connected monitors: \(model.connected)")
check(model.shared["gaps.outer.top"] == .integer(2), "reads the shared config")
check(!model.active && model.aerospaceRunning, "knows AeroSpace runs another config")
for tab in SettingsTab.allCases { render(SettingsView(model: model, tab: tab), "1-opened-\(tab.rawValue)") }

// 2. Edit.
model.moveMonitor("Desk Monitor", by: -1)
model.addMonitor("Office Display")
model.set("gaps.outer.top", .integer(12))
model.set("focus-follows-mouse.enabled", .bool(true))
model.set("default-root-container-layout", .string("accordion"))
model.setBinding(mode: "main", shortcut: "alt-cmd-enter", commands: ["exec-and-forget open -n -a Terminal"], replacing: nil)
model.remove("mode.service.binding.backspace")
model.set("persistent-workspaces", .array(["1", "2", "3"].map(JSONValue.string)))
check(model.hasChanges, "edits are unsaved changes")
for tab in SettingsTab.allCases { render(SettingsView(model: model, tab: tab), "2-edited-\(tab.rawValue)") }
render(
    BindingEditor(model: model, draft: BindingDraft(original: nil, mode: "main", shortcut: "alt-cmd-x", commands: "workspace 3\nmode main"), done: {}),
    "3-shortcut-editor", size: NSSize(width: 520, height: 360)
)
render(
    BindingEditor(model: model, draft: BindingDraft(original: nil, mode: "main", shortcut: "alt-cmd-enter", commands: "workspace 3"), done: {}),
    "3-shortcut-editor-taken", size: NSSize(width: 520, height: 360)
)
render(
    OptionEditor(model: model, draft: OptionDraft(original: nil, key: "on-focus-changed", value: "[\"move-mouse window-lazy-center\"]"), done: {}),
    "3-option-editor", size: NSSize(width: 520, height: 380)
)
render(
    OptionEditor(model: model, draft: OptionDraft(original: nil, key: "on-focus-changed", value: "yes"), done: {}),
    "3-option-editor-invalid", size: NSSize(width: 520, height: 380)
)

// 3. Save: written through workflow.py settings set, then reloaded.
var saved = false
model.save { saved = true }
check(wait { saved || model.error != nil }, "saves")
check(model.error == nil, "saves without an error: \(model.error ?? "")")
check(!model.hasChanges, "nothing unsaved after saving")
check(model.status.contains("apply after you switch") || model.status.contains("another config"), "says when the settings apply: \(model.status)")
let settings = (try? JSONSerialization.jsonObject(with: Data(file("settings.json").utf8))) as? [String: Any] ?? [:]
check(settings["monitor_order"] as? [String] == ["Desk Monitor", "Built-in Display", "Office Display"], "monitor order saved: \(settings["monitor_order"] ?? "none")")
let aerospace = settings["aerospace"] as? [String: Any] ?? [:]
check(aerospace["gaps.outer.top"] as? Int == 12, "gap saved")
check(aerospace["mode.service.binding.backspace"] is NSNull, "removal saved as null")
let config = file("aerospace.toml")
check(config.contains("1 = ['Desk Monitor', 'main']"), "the first workspace goes to the first connected monitor in the order")
check(config.contains("outer.top = 12  # from settings.json"), "gap in the rendered config")
check(config.contains("focus-follows-mouse.enabled = true"), "focus follows mouse in the rendered config")
check(config.contains("alt-cmd-enter = \"exec-and-forget open -n -a Terminal\""), "new shortcut in the rendered config")
check(!config.contains("backspace = "), "removed shortcut gone from the rendered config")
render(SettingsView(model: model, tab: .layout), "4-saved-Layout")

// 4. A setting that would break the config is refused, shown, and not written.
let settingsBefore = file("settings.json")
model.set("gaps", .integer(5))
model.save()
check(wait { !model.isBusy && model.error != nil }, "refuses a breaking setting")
check(model.error?.contains("would break aerospace.toml") == true, "explains why: \(model.error ?? "")")
check(file("settings.json") == settingsBefore, "settings.json untouched")
check(model.hasChanges, "the refused edit is still there to fix")
render(SettingsView(model: model, tab: .advanced), "5-refused-Advanced")
model.revert()
check(!model.hasChanges && model.error == nil, "revert clears the edit and the error")

print(failures == 0 ? "Settings window: all checks passed" : "Settings window: \(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
