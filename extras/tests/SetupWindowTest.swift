// Walks through the setup window end to end against a fake AeroSpace and a fake
// switch.sh: loads, makes choices on each step, finishes by switching to the
// extras, then switches back from Settings. Renders every step to PNGs.
//
// Built and run by tests/run.sh, which points AEROSPACE_EXTRAS_DIR at an empty
// folder holding workflow.py and tests/fake-switch as switch.sh.
//   SetupWindowTest IMAGE_DIR
import AppKit
import SwiftUI

imageDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let switchLog = ProcessInfo.processInfo.environment["FAKE_SWITCH_LOG"] ?? ""
func switches() -> [String] {
    ((try? String(contentsOfFile: switchLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
}
let setupSize = NSSize(width: 780, height: 580)

NSApplication.shared.setActivationPolicy(.prohibited)
NSApp.appearance = NSAppearance(named: .aqua)

// 1. A fresh install has not been set up, so the app opens setup first, and
// keeps doing so if setup is closed (or the app quit) before the last step.
check(!Setup.isDone, "a fresh install has not been set up")
let closedEarly = SetupWindowController()
var reportedClosed: Bool?
closedEarly.onClose = { reportedClosed = $0 }
closedEarly.window?.close()
check(reportedClosed == false, "the window closed, unfinished: \(String(describing: reportedClosed))")
check(!Setup.isDone, "closing setup before the last step leaves it to open again")
let setup = Setup()
let settings = setup.settings
setup.load()
check(wait { settings.isLoaded || settings.error != nil }, "loads")
check(settings.error == nil, "loads without an error: \(settings.error ?? "")")
check(settings.aerospaceRunning && !settings.active, "AeroSpace runs its own config to begin with")
for step in SetupStep.allCases {
    setup.step = step
    render(SetupView(setup: setup), "setup-\(step.rawValue + 1)-\(step.title)", size: setupSize)
}

// On a Mac without AeroSpace, setup says how to install it, and noticed once it is.
Setup.findAeroSpace = { false }
check(!setup.aerospaceInstalled, "sees AeroSpace missing")
setup.step = .welcome
render(SetupView(setup: setup), "setup-1-Welcome-no-AeroSpace", size: setupSize)
Setup.findAeroSpace = { true }
check(setup.aerospaceInstalled, "sees AeroSpace once it is installed, without reopening")

// 2. Steps move forward and back, and stop at the ends.
setup.step = .welcome
setup.back()
check(setup.step == .welcome, "nothing before the first step")
setup.next()
check(setup.step == .monitors, "Continue goes to the next step")
setup.step = .finish
setup.next()
check(setup.step == .finish, "nothing after the last step")

// 3. In a window that stays open, the gap numbers follow their steppers.
// (Every render() below builds a fresh window, which hides a row that never redraws.)
setup.step = .preferences
let live = NSHostingView(rootView: SetupView(setup: setup).frame(width: setupSize.width, height: setupSize.height))
let liveWindow = NSWindow(contentRect: NSRect(origin: .zero, size: setupSize), styleMask: [.borderless], backing: .buffered, defer: false)
liveWindow.contentView = live
func settle() {
    for _ in 0..<4 {
        live.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
}
func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
settle()
let gapFields = descendants(live).compactMap { $0 as? NSTextField }.filter(\.isEditable)
let gapSteppers = descendants(live).compactMap { $0 as? NSStepper }
check(gapFields.count == 2 && gapSteppers.count == 2, "a number and a stepper per gap row: \(gapFields.count) and \(gapSteppers.count)")
for (row, keys) in [Setup.windowGapKeys, Setup.edgeGapKeys].enumerated() where row < min(gapFields.count, gapSteppers.count) {
    let before = setup.gap(keys)
    check(gapFields[row].stringValue == "\(before)", "gap row \(row + 1) starts at the shared value \(before): \(gapFields[row].stringValue)")
    gapSteppers[row].integerValue = before + 1
    gapSteppers[row].sendAction(gapSteppers[row].action, to: gapSteppers[row].target)
    settle()
    check(setup.gap(keys) == before + 1, "gap row \(row + 1)'s stepper changes the gap")
    check(gapFields[row].stringValue == "\(before + 1)", "gap row \(row + 1) shows \(before + 1) after a click: \(gapFields[row].stringValue)")
}
liveWindow.close()

// 4. Choices.
settings.moveMonitor("Desk Monitor", by: -1)
render(SetupView(setup: { setup.step = .monitors; return setup }()), "setup-2-Monitors-reordered", size: setupSize)
setup.setGap(Setup.windowGapKeys, 10)
setup.setGap(Setup.edgeGapKeys, 6)
settings.set("default-root-container-layout", .string("accordion"))
settings.set("focus-follows-mouse.enabled", .bool(true))
render(SetupView(setup: { setup.step = .preferences; return setup }()), "setup-3-Preferences-changed", size: setupSize)
let highlights = setup.highlights.map(\.title)
check(highlights.count == 9, "every shortcut family from the shared config: \(highlights)")
check(highlights.last?.contains("S for Settings") == true, "service mode mentions Settings")
check(settings.hasChanges && !Setup.isDone, "nothing saved before the last step")

// 5. Finish by switching to the extras.
setup.step = .finish
render(SetupView(setup: setup), "setup-6-Start-ready", size: setupSize)
setup.finish(switching: true)
check(wait { setup.finished || (settings.error != nil && !settings.isBusy) }, "finishes")
check(settings.error == nil, "finishes without an error: \(settings.error ?? "")")
check(Setup.isDone, "setup does not open by itself again")
check(switches() == ["on"], "switched to the extras once: \(switches())")
check(setup.switched && settings.active, "AeroSpace runs the extras afterwards")
check(settings.status.contains("running the extras"), "says so: \(settings.status)")
let saved = (try? JSONSerialization.jsonObject(with: Data(kitFile("settings.json").utf8))) as? [String: Any] ?? [:]
check(saved["monitor_order"] as? [String] == ["Desk Monitor", "Built-in Display"], "monitor order saved: \(saved["monitor_order"] ?? "none")")
let aerospace = saved["aerospace"] as? [String: Any] ?? [:]
check(aerospace["gaps.inner.vertical"] as? Int == 10 && aerospace["gaps.outer.left"] as? Int == 6, "gaps saved: \(aerospace)")
check(aerospace["default-root-container-layout"] as? String == "accordion", "layout saved")
let config = kitFile("aerospace.toml")
check(config.contains("inner.horizontal = 10  # from settings.json"), "gaps in the rendered config")
check(config.contains("1 = ['Desk Monitor', 'main']"), "monitor order in the rendered config")
render(SetupView(setup: setup), "setup-7-Done", size: setupSize)

// 6. Settings can switch back, and says which config runs.
render(SettingsView(model: settings), "settings-6-active")
settings.switchSetup(on: false)
check(wait { !settings.isBusy }, "switches back")
check(settings.error == nil, "switches back without an error: \(settings.error ?? "")")
check(switches() == ["on", "off"], "switched back once: \(switches())")
check(!settings.active && settings.aerospaceRunning, "AeroSpace runs its own config again")
render(SettingsView(model: settings), "settings-7-switched-back")

// 7. Switching with unsaved changes saves them first.
settings.set("accordion-padding", .integer(44))
settings.switchSetup(on: true)
check(wait { !settings.isBusy && switches().count == 3 }, "switches again")
check(!settings.hasChanges && settings.value("accordion-padding") == .integer(44), "the change was saved before switching")
check(kitFile("aerospace.toml").contains("accordion-padding = 44"), "and is in the config AeroSpace now runs")

finishTests("Setup window")
