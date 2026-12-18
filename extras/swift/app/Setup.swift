import AppKit
import Combine

/// The setup window's steps, in order.
enum SetupStep: Int, CaseIterable, Identifiable {
    case welcome, monitors, preferences, shortcuts, profiles, finish
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .welcome: "Welcome"
        case .monitors: "Monitors"
        case .preferences: "Preferences"
        case .shortcuts: "Shortcuts"
        case .profiles: "Profiles"
        case .finish: "Start"
        }
    }

    var symbol: String {
        switch self {
        case .welcome: "hand.wave"
        case .monitors: "display.2"
        case .preferences: "slider.horizontal.3"
        case .shortcuts: "keyboard"
        case .profiles: "rectangle.stack"
        case .finish: "checkmark.circle"
        }
    }
}

/// First-run setup: the settings that matter most, one step at a time, then
/// switching AeroSpace over if asked. Choices are edits to a SettingsModel and
/// are saved together at the end, so leaving halfway changes nothing.
final class Setup: ObservableObject {
    /// Present once setup has been finished; it then only opens on request.
    static var donePath: String { kitDir + "/.setup-done" }
    static var isDone: Bool { FileManager.default.fileExists(atPath: donePath) }
    static func markDone() { FileManager.default.createFile(atPath: donePath, contents: nil) }

    static let windowGapKeys = ["gaps.inner.horizontal", "gaps.inner.vertical"]
    static let edgeGapKeys = ["gaps.outer.top", "gaps.outer.bottom", "gaps.outer.left", "gaps.outer.right"]
    /// Shown on the Preferences step as they are in Settings.
    static let preferenceKeys = [
        "default-root-container-layout",
        "focus-follows-mouse.enabled",
        "automatically-unhide-macos-hidden-apps",
        "key-mapping.preset",
    ]

    static let installAeroSpaceCommand = "brew install --cask nikitabobko/tap/aerospace"

