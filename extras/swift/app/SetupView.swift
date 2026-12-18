import AppKit
import SwiftUI

/// The setup window. Opens by itself whenever the app does until it is finished;
/// after that, from the app menu or aerospace-extras://setup.
final class SetupWindowController: NSWindowController, NSWindowDelegate {
    let setup = Setup()
    /// Called as the window closes, with whether setup was finished.
    var onClose: ((Bool) -> Void)?

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Set Up AeroSpace Extras"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        self.init(window: window)
        let view = SetupView(setup: setup) { [weak window] in window?.close() }
        window.contentViewController = NSHostingController(rootView: view)
        window.delegate = self
        window.center()
        setup.load()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        setup.finished || mayCloseWithUnsavedChanges(setup.settings, window: sender)
    }

    func windowWillClose(_ notification: Notification) {
        // Only the last step marks setup done (Setup.finish): closing or quitting
        // halfway leaves it to open again the next time the app does.
        onClose?(setup.finished)
    }

    func mayClose() -> Bool {
        setup.finished || mayCloseWithUnsavedChanges(setup.settings, window: window)
    }
}

struct SetupView: View {
    @ObservedObject var setup: Setup
    @ObservedObject var settings: SettingsModel
    let close: () -> Void

    init(setup: Setup, close: @escaping () -> Void = {}) {
        self.setup = setup
        self.settings = setup.settings
        self.close = close
    }

    var body: some View {
        HStack(spacing: 0) {
            SetupSidebar(setup: setup)
            Divider()
            VStack(spacing: 0) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .disabled(!settings.isLoaded && setup.step != .welcome)
                SetupFooter(setup: setup, close: close)
            }
        }
        .frame(width: 780, height: 580)
    }

    @ViewBuilder private var content: some View {
        switch setup.step {
        case .welcome: WelcomeStep(setup: setup, settings: settings)
        case .monitors: MonitorsStep(settings: settings)
        case .preferences: PreferencesStep(setup: setup, settings: settings)
        case .shortcuts: ShortcutsStep(setup: setup, settings: settings)
        case .profiles: ProfilesStep()
        case .finish: FinishStep(setup: setup, settings: settings)
        }
    }
}

// MARK: - Frame

struct SetupSidebar: View {
    @ObservedObject var setup: Setup

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.split.3x1")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                Text("AeroSpace\nExtras").font(.headline).lineSpacing(0)
            }
            .padding(.bottom, 22)
            ForEach(SetupStep.allCases) { step in
                let isCurrent = step == setup.step
                let isDone = step.rawValue < setup.step.rawValue || setup.finished
                HStack(spacing: 10) {
                    Image(systemName: isDone ? "checkmark.circle.fill" : step.symbol)
                        .foregroundStyle(isDone ? Color.green : isCurrent ? Color.accentColor : Color.secondary)
                        .frame(width: 20)
                    Text(step.title)
                        .fontWeight(isCurrent ? .semibold : .regular)
                        .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
                    Spacer()
                }
                .padding(.vertical, 7)
                .padding(.horizontal, 10)
                .background(RoundedRectangle(cornerRadius: 7).fill(isCurrent ? Color.accentColor.opacity(0.12) : .clear))
                .contentShape(Rectangle())
                // Steps already seen can be gone back to.
                .onTapGesture { if step.rawValue < setup.step.rawValue && !setup.finished { setup.step = step } }
            }
            Spacer()
        }
        .padding(.top, 44)
        .padding(.horizontal, 14)
        .frame(width: 200)
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.035))
    }
}

struct SetupFooter: View {
    @ObservedObject var setup: Setup
    @ObservedObject var settings: SettingsModel
    let close: () -> Void

    init(setup: Setup, close: @escaping () -> Void) {
        self.setup = setup
        self.settings = setup.settings
        self.close = close
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                if !setup.isFirstStep && !setup.finished {
                    Button("Back") { setup.back() }.disabled(settings.isBusy)
                }
                if settings.isBusy {
                    ProgressView().controlSize(.small)
                    Text(settings.status).foregroundStyle(.secondary).lineLimit(1)
                }
                if let error = settings.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .lineLimit(2)
                        .help(error)
                }
                Spacer()
                buttons
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
    }

    @ViewBuilder private var buttons: some View {
        if setup.finished {
            Button("Done", action: close).keyboardShortcut(.defaultAction)
        } else if setup.step == .finish {
            if settings.active {
                Button("Finish") { setup.finish(switching: false) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(settings.isBusy || !settings.isLoaded)
            } else {
                Button("Not Now") { setup.finish(switching: false) }
                    .disabled(settings.isBusy || !settings.isLoaded)
                Button("Switch to the Extras") { setup.finish(switching: true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(settings.isBusy || !settings.isLoaded || !setup.aerospaceInstalled)
            }
        } else {
            Button("Continue") { setup.next() }
                .keyboardShortcut(.defaultAction)
                .disabled(settings.isBusy)
        }
    }
}

/// A step's heading and the sentence under it.
struct StepHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 22, weight: .semibold))
            Text(subtitle)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 28)
        .padding(.top, 40)
        .padding(.bottom, 14)
    }
}

