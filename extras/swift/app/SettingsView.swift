import AppKit
import SwiftUI

/// The Settings window: every setting in settings.json, with Save and Revert.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    let model = SettingsModel()

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "AeroSpace Extras Settings"
        window.isReleasedWhenClosed = false
        self.init(window: window)
        window.contentViewController = NSHostingController(rootView: SettingsView(model: model))
        window.delegate = self
        window.center()
        model.load()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { mayClose() }

    func mayClose() -> Bool { mayCloseWithUnsavedChanges(model, window: window) }
}

/// Asks what to do with unsaved changes before `window` closes. False keeps it
/// open; after a save it closes itself once the save succeeds.
func mayCloseWithUnsavedChanges(_ model: SettingsModel, window: NSWindow?) -> Bool {
    guard model.hasChanges else { return true }
    let alert = NSAlert()
    alert.messageText = "Save your settings changes?"
    alert.informativeText = "If you don\u{2019}t save, your changes are lost."
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Don\u{2019}t Save")
    alert.addButton(withTitle: "Cancel")
    switch alert.runModal() {
    case .alertFirstButtonReturn:
        model.save { [weak window] in window?.close() }
        return false
    case .alertSecondButtonReturn:
        model.revert()
        return true
    default:
        return false
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case monitors = "Monitors", layout = "Layout", shortcuts = "Shortcuts", advanced = "Advanced"
    var id: String { rawValue }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var tab: SettingsTab

    init(model: SettingsModel, tab: SettingsTab = .monitors) {
        self.model = model
        _tab = State(initialValue: tab)
    }

    var body: some View {
        VStack(spacing: 0) {
            StatusBanner(model: model)
            TabView(selection: $tab) {
                MonitorsTab(model: model).tabItem { Text("Monitors") }.tag(SettingsTab.monitors)
                LayoutTab(model: model).tabItem { Text("Layout") }.tag(SettingsTab.layout)
                ShortcutsTab(model: model).tabItem { Text("Shortcuts") }.tag(SettingsTab.shortcuts)
                AdvancedTab(model: model).tabItem { Text("Advanced") }.tag(SettingsTab.advanced)
            }
            .padding([.horizontal, .top], 16)
            .disabled(!model.isLoaded)
            Footer(model: model)
        }
        .frame(minWidth: 720, idealWidth: 780, minHeight: 560, idealHeight: 620)
    }
}

// MARK: - Frame

struct StatusBanner: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(message).font(.callout)
            Spacer()
            if model.isLoaded {
                switchButton.controlSize(.small).disabled(model.isBusy)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(color.opacity(0.12))
    }

    private var color: Color {
        if !model.isLoaded { return .gray }
        if model.active { return .green }
        return model.aerospaceRunning ? .orange : .gray
    }

    private var message: String {
        if !model.isLoaded { return "Reading settings\u{2026}" }
        if model.active { return "AeroSpace is using these settings. Saving applies them right away." }
        if model.aerospaceRunning {
            return "AeroSpace is running its own config. These settings apply once you switch to the extras."
        }
        return "AeroSpace isn\u{2019}t running. Saved settings apply when it starts."
    }

    /// Switching restarts AeroSpace, so unsaved changes are saved first.
    @ViewBuilder private var switchButton: some View {
        let save = model.hasChanges
        if model.active {
            Button(save ? "Save and Switch Back" : "Switch Back") { model.switchSetup(on: false) }
                .help("Restart AeroSpace with its own config (~/.aerospace.toml or ~/.config/aerospace), now and at login")
        } else if model.aerospaceRunning {
            Button(save ? "Save and Switch" : "Switch to the Extras") { model.switchSetup(on: true) }
                .help("Restart AeroSpace with these settings, now and at login. Windows stay open.")
        } else {
            Button(save ? "Save and Start AeroSpace" : "Start AeroSpace") { model.switchSetup(on: true) }
                .help("Start AeroSpace with these settings, now and at login")
        }
    }
}

struct Footer: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                if model.isBusy { ProgressView().controlSize(.small) }
                if let error = model.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .lineLimit(3)
                        .help(error)
                } else {
                    Text(model.hasChanges ? "Unsaved changes" : model.status)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Revert") { model.revert() }
                    .disabled(!model.hasChanges || model.isBusy)
                Button("Save") { model.save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.hasChanges || model.isBusy)
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }
}

