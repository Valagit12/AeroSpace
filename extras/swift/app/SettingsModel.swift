import AppKit

/// A value as settings.json and the shared config hold it.
enum JSONValue: Hashable {
    case string(String), integer(Int), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    init(_ any: Any) {
        switch any {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): self = .bool(number.boolValue)
        case let number as NSNumber: self = CFNumberIsFloatType(number) ? .number(number.doubleValue) : .integer(number.intValue)
        case let string as String: self = .string(string)
        case let array as [Any]: self = .array(array.map(JSONValue.init))
        case let object as [String: Any]: self = .object(object.mapValues(JSONValue.init))
        default: self = .null
        }
    }

    var any: Any {
        switch self {
        case .string(let value): value
        case .integer(let value): value
        case .number(let value): value
        case .bool(let value): value
        case .array(let values): values.map(\.any)
        case .object(let values): values.mapValues(\.any)
        case .null: NSNull()
        }
    }

    /// The value written as JSON, the way the Advanced table shows and edits it.
    var jsonText: String {
        let options: JSONSerialization.WritingOptions = [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? JSONSerialization.data(withJSONObject: any, options: options) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    init?(jsonText: String) {
        guard let data = jsonText.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else { return nil }
        self.init(any)
    }

    var int: Int? {
        switch self {
        case .integer(let value): value
        case .number(let value) where value.rounded() == value: Int(value)
        default: nil
        }
    }
    var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    var string: String? { if case .string(let value) = self { value } else { nil } }

    /// A key binding's commands: one command, or a list of them.
    var commands: [String]? {
        switch self {
        case .string(let value): [value]
        case .array(let values): values.allSatisfy { $0.string != nil } ? values.compactMap(\.string) : nil
        default: nil
        }
    }

    static func commands(_ commands: [String]) -> JSONValue {
        commands.count == 1 ? .string(commands[0]) : .array(commands.map(JSONValue.string))
    }
}

/// Where an option's value comes from on this machine.
enum Source: String {
    case shared = "Shared"
    case changed = "Changed on this Mac"
    case added = "Added on this Mac"
    case removed = "Removed on this Mac"
}

/// One AeroSpace option the Layout tab shows as a proper control.
struct Option: Identifiable {
    enum Kind { case integer, toggle, choice([String]) }
    let key: String
    let title: String
    let kind: Kind
    var id: String { key }
}

struct OptionGroup: Identifiable {
    let title: String
    let options: [Option]
    var id: String { title }
}

struct KeyBinding: Identifiable, Hashable {
    let key: String        // full dotted path, e.g. mode.main.binding.alt-cmd-1
    let mode: String       // e.g. main
    let shortcut: String   // e.g. alt-cmd-1
    let commands: [String]
    let source: Source
    var id: String { key }

    static func key(mode: String, shortcut: String) -> String { "mode.\(mode).binding.\(shortcut)" }

    /// The mode and shortcut in a binding's key, or nil for any other key.
    static func parse(_ key: String) -> (mode: String, shortcut: String)? {
        guard key.hasPrefix("mode."), let range = key.range(of: ".binding.") else { return nil }
        let mode = String(key[key.index(key.startIndex, offsetBy: 5)..<range.lowerBound])
        let shortcut = String(key[range.upperBound...])
        return mode.isEmpty || shortcut.isEmpty || mode.contains(".") ? nil : (mode, shortcut)
    }
}

struct AdvancedOption: Identifiable, Hashable {
    let key: String
    let value: JSONValue?   // nil when removed on this Mac
    let source: Source
    var id: String { key }
}

/// This machine's settings.json, edited in memory until saved. Everything is
/// read from and written through workflow.py (`settings show` / `settings set`),
/// which also checks that the result is a config AeroSpace will accept.
final class SettingsModel: ObservableObject {
    static let optionGroups: [OptionGroup] = [
        OptionGroup(title: "Gaps between windows", options: [
            Option(key: "gaps.inner.horizontal", title: "Side by side", kind: .integer),
            Option(key: "gaps.inner.vertical", title: "Stacked", kind: .integer),
        ]),
        OptionGroup(title: "Gaps at the screen edges", options: [
            Option(key: "gaps.outer.top", title: "Top", kind: .integer),
            Option(key: "gaps.outer.bottom", title: "Bottom", kind: .integer),
            Option(key: "gaps.outer.left", title: "Left", kind: .integer),
            Option(key: "gaps.outer.right", title: "Right", kind: .integer),
        ]),
        OptionGroup(title: "Layout", options: [
            Option(key: "default-root-container-layout", title: "New workspaces use", kind: .choice(["tiles", "accordion"])),
            Option(key: "default-root-container-orientation", title: "Orientation", kind: .choice(["auto", "horizontal", "vertical"])),
            Option(key: "accordion-padding", title: "Accordion padding", kind: .integer),
            Option(key: "enable-normalization-flatten-containers", title: "Flatten containers", kind: .toggle),
            Option(key: "enable-normalization-opposite-orientation-for-nested-containers", title: "Alternate orientation when nesting", kind: .toggle),
        ]),
        OptionGroup(title: "Behavior", options: [
            Option(key: "focus-follows-mouse.enabled", title: "Focus follows mouse", kind: .toggle),
            Option(key: "automatically-unhide-macos-hidden-apps", title: "Unhide apps hidden with \u{2318}H", kind: .toggle),
            Option(key: "key-mapping.preset", title: "Keyboard layout", kind: .choice(["qwerty", "dvorak", "colemak"])),
        ]),
    ]
    static let layoutKeys = Set(optionGroups.flatMap { $0.options.map(\.key) })

    @Published var monitorOrder: [String] = []
    @Published var overrides: [String: JSONValue] = [:]   // .null removes the key on this Mac
    @Published private(set) var shared: [String: JSONValue] = [:]
    @Published private(set) var connected: [String] = []
    @Published private(set) var aerospaceRunning = false
    @Published private(set) var active = false
    @Published private(set) var settingsPath = ""
    @Published private(set) var templatePath = ""
    @Published private(set) var isLoaded = false
    @Published private(set) var isBusy = false
    @Published var status = ""
    @Published var error: String?
    private var savedOrder: [String] = []
    private var savedOverrides: [String: JSONValue] = [:]

    var hasChanges: Bool { monitorOrder != savedOrder || overrides != savedOverrides }

    /// The screens macOS has now, by the names AeroSpace gives monitors (it uses
    /// NSScreen.localizedName too). Tests replace it.
    static var screenNames: () -> [String] = { NSScreen.screens.map(\.localizedName) }

    // MARK: Loading and saving

    /// Takes in `workflow.py settings show` output.
    func apply(show data: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "AeroSpace Extras", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unreadable settings"])
        }
        let settings = root["settings"] as? [String: Any] ?? [:]
        shared = (root["shared"] as? [String: Any] ?? [:]).mapValues(JSONValue.init)
        aerospaceRunning = root["aerospace_running"] as? Bool ?? false
        // Setup usually runs before AeroSpace does, so without it ask macOS:
        // otherwise even the laptop's own screen would read "Not connected".
        connected = aerospaceRunning ? root["connected_monitors"] as? [String] ?? [] : Self.screenNames()
        active = root["active"] as? Bool ?? false
        settingsPath = root["settings_path"] as? String ?? ""
        templatePath = root["template_path"] as? String ?? ""
        savedOrder = settings["monitor_order"] as? [String] ?? []
        savedOverrides = (settings["aerospace"] as? [String: Any] ?? [:]).mapValues(JSONValue.init)
        monitorOrder = savedOrder
        overrides = savedOverrides
        isLoaded = true
    }

    /// The JSON `workflow.py settings set` takes.
    func payload() -> Data {
        let object: [String: Any] = ["monitor_order": monitorOrder, "aerospace": overrides.mapValues(\.any)]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    func load(then: (() -> Void)? = nil) {
        runInBackground({ try WorkflowRunner.run(["settings", "show"]) }) { output in
            try self.apply(show: Data(output.utf8))
            then?()
        }
    }

    /// Saves, then reloads so the window shows what was written; `then` runs
    /// only if the save worked.
    func save(then: (() -> Void)? = nil) {
        let payload = payload()
        runInBackground({ try WorkflowRunner.run(["settings", "set"], input: payload) }) { output in
            let reply = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any]
            let message = reply?["message"] as? String ?? "Saved."
            self.load {
                self.status = message
                then?()
            }
        }
    }

    /// Restarts AeroSpace with the extras' config (on) or its own (off), then
    /// reloads to show which one runs. Unsaved changes are saved first.
    func switchSetup(on: Bool, then: (() -> Void)? = nil) {
        guard !hasChanges else { return save { self.switchSetup(on: on, then: then) } }
        status = on ? "Switching AeroSpace to the extras\u{2026}" : "Switching AeroSpace back to its own config\u{2026}"
        runInBackground({ try WorkflowRunner.switchSetup(on: on) }) { message in
            self.load {
                self.status = message
                then?()
            }
        }
    }

    func revert() {
        monitorOrder = savedOrder
        overrides = savedOverrides
        error = nil
        status = ""
    }

    private func runInBackground(_ work: @escaping () throws -> String, then: @escaping (String) throws -> Void) {
        isBusy = true
        error = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result(catching: work)
            DispatchQueue.main.async {
                self.isBusy = false
                do { try then(try result.get()) } catch { self.error = (error as NSError).localizedDescription }
            }
        }
    }

    // MARK: Options

    /// What this machine uses: its own value if it has one, otherwise the shared one.
    func value(_ key: String) -> JSONValue? {
        switch overrides[key] {
        case .null?: nil
        case let value?: value
        case nil: shared[key]
        }
    }

    func source(_ key: String) -> Source {
        switch (overrides[key], shared[key]) {
        case (nil, _): .shared
        case (.null?, _): .removed
        case (_?, nil): .added
        case (_?, _?): .changed
        }
    }

    /// Gives `key` this value on this Mac. Setting it back to the shared value
    /// drops the change instead of keeping a copy of it.
    func set(_ key: String, _ value: JSONValue) {
        overrides[key] = value == shared[key] ? nil : value
    }

    /// Removes `key` from this Mac's config.
    func remove(_ key: String) {
        overrides[key] = shared[key] == nil ? nil : .null
    }

    /// Goes back to the shared value.
    func reset(_ key: String) {
        overrides[key] = nil
    }

    // MARK: Monitors

    /// The monitors in the order they take workspaces: the saved order, then any
    /// connected monitor it does not list, as workflow.py orders them.
    var monitors: [String] {
        monitorOrder + connected.filter { !monitorOrder.contains($0) }
    }

    func isListed(_ monitor: String) -> Bool { monitorOrder.contains(monitor) }
    func isConnected(_ monitor: String) -> Bool { connected.contains(monitor) }

    /// The workspaces `monitor` gets with the monitors connected now, e.g. "1, 4, 7, …".
    func workspaces(for monitor: String) -> String? {
        let live = monitors.filter(isConnected)
        guard let slot = live.firstIndex(of: monitor) else { return nil }
        let numbers = (0..<3).map { String(slot + 1 + $0 * live.count) }
        return numbers.joined(separator: ", ") + ", \u{2026}"
    }

    func moveMonitors(from offsets: IndexSet, to destination: Int) {
        var list = monitors
        let moving = offsets.map { list[$0] }
        let insertAt = destination - offsets.filter { $0 < destination }.count
        for offset in offsets.sorted(by: >) { list.remove(at: offset) }
        list.insert(contentsOf: moving, at: insertAt)
        monitorOrder = list
    }

    func moveMonitor(_ monitor: String, by step: Int) {
        guard let from = monitors.firstIndex(of: monitor) else { return }
        let to = from + step
        guard monitors.indices.contains(to) else { return }
        moveMonitors(from: IndexSet(integer: from), to: step > 0 ? to + 1 : to)
    }

    func addMonitor(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !monitorOrder.contains(name) else { return }
        monitorOrder = monitors.contains(name) ? monitors : monitorOrder + [name]
    }

    /// Drops `monitor` from the saved order. A connected one stays in the list,
    /// after the ordered ones.
    func forgetMonitor(_ monitor: String) {
        monitorOrder.removeAll { $0 == monitor }
    }

    // MARK: Key bindings

    var bindings: [KeyBinding] {
        let keys = Set(shared.keys).union(overrides.keys).filter { KeyBinding.parse($0) != nil }
        return keys.compactMap { key -> KeyBinding? in
            guard let (mode, shortcut) = KeyBinding.parse(key) else { return nil }
            let commands = value(key)?.commands ?? shared[key]?.commands ?? []
            return KeyBinding(key: key, mode: mode, shortcut: shortcut, commands: commands, source: source(key))
        }
        .sorted { (modeRank($0.mode), $0.mode, $0.shortcut) < (modeRank($1.mode), $1.mode, $1.shortcut) }
    }

    /// Main mode first, then the rest by name.
    private func modeRank(_ mode: String) -> Int { mode == "main" ? 0 : 1 }

    var modes: [String] {
        let found = Set(bindings.map(\.mode)).union(["main"])
        return found.sorted { (modeRank($0), $0) < (modeRank($1), $1) }
    }

    /// Saves a binding; `replacing` is the key it was edited from, if any.
    func setBinding(mode: String, shortcut: String, commands: [String], replacing old: String?) {
        let key = KeyBinding.key(mode: mode, shortcut: shortcut)
        if let old, old != key { remove(old) }
        set(key, .commands(commands))
    }

    // MARK: Everything else

    var advanced: [AdvancedOption] {
        Set(shared.keys).union(overrides.keys)
            .filter { !Self.layoutKeys.contains($0) && KeyBinding.parse($0) == nil }
            .sorted()
            .map { AdvancedOption(key: $0, value: value($0), source: source($0)) }
    }
}