// MARK: - Steps

struct WelcomeStep: View {
    @ObservedObject var setup: Setup
    @ObservedObject var settings: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(
                title: "Welcome to AeroSpace Extras",
                subtitle: "A few choices for this Mac: which monitor gets which workspaces, how windows are spaced, and the shortcuts worth knowing. Nothing changes until the last step, and everything stays editable in Settings."
            )
            VStack(alignment: .leading, spacing: 14) {
                Text("This Mac").font(.headline)
                if setup.aerospaceInstalled {
                    CheckRow(state: .good, text: "AeroSpace is installed.")
                } else {
                    CheckRow(state: .bad, text: "AeroSpace isn\u{2019}t installed. The extras run on top of it. Run this in Terminal, then come back here:")
                    HStack {
                        Text(Setup.installAeroSpaceCommand)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(Setup.installAeroSpaceCommand, forType: .string)
                        }
                    }
                    .padding(.leading, 30)
                    Link("Other ways to install AeroSpace", destination: URL(string: "https://nikitabobko.github.io/AeroSpace/guide#installation")!)
                        .padding(.leading, 30)
                }
                if !settings.isLoaded {
                    CheckRow(state: .waiting, text: "Checking AeroSpace\u{2026}")
                } else if settings.active {
                    CheckRow(state: .good, text: "AeroSpace is already running the extras.")
                } else if settings.aerospaceRunning {
                    CheckRow(state: .info, text: "AeroSpace is running its own config. It keeps doing so unless you switch at the end; you can switch back any time.")
                } else {
                    CheckRow(state: .info, text: "AeroSpace isn\u{2019}t running. Setup can start it with the extras at the end.")
                }
                if settings.isLoaded {
                    let count = settings.connected.count
                    CheckRow(
                        state: count > 0 ? .good : .info,
                        text: count > 0
                            ? "\(count) monitor\(count == 1 ? "" : "s") connected: \(settings.connected.joined(separator: ", "))."
                            : "No monitors listed yet. AeroSpace reports them while it runs."
                    )
                }
            }
            .padding(.horizontal, 28)
        }
    }
}

struct CheckRow: View {
    enum State { case good, bad, info, waiting }
    let state: State
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Group {
                switch state {
                case .good: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .bad: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                case .info: Image(systemName: "info.circle.fill").foregroundStyle(.secondary)
                case .waiting: ProgressView().controlSize(.small)
                }
            }
            .frame(width: 20)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct MonitorsStep: View {
    @ObservedObject var settings: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(
                title: "Which monitor gets which workspaces",
                subtitle: "Workspaces are dealt out to the connected monitors in this order. Put the one you look at most first: it gets workspace 1. Monitors you use elsewhere, like at another desk, can be added now and keep their place."
            )
            MonitorPreview(settings: settings)
                .padding(.horizontal, 28)
                .padding(.bottom, 4)
            MonitorsTab(model: settings, showsIntro: false)
                .padding(.horizontal, 12)
        }
    }
}

/// The connected monitors side by side, in order, with the workspaces each gets.
struct MonitorPreview: View {
    @ObservedObject var settings: SettingsModel