    let settings: SettingsModel
    /// Asked each time, so installing AeroSpace while setup is open shows up. Tests replace it.
    static var findAeroSpace: () -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "bobko.aerospace") != nil }
    var aerospaceInstalled: Bool { Setup.findAeroSpace() }
    @Published var step: SetupStep = .welcome
    /// Set once the choices are saved, and AeroSpace switched if that was asked for.
    @Published private(set) var finished = false
    @Published private(set) var switched = false
    private var settingsChanges: AnyCancellable?
    private var appActivations: AnyCancellable?

    init(settings: SettingsModel = SettingsModel()) {
        self.settings = settings
        // gap(), gapsDiffer() and highlights read from `settings`, so a view
        // watching only this object (GapRow) must redraw when `settings` changes.
        settingsChanges = settings.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        // Coming back from Terminal, e.g. after installing AeroSpace: check again.
        appActivations = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    func load() { settings.load() }

    var isFirstStep: Bool { step == SetupStep.allCases.first }

    func next() { SetupStep(rawValue: step.rawValue + 1).map { step = $0 } }
    func back() { SetupStep(rawValue: step.rawValue - 1).map { step = $0 } }

    // MARK: Gaps

    /// One number for several gaps: the first one's.
    func gap(_ keys: [String]) -> Int { settings.value(keys[0])?.int ?? 0 }

    /// Whether the gaps are not all the same number, such as per-monitor gaps.
    func gapsDiffer(_ keys: [String]) -> Bool {
        let values = keys.map { settings.value($0) }
        return values.contains { $0?.int == nil && $0 != nil } || Set(values.map { $0?.int ?? 0 }).count > 1
    }

    func setGap(_ keys: [String], _ value: Int) {
        for key in keys { settings.set(key, .integer(value)) }
    }

    // MARK: Finishing

    /// Saves the choices, then switches AeroSpace to the extras if `switching`.
    /// Leaves `finished` unset if either fails; the error is in settings.error.
    func finish(switching: Bool) {
        let done = { [self] in
            Setup.markDone()
            if switching && !settings.active {
                settings.switchSetup(on: true) { [self] in
                    switched = settings.active
                    finished = true
                }
            } else {
                finished = true
            }
        }
        if settings.hasChanges { settings.save(then: done) } else { done() }
    }

    // MARK: Shortcuts

    /// The shortcuts worth knowing first, as this Mac binds them.
    var highlights: [ShortcutHighlight] { Self.shortcutHighlights(from: settings.bindings) }

    typealias Matcher = (String) -> Bool

    static func shortcutHighlights(from bindings: [KeyBinding]) -> [ShortcutHighlight] {
        let main = bindings.filter { $0.mode == "main" && $0.source != .removed && $0.commands.count == 1 }
        /// Shortcuts that share their modifiers, shown once: e.g. ⌥⌘ ← ↓ ↑ →.
        func group(_ title: String, _ matchers: [Matcher], keys: String? = nil) -> ShortcutHighlight? {
            var found: [(modifiers: Set<String>, key: String)] = []
            for matches in matchers {
                guard let binding = main.first(where: { matches($0.commands[0]) }) else { return nil }
                found.append(KeyText.parse(binding.shortcut))
            }
            guard let modifiers = found.first?.modifiers, found.allSatisfy({ $0.modifiers == modifiers }) else { return nil }
            let shown = keys ?? found.map { KeyText.key($0.key) }.joined(separator: " ")
            return ShortcutHighlight(modifiers: KeyText.modifiers(modifiers), keys: shown, title: title)
        }
        func directions(_ verb: String) -> [Matcher] {
            ["left", "down", "up", "right"].map { direction -> Matcher in
                { command in
                    let words = command.split(separator: " ").map(String.init)
                    return words.first == verb && words.last == direction
                }
            }
        }
        func numbered(_ matches: @escaping (Int, String) -> Bool) -> [Matcher] {
            (1...9).map { number -> Matcher in { matches(number, $0) } }
        }
        let settingsBinding = bindings.first { binding in
            binding.mode == "service" && binding.source != .removed && binding.commands.contains { $0.contains("://settings") }
        }
        let serviceTitle = "Service mode: fix the layout, reload"
            + (settingsBinding.map { ", and \(KeyText.pretty($0.shortcut)) for Settings" } ?? "")

        var highlights: [ShortcutHighlight?] = []
        highlights.append(group("Focus the window to the left, below, above or right", directions("focus")))
        highlights.append(group("Move the window in that direction", directions("move")))
        highlights.append(group("Go to workspace 1 to 9", numbered { $1 == "workspace \($0)" }, keys: "1 \u{2026} 9"))
        highlights.append(group("Move the window to workspace 1 to 9", numbered { $1 == "move-node-to-workspace \($0)" }, keys: "1 \u{2026} 9"))
        highlights.append(group("Show a workspace\u{2019}s whole set, one on every monitor", numbered { $1.hasSuffix("ws-group.sh \($0)") }, keys: "1 \u{2026} 9"))
        highlights.append(group("Focus the previous or next monitor", [
            { $0.hasPrefix("focus-monitor") && $0.hasSuffix("prev") },
            { $0.hasPrefix("focus-monitor") && $0.hasSuffix("next") },
        ]))
        highlights.append(group("Tile the windows, or stack them as an accordion", [
            { $0.hasPrefix("layout tiles") },
            { $0.hasPrefix("layout accordion") },
        ]))
        highlights.append(group("Show every shortcut", [{ $0.hasSuffix("/shortcuts") }]))
        highlights.append(group(serviceTitle, [{ $0 == "mode service" }]))
        return highlights.compactMap { $0 }
    }
}

struct ShortcutHighlight: Identifiable, Hashable {
    let modifiers: String   // e.g. ⌥⌘
    let keys: String        // e.g. ← ↓ ↑ →
    let title: String
    var id: String { title }
}

/// AeroSpace's shortcut names, written the way macOS menus show them.
enum KeyText {
    static func parse(_ shortcut: String) -> (modifiers: Set<String>, key: String) {
        var parts = shortcut.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        let key = parts.popLast() ?? ""
        return (Set(parts), key)
    }

    /// In the order macOS uses: ⌃⌥⇧⌘.
    static func modifiers(_ modifiers: Set<String>) -> String {
        [("ctrl", "\u{2303}"), ("alt", "\u{2325}"), ("shift", "\u{21E7}"), ("cmd", "\u{2318}")]
            .filter { modifiers.contains($0.0) }
            .map(\.1)
            .joined()
    }

    static func key(_ key: String) -> String {
        let names = [
            "left": "\u{2190}", "right": "\u{2192}", "up": "\u{2191}", "down": "\u{2193}",
            "slash": "/", "backslash": "\\", "comma": ",", "period": ".", "semicolon": ";",
            "quote": "'", "backtick": "`", "minus": "\u{2212}", "equal": "=",
            "leftSquareBracket": "[", "rightSquareBracket": "]",
            "tab": "\u{21E5}", "enter": "\u{21A9}", "esc": "\u{238B}", "space": "Space", "backspace": "\u{232B}",
        ]
        if let name = names[key] { return name }
        return key.count == 1 ? key.uppercased() : key.prefix(1).uppercased() + key.dropFirst()
    }

    /// e.g. alt-cmd-shift-slash → ⌥⇧⌘/
    static func pretty(_ shortcut: String) -> String {
        let (modifiers, key) = parse(shortcut)
        return Self.modifiers(modifiers) + Self.key(key)
    }
}