/// Whether a value is this Mac's own, with a button to go back to the shared one.
struct SourceTag: View {
    @ObservedObject var model: SettingsModel
    let key: String

    var body: some View {
        let source = model.source(key)
        HStack(spacing: 4) {
            if source != .shared {
                Text("This Mac").font(.caption).foregroundStyle(source.color)
                Button { model.reset(key) } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless)
                    .help("Use the shared value" + (model.shared[key].map { " (\($0.jsonText))" } ?? ""))
            }
        }
        .frame(width: 84, alignment: .leading)
    }
}

extension Source {
    var color: Color {
        switch self {
        case .shared: .secondary
        case .changed, .added: .accentColor
        case .removed: .red
        }
    }
}

// MARK: - Monitors

struct MonitorsTab: View {
    @ObservedObject var model: SettingsModel
    var showsIntro = true
    @State private var selection: String?
    @State private var newMonitor = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsIntro {
                Text("Workspaces go to the connected monitors in this order: the first gets 1, then the next 2, and so on. Drag to reorder. A monitor that isn\u{2019}t connected keeps its place for when it is.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            List(selection: $selection) {
                ForEach(model.monitors, id: \.self) { monitor in
                    MonitorRow(model: model, monitor: monitor).tag(monitor)
                }
                .onMove { model.moveMonitors(from: $0, to: $1) }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            HStack {
                Button { selection.map { model.moveMonitor($0, by: -1) } } label: { Image(systemName: "arrow.up") }
                    .disabled(selection == nil || selection == model.monitors.first)
                    .help("Move up")
                Button { selection.map { model.moveMonitor($0, by: 1) } } label: { Image(systemName: "arrow.down") }
                    .disabled(selection == nil || selection == model.monitors.last)
                    .help("Move down")
                Button("Forget") { selection.map(model.forgetMonitor) }
                    .disabled(selection.map { !model.isListed($0) } ?? true)
                    .help("Take this monitor out of the order")
                Spacer()
                TextField("Monitor name, e.g. from another desk", text: $newMonitor)
                    .frame(width: 240)
                    .onSubmit(add)
                Button("Add", action: add).disabled(newMonitor.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
    }

    private func add() {
        model.addMonitor(newMonitor)
        newMonitor = ""
    }
}

struct MonitorRow: View {
    @ObservedObject var model: SettingsModel
    let monitor: String

    var body: some View {
        HStack {
            Image(systemName: "display")
                .foregroundStyle(model.isConnected(monitor) ? Color.accentColor : Color.secondary)
            Text(monitor)
            if !model.isListed(monitor) {
                Text("not in your order yet").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let workspaces = model.workspaces(for: monitor) {
                Text("Workspaces \(workspaces)").foregroundStyle(.secondary)
            } else {
                Text("Not connected").foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Layout

struct LayoutTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            ForEach(SettingsModel.optionGroups) { group in
                Section(group.title) {
                    ForEach(group.options) { option in
                        OptionRow(model: model, option: option)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct OptionRow: View {
    @ObservedObject var model: SettingsModel
    let option: Option

    var body: some View {
        LabeledContent(option.title) {
            HStack(spacing: 8) {
                control
                SourceTag(model: model, key: option.key)
            }
        }
    }

    @ViewBuilder private var control: some View {
        let value = model.value(option.key)
        switch option.kind {
        case .integer:
            if let number = value?.int ?? (value == nil ? 0 : nil) {
                let binding = Binding<Int>(get: { number }, set: { model.set(option.key, .integer($0)) })
                HStack(spacing: 4) {
                    TextField("", value: binding, format: .number)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 56)
                    Stepper("", value: binding, in: 0...500).labelsHidden()
                }
            } else {
                notEditableHere(value)
            }
        case .toggle:
            if let flag = value?.bool ?? (value == nil ? false : nil) {
                Toggle("", isOn: Binding(get: { flag }, set: { model.set(option.key, .bool($0)) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
            } else {
                notEditableHere(value)
            }
        case .choice(let choices):
            if let current = value?.string ?? (value == nil ? choices[0] : nil) {
                Picker("", selection: Binding(get: { current }, set: { model.set(option.key, .string($0)) })) {
                    ForEach(choices.contains(current) ? choices : choices + [current], id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .frame(width: 140)
            } else {
                notEditableHere(value)
            }
        }
    }

    /// A value this control cannot show, such as per-monitor gaps; Advanced can.
    private func notEditableHere(_ value: JSONValue?) -> some View {
        Text((value?.jsonText ?? "") + " (edit in Advanced)")
            .font(.system(.body, design: .monospaced))
            .foregroundStyle(.secondary)
    }
}

// MARK: - Shortcuts

struct ShortcutsTab: View {
    @ObservedObject var model: SettingsModel
    @State private var selection: KeyBinding.ID?
    @State private var editing: BindingDraft?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Every key binding, from the shared config and this Mac. Double-click one to change it.")
                .foregroundStyle(.secondary)
            Table(model.bindings, selection: $selection) {
                TableColumn("Mode") { Text($0.mode).strikethrough($0.source == .removed) }
                    .width(min: 50, ideal: 60, max: 80)
                TableColumn("Shortcut") { Text($0.shortcut).font(.system(.body, design: .monospaced)).strikethrough($0.source == .removed) }
                    .width(min: 120, ideal: 170, max: 230)
                TableColumn("Does") {
                    Text($0.commands.joined(separator: "  \u{00B7}  "))
                        .strikethrough($0.source == .removed)
                        .help($0.commands.joined(separator: "\n"))
                }
                .width(min: 200, ideal: 360)
                TableColumn("Source") { Text($0.source.rawValue).foregroundStyle($0.source.color) }
                    .width(min: 100, ideal: 140, max: 160)
            }
            .contextMenu(forSelectionType: KeyBinding.ID.self) { _ in } primaryAction: { ids in
                ids.first.map(edit)
            }
            HStack {
                Button("Add Shortcut\u{2026}") {
                    editing = BindingDraft(original: nil, mode: "main", shortcut: "", commands: "")
                }
                Button("Edit\u{2026}") { selection.map(edit) }.disabled(selection == nil)
                Button("Remove") { selection.map(model.remove) }
                    .disabled(selection.map { model.source($0) == .removed } ?? true)
                Button("Reset to Shared") { selection.map(model.reset) }
                    .disabled(selection.map { model.source($0) == .shared } ?? true)
                Spacer()
            }
        }
        .padding(16)
        .sheet(item: $editing) { draft in
            BindingEditor(model: model, draft: draft) { editing = nil }
        }
    }

    private func edit(_ key: String) {
        guard let binding = model.bindings.first(where: { $0.key == key }) else { return }
        editing = BindingDraft(original: key, mode: binding.mode, shortcut: binding.shortcut, commands: binding.commands.joined(separator: "\n"))
    }
}

struct BindingDraft: Identifiable {
    let original: String?
    var mode: String
    var shortcut: String
    var commands: String
    var id: String { original ?? "new" }
}

struct BindingEditor: View {
    @ObservedObject var model: SettingsModel
    @State var draft: BindingDraft
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.original == nil ? "Add Shortcut" : "Edit Shortcut").font(.headline)
            Form {
                TextField("Mode", text: $draft.mode)
                LabeledContent("Shortcut") {
                    TextField("Shortcut", text: $draft.shortcut, prompt: Text("alt-cmd-k"))
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                }
                LabeledContent("Commands") {
                    TextEditor(text: $draft.commands)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 90)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                }
            }
            Text("Modifiers and a key joined by dashes, e.g. alt-cmd-k or cmd-shift-leftSquareBracket. One AeroSpace command per line, e.g. workspace 3 or exec-and-forget open -a Safari.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("OK") {
                    model.setBinding(mode: mode, shortcut: shortcut, commands: commands, replacing: draft.original)
                    done()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private var mode: String { draft.mode.trimmingCharacters(in: .whitespaces) }
    private var shortcut: String { draft.shortcut.trimmingCharacters(in: .whitespaces) }
    private var commands: [String] {
        draft.commands.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private var problem: String? {
        func isWord(_ text: String) -> Bool { text.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil }
        if !isWord(mode) { return "The mode is one word, e.g. main or service." }
        if !isWord(shortcut) { return "The shortcut has no spaces or dots, e.g. alt-cmd-k." }
        if commands.isEmpty { return "Give the shortcut at least one command." }
        let key = KeyBinding.key(mode: mode, shortcut: shortcut)
        if key != draft.original, model.value(key) != nil { return "\(shortcut) is already bound in \(mode) mode." }
        return nil
    }
}

// MARK: - Advanced

struct AdvancedTab: View {
    @ObservedObject var model: SettingsModel
    @State private var selection: AdvancedOption.ID?
    @State private var editing: OptionDraft?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Text("Every other option in the config, by its full dotted name. Values are written as JSON.")
                    .foregroundStyle(.secondary)
                Link("What they do", destination: URL(string: "https://nikitabobko.github.io/AeroSpace/guide")!)
            }
            Table(model.advanced, selection: $selection) {
                TableColumn("Option") { Text($0.key).font(.system(.body, design: .monospaced)).strikethrough($0.source == .removed) }
                    .width(min: 160, ideal: 250)
                TableColumn("Value") {
                    Text($0.value?.jsonText ?? model.shared[$0.key]?.jsonText ?? "")
                        .font(.system(.body, design: .monospaced))
                        .strikethrough($0.source == .removed)
                        .help($0.value?.jsonText ?? "")
                }
                TableColumn("Source") { Text($0.source.rawValue).foregroundStyle($0.source.color) }
                    .width(min: 100, ideal: 140, max: 160)
            }
            .contextMenu(forSelectionType: AdvancedOption.ID.self) { _ in } primaryAction: { ids in
                ids.first.map(edit)
            }
            HStack {
                Button("Add Option\u{2026}") { editing = OptionDraft(original: nil, key: "", value: "") }
                Button("Edit\u{2026}") { selection.map(edit) }.disabled(selection == nil)
                Button("Remove") { selection.map(model.remove) }
                    .disabled(selection.map { model.source($0) == .removed } ?? true)
                Button("Reset to Shared") { selection.map(model.reset) }
                    .disabled(selection.map { model.source($0) == .shared } ?? true)
                Spacer()
            }
        }
        .padding(16)
        .sheet(item: $editing) { draft in
            OptionEditor(model: model, draft: draft) { editing = nil }
        }
    }

    private func edit(_ key: String) {
        let value = model.value(key) ?? model.shared[key]
        editing = OptionDraft(original: key, key: key, value: value?.jsonText ?? "")
    }
}

struct OptionDraft: Identifiable {
    let original: String?
    var key: String
    var value: String
    var id: String { original ?? "new" }
}

struct OptionEditor: View {
    @ObservedObject var model: SettingsModel
    @State var draft: OptionDraft
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.original == nil ? "Add Option" : "Edit Option").font(.headline)
            Form {
                LabeledContent("Option") {
                    TextField("Option", text: $draft.key, prompt: Text("gaps.outer.top"))
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                        .disabled(draft.original != nil)
                }
                LabeledContent("Value") {
                    TextEditor(text: $draft.value)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 110)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                }
            }
            Text("Text goes in quotes (\"tiles\"); numbers, true and false do not; lists use [ ]. Shortcuts belong in the Shortcuts tab, and the Layout tab covers gaps and layout.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("OK") {
                    if let value = JSONValue(jsonText: draft.value) { model.set(key, value) }
                    done()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private var key: String { draft.key.trimmingCharacters(in: .whitespaces) }

    private var problem: String? {
        if key.isEmpty || key.split(separator: ".", omittingEmptySubsequences: false).contains(where: { $0.isEmpty }) {
            return "Write the option\u{2019}s full name, with dots between the parts, e.g. gaps.outer.top."
        }
        if draft.original == nil, model.value(key) != nil { return "\(key) is already set; edit it instead." }
        if JSONValue(jsonText: draft.value) == nil { return "That value isn\u{2019}t valid JSON. Is text missing its quotes?" }
        return nil
    }
}