    var body: some View {
        let live = settings.monitors.filter(settings.isConnected)
        HStack(alignment: .bottom, spacing: 14) {
            if live.isEmpty {
                Text("Connected monitors show up here while AeroSpace runs.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 90)
            }
            ForEach(Array(live.enumerated()), id: \.element) { index, monitor in
                VStack(spacing: 4) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(index == 0 ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(index == 0 ? Color.accentColor : Color.primary.opacity(0.25), lineWidth: 1.5)
                        Text(settings.workspaces(for: monitor) ?? "")
                            .font(.system(.title3, design: .rounded).weight(.semibold))
                            .foregroundStyle(index == 0 ? Color.accentColor : Color.primary)
                    }
                    .frame(width: 130, height: 76)
                    Rectangle().fill(Color.primary.opacity(0.25)).frame(width: 26, height: 6)
                    Text(monitor).font(.caption).lineLimit(1).frame(maxWidth: 130)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PreferencesStep: View {
    @ObservedObject var setup: Setup
    @ObservedObject var settings: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(
                title: "How windows are laid out",
                subtitle: "These apply to this Mac only. Settings has every other option."
            )
            Form {
                Section("Gaps") {
                    HStack(spacing: 28) {
                        VStack(spacing: 10) {
                            GapRow(setup: setup, title: "Between windows", keys: Setup.windowGapKeys)
                            Divider()
                            GapRow(setup: setup, title: "At the screen edges", keys: Setup.edgeGapKeys)
                        }
                        LayoutPreview(
                            inner: setup.gap(Setup.windowGapKeys),
                            outer: setup.gap(Setup.edgeGapKeys),
                            accordion: settings.value("default-root-container-layout")?.string == "accordion"
                        )
                        .frame(width: 150, height: 92)
                    }
                    .padding(.vertical, 4)
                }
                Section("Windows") {
                    ForEach(options) { OptionRow(model: settings, option: $0) }
                }
            }
            .formStyle(.grouped)
        }
    }

    private var options: [Option] {
        let all = SettingsModel.optionGroups.flatMap(\.options)
        return Setup.preferenceKeys.compactMap { key in all.first { $0.key == key } }
    }
}

struct GapRow: View {
    @ObservedObject var setup: Setup
    let title: String
    let keys: [String]

    var body: some View {
        let binding = Binding<Int>(get: { setup.gap(keys) }, set: { setup.setGap(keys, $0) })
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if setup.gapsDiffer(keys) {
                    Text("These differ now; this sets them all.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            TextField("", value: binding, format: .number)
                .multilineTextAlignment(.trailing)
                .frame(width: 48)
            Stepper("", value: binding, in: 0...100).labelsHidden()
            Text("pt").foregroundStyle(.secondary)
        }
    }
}

/// A sketch of a screen tiled the way the chosen gaps and layout would tile it.
struct LayoutPreview: View {
    let inner: Int
    let outer: Int
    let accordion: Bool

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let edge = CGFloat(min(outer, 16)) * 0.75 + 1
            let gap = CGFloat(min(inner, 16)) * 0.75 + 1
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08))
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.3), lineWidth: 1.5)
                let area = CGRect(x: edge, y: edge, width: size.width - 2 * edge, height: size.height - 2 * edge)
                ForEach(Array(frames(in: area, gap: gap).enumerated()), id: \.offset) { _, window in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(window.focused ? Color.accentColor.opacity(0.85) : Color(nsColor: .controlBackgroundColor))
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.accentColor.opacity(0.9), lineWidth: 1))
                        .frame(width: window.frame.width, height: window.frame.height)
                        .offset(x: window.frame.minX, y: window.frame.minY)
                }
            }
        }
        .accessibilityLabel("Preview of the window layout")
    }

    /// The windows, back to front.
    private func frames(in area: CGRect, gap: CGFloat) -> [(frame: CGRect, focused: Bool)] {
        if accordion {
            // One window in front, the ones before and after it peeking out at the sides.
            let peek: CGFloat = 12
            return [
                (CGRect(x: area.minX, y: area.minY, width: area.width - 2 * peek, height: area.height), false),
                (CGRect(x: area.minX + 2 * peek, y: area.minY, width: area.width - 2 * peek, height: area.height), false),
                (area.insetBy(dx: peek, dy: 0), true),
            ]
        }
        let half = (area.width - gap) / 2
        let third = (area.height - gap) / 2
        return [
            (CGRect(x: area.minX, y: area.minY, width: half, height: area.height), true),
            (CGRect(x: area.minX + half + gap, y: area.minY, width: half, height: third), false),
            (CGRect(x: area.minX + half + gap, y: area.minY + third + gap, width: half, height: third), false),
        ]
    }
}

struct ShortcutsStep: View {
    @ObservedObject var setup: Setup
    @ObservedObject var settings: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(
                title: "Shortcuts worth knowing",
                subtitle: "The ones you\u{2019}ll use most, as this Mac has them. Settings \u{25B8} Shortcuts changes any of them."
            )
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 11) {
                    ForEach(setup.highlights) { highlight in
                        GridRow {
                            Keycaps(modifiers: highlight.modifiers, keys: highlight.keys)
                                .gridColumnAlignment(.trailing)
                            Text(highlight.title).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct Keycaps: View {
    let modifiers: String
    let keys: String

    var body: some View {
        HStack(spacing: 4) {
            if !modifiers.isEmpty { cap(modifiers) }
            cap(keys)
        }
    }

    private func cap(_ text: String) -> some View {
        Text(text)
            .font(.system(.body, design: .rounded).weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.18)))
    }
}

struct ProfilesStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(
                title: "Save a workspace, reopen it later",
                subtitle: "A profile remembers the windows on some workspaces, so a whole setup for one task comes back in one go."
            )
            VStack(alignment: .leading, spacing: 18) {
                Point(symbol: "square.and.arrow.down", title: "Save what\u{2019}s on screen", text: "The AeroSpace Extras window saves the windows on the workspaces you pick, including the folder each Ghostty window is in and the tab each browser shows.")
                Point(symbol: "magnifyingglass", title: "Open it from Spotlight", text: "Each profile gets a launcher called \u{201C}Workspace\u{201D} and its name. Opening it brings the windows back on the same workspaces.")
                Point(symbol: "lock.shield", title: "macOS asks first", text: "The first time a profile is saved, macOS asks to let AeroSpace Extras read Ghostty and your browsers. That\u{2019}s how it finds the folders and tabs.")
                Point(symbol: "internaldrive", title: "Kept on this Mac", text: "Profiles hold window titles, folders and tabs, so they stay on this Mac and never go into the repo.")
            }
            .padding(.horizontal, 28)
        }
    }
}

struct Point: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.semibold)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct FinishStep: View {
    @ObservedObject var setup: Setup
    @ObservedObject var settings: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if setup.finished {
                StepHeader(title: doneTitle, subtitle: doneText)
            } else {
                StepHeader(
                    title: settings.active ? "Ready" : "Ready to switch",
                    subtitle: settings.active
                        ? "AeroSpace already runs the extras, so your choices apply as soon as they\u{2019}re saved."
                        : "Switching restarts AeroSpace with the extras, now and at every login. Your windows stay open. Settings has a button to switch back to your own config any time."
                )
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("Your choices").font(.headline)
                CheckRow(state: .good, text: monitorSummary)
                CheckRow(state: .good, text: preferenceSummary)
                if !setup.finished && !settings.active {
                    Text("What switching does").font(.headline).padding(.top, 14)
                    Point(symbol: "arrow.triangle.2.circlepath", title: "AeroSpace restarts with the extras\u{2019} config", text: "Your own config stays where it is, untouched.")
                    Point(symbol: "display.2", title: "Workspaces follow your monitors", text: "Plug a monitor in or out and the workspaces are dealt out again in your order.")
                    Point(symbol: "arrow.uturn.backward", title: "Easy to undo", text: "Settings \u{25B8} Switch Back returns to your own config, now and at login.")
                }
            }
            .padding(.horizontal, 28)
        }
    }

    private var monitorSummary: String {
        let live = settings.monitors.filter(settings.isConnected)
        let order = settings.monitors
        if order.isEmpty { return "Monitors take workspaces in AeroSpace\u{2019}s order." }
        let first = live.first ?? order[0]
        return "\(first) gets workspace 1" + (order.count > 1 ? "; \(order.count) monitors in your order." : ".")
    }

    /// What changed on this Mac, in the words the Preferences step uses.
    private var preferenceSummary: String {
        var changes: [String] = []
        var covered = Set<String>()
        for (title, keys) in [("gaps between windows", Setup.windowGapKeys), ("gaps at the edges", Setup.edgeGapKeys)] {
            covered.formUnion(keys)
            if keys.contains(where: { settings.overrides[$0] != nil }) {
                changes.append("\(title) \(setup.gap(keys)) pt")
            }
        }
        for option in SettingsModel.optionGroups.flatMap(\.options)
        where settings.overrides[option.key] != nil && !covered.contains(option.key) {
            covered.insert(option.key)
            switch settings.value(option.key) {
            case .bool(let on)?: changes.append(option.title.lowercased() + (on ? " on" : " off"))
            case let value?: changes.append("\(option.title.lowercased()): \(value.string ?? value.jsonText)")
            case nil: changes.append(option.title.lowercased() + " removed")
            }
        }
        let others = settings.overrides.keys.filter { !covered.contains($0) }.count
        if others > 0 { changes.append("\(others) other setting\(others == 1 ? "" : "s")") }
        if changes.isEmpty { return "Using the shared preferences as they are." }
        let text = ListFormatter.localizedString(byJoining: changes)
        return "Changed on this Mac: " + text + "."
    }

    private var doneTitle: String {
        setup.switched || settings.active ? "AeroSpace is running the extras" : "Saved"
    }

    private var doneText: String {
        if setup.switched || settings.active {
            return "Try \(setup.highlights.first { $0.title.hasPrefix("Show every") }.map { $0.modifiers + $0.keys } ?? "the shortcut popup") to see every shortcut. Settings, in the app menu, changes anything you chose here."
        }
        return "AeroSpace keeps running its own config. When you want the extras, open Settings and click Switch, or run switch.sh on."
    }
}
