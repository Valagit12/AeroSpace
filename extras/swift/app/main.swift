import Cocoa
import Foundation

struct WorkspaceState: Decodable {
    let ok: Bool
    let profiles: [ProfileInfo]
    let workspaces: [WorkspaceInfo]
    let monitors: [String]
}

struct WorkspaceInfo: Decodable {
    let name: String
    let monitor: String
    let visible: Bool
    let focused: Bool
    let allowed: Bool
    let windows: Int
}

struct ProfileInfo: Decodable {
    let name: String
    let workspaces: [String]
    let apps: [String]
    let windows: Int
    let updated_at: String

    var detail: String {
        var parts: [String] = []
        parts.append(workspaces.isEmpty ? "No workspaces" : "Workspace \(workspaces.joined(separator: ", "))")
        parts.append(apps.isEmpty ? "\(windows) windows" : apps.joined(separator: ", "))
        if let date = ISO8601DateFormatter().date(from: updated_at) {
            let formatter = DateFormatter()
            formatter.dateFormat = "MMM d"
            parts.append("saved \(formatter.string(from: date))")
        }
        return parts.joined(separator: "  ·  ")
    }
}

enum Mode { case create, open, remove }

extension WorkflowRunner {
    static func state() throws -> WorkspaceState {
        let data = try run(["state"]).data(using: .utf8) ?? Data()
        return try JSONDecoder().decode(WorkspaceState.self, from: data)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    var window: NSWindow!
    var state = WorkspaceState(ok: true, profiles: [], workspaces: [], monitors: [])
    var mode: Mode = .create

    let createRadio = NSButton(radioButtonWithTitle: "Create new workspace", target: nil, action: nil)
    let openRadio = NSButton(radioButtonWithTitle: "Open existing workspace", target: nil, action: nil)
    let removeRadio = NSButton(radioButtonWithTitle: "Remove existing workspace", target: nil, action: nil)

    let nameField = NSTextField()
    let optionStack = NSStackView()
    var workspaceBoxes: [String: NSButton] = [:]
    var monitorBoxes: [String: NSButton] = [:]
    let openTable = NSTableView()
    let removeTable = NSTableView()

    var createSection = NSView()
    var openSection = NSView()
    var removeSection = NSView()
    let goButton = NSButton(title: "Create", target: nil, action: nil)
    let spinner = NSProgressIndicator()
    let statusLabel = NSTextField(labelWithString: "")
    var isBusy = false
    var isLoading = true
    // Set before the window is built when the app was launched only to restore.
    var isHeadless = false
    // Set before the window is built when the app was launched to show Settings or setup.
    var launchedForSettings = false
    var launchedForSetup = false
    var didBuildUI = false
    var settingsWindow: SettingsWindowController?
    var setupWindow: SetupWindowController?

    // MARK: URL launches

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Registered here, not in didFinishLaunching: a launch-by-URL delivers
        // its event between the two, and an unregistered handler drops it.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleURLEvent(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc func handleURLEvent(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard
            let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
            let url = URLComponents(string: text),
            url.scheme == urlScheme
        else { return }
        if url.host == "settings" {
            // aerospace-extras://settings, e.g. from a key binding.
            if didBuildUI { openSettings() } else { launchedForSettings = true }
            return
        }
        if url.host == "setup" {
            // aerospace-extras://setup, e.g. from install.sh.
            if didBuildUI { openSetup() } else { launchedForSetup = true }
            return
        }
        guard url.host == "restore" else { return }
        let name = String(url.path.dropFirst())
        guard !name.isEmpty else { return }
        if didBuildUI {
            // The manager is already open, so restore in place and stay open.
            restore(named: name, thenQuit: false)
        } else {
            // Launched purely to restore: no window, no Dock icon, no menu bar.
            isHeadless = true
            NSApp.setActivationPolicy(.prohibited)
            restore(named: name, thenQuit: true)
        }
    }

    func restore(named name: String, thenQuit: Bool) {
        DispatchQueue.global(qos: .userInitiated).async {
            let failure: String?
            do {
                _ = try WorkflowRunner.run(["restore", name])
                failure = nil
            } catch {
                failure = (error as NSError).localizedDescription
            }
            DispatchQueue.main.async {
                if let failure {
                    if thenQuit {
                        // Nothing is on screen to show it in, so make the
                        // failure visible rather than exiting silently.
                        NSApp.setActivationPolicy(.regular)
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    self.inform("Could not restore \(name)", failure)
                } else if !thenQuit {
                    self.refresh(status: "Restored \(name)")
                }
                if thenQuit { NSApp.terminate(nil) }
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A restore launch has no UI to build; the URL handler owns this run.
        if isHeadless { return }
        didBuildUI = true
        NSApp.setActivationPolicy(.regular)
        buildMenu()
        if launchedForSettings {
            openSettings()
        } else if launchedForSetup || !Setup.isDone {
            // The first time, setup comes first; the profile window follows it.
            openSetup()
        } else {
            showMainWindow()
        }
    }

    /// The profile manager, built the first time it is shown.
    @objc func showMainWindow() {
        if window != nil {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        buildWindow()
        setMode(.create)
        NSApp.activate(ignoringOtherApps: true)
        window.makeFirstResponder(nameField)
        // Window is on screen before any aerospace call: those walk the accessibility API
        // and can stall for seconds when another app is slow to answer.
        refresh(status: "Reading workspaces\u{2026}", renderWorkspaceOptions: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if settingsWindow?.mayClose() == false || setupWindow?.mayClose() == false { return .terminateCancel }
        return .terminateNow
    }

    @objc func openSetup() {
        if setupWindow == nil {
            let controller = SetupWindowController()
            controller.onClose = { [weak self] finished in
                self?.setupWindow = nil
                // Done goes on to the profile window; closing early just closes.
                if finished { self?.showMainWindow() }
            }
            setupWindow = controller
        }
        setupWindow?.showWindow(nil)
        setupWindow?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func openSettings() {
        if settingsWindow == nil { settingsWindow = SettingsWindowController() }
        settingsWindow?.showWindow(nil)
        settingsWindow?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Layout

    func buildMenu() {
        let menu = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem()
            item.submenu = NSMenu(title: title)
            items.forEach { item.submenu?.addItem($0) }
            menu.addItem(item)
        }
        func item(_ title: String, _ action: Selector, _ key: String, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            return item
        }
        submenu("AeroSpace Extras", [
            item("Settings\u{2026}", #selector(openSettings), ",", target: self),
            item("Set Up AeroSpace Extras\u{2026}", #selector(openSetup), "", target: self),
            .separator(),
            item("Quit AeroSpace Extras", #selector(NSApplication.terminate(_:)), "q"),
        ])
        // Without an Edit menu, copy and paste do not work in text fields.
        submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "Z"),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        submenu("Window", [
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            .separator(),
            item("Workspaces", #selector(showMainWindow), "0", target: self),
        ])
        NSApp.mainMenu = menu
    }

    func buildWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 660),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Workspaces"
        window.isReleasedWhenClosed = false

        for radio in [createRadio, openRadio, removeRadio] {
            radio.target = self
            radio.action = #selector(radioChanged(_:))
            radio.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        }

        nameField.placeholderString = "Name"
        nameField.delegate = self
        let nameRow = NSStackView(views: [NSTextField(labelWithString: "Name:"), nameField])
        nameRow.orientation = .horizontal
        nameRow.spacing = 8

        optionStack.orientation = .vertical
        optionStack.alignment = .leading
        optionStack.spacing = 6
        optionStack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)

        createSection = section([nameRow, scroll(optionStack, height: 180)])
        openSection = section([scroll(configure(openTable), height: 130)])
        removeSection = section([scroll(configure(removeTable), height: 130)])
        openTable.doubleAction = #selector(go)
        openTable.target = self

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        goButton.target = self
        goButton.action = #selector(go)
        goButton.keyEquivalent = "\r"
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.widthAnchor.constraint(equalToConstant: 16).isActive = true
        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let settings = NSButton(title: "Settings\u{2026}", target: self, action: #selector(openSettings))
        let buttons = NSStackView(views: [settings, spinner, statusLabel, spacer, cancel, goButton])
        buttons.orientation = .horizontal

        let root = NSStackView(views: [
            createRadio, createSection,
            openRadio, openSection,
            removeRadio, removeSection,
            buttons
        ])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 8
        root.setCustomSpacing(18, after: createSection)
        root.setCustomSpacing(18, after: openSection)
        root.setCustomSpacing(18, after: removeSection)
        root.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        root.translatesAutoresizingMaskIntoConstraints = false
        for view in [createSection, openSection, removeSection, buttons] {
            view.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -40).isActive = true
        }

        let content = NSView()
        content.addSubview(root)
        window.contentView = content
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            root.topAnchor.constraint(equalTo: content.topAnchor),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func section(_ views: [NSView]) -> NSView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 0, right: 0)
        for view in views {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -22).isActive = true
        }
        return stack
    }

    func scroll(_ document: NSView, height: CGFloat) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
        if document is NSTableView {
            scroll.documentView = document
        } else {
            // Pin a flipped container so the checkbox list starts at the top and scrolls down.
            let clip = FlippedView()
            clip.translatesAutoresizingMaskIntoConstraints = false
            document.translatesAutoresizingMaskIntoConstraints = false
            clip.addSubview(document)
            scroll.documentView = clip
            NSLayoutConstraint.activate([
                document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
                document.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
                document.topAnchor.constraint(equalTo: clip.topAnchor),
                document.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
                clip.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
            ])
        }
        return scroll
    }

    func configure(_ table: NSTableView) -> NSTableView {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("profile"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 40
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        return table
    }

    // MARK: Data

    /// Everything that shells out runs here: off the main thread, with the window still live.
    func setBusy(_ busy: Bool, _ message: String = "") {
        isBusy = busy
        busy ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
        statusLabel.stringValue = message
        goButton.isEnabled = !busy
    }

    func runWorkflow(
        _ args: [String],
        status: String,
        onFailure: ((Error) -> Void)? = nil,
        onSuccess: @escaping (String) -> Void
    ) {
        if isBusy { return }
        setBusy(true, status)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try WorkflowRunner.run(args) }
            DispatchQueue.main.async {
                self.setBusy(false)
                switch result {
                case .success(let output): onSuccess(output)
                case .failure(let error): onFailure.map { $0(error) } ?? self.showError(error)
                }
            }
        }
    }

    func refresh(status: String, renderWorkspaceOptions: Bool = false, then: (() -> Void)? = nil) {
        if isBusy { return }
        setBusy(true, status)
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = Result { try WorkflowRunner.state() }
            DispatchQueue.main.async {
                self.setBusy(false)
                self.isLoading = false
                switch loaded {
                case .success(let state): self.state = state
                case .failure(let error): self.showError(error)
                }
                // Only on first load: re-rendering would clear checkboxes the user has set.
                if renderWorkspaceOptions { self.renderOptions() }
                self.openTable.reloadData()
                self.removeTable.reloadData()
                then?()
            }
        }
    }

    func renderOptions() {
        optionStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        workspaceBoxes.removeAll()
        monitorBoxes.removeAll()

        optionStack.addArrangedSubview(header("Monitors"))
        for monitor in state.monitors {
            let showing = state.workspaces.first { $0.monitor == monitor && $0.visible }
            let title = monitor + (showing.map { "  —  showing workspace \($0.name)" } ?? "")
            let box = checkbox(title, #selector(monitorToggled(_:)))
            box.identifier = NSUserInterfaceItemIdentifier(monitor)
            box.state = showing != nil ? .on : .off
            monitorBoxes[monitor] = box
            optionStack.addArrangedSubview(box)
        }

        optionStack.addArrangedSubview(header("Workspaces"))
        for workspace in state.workspaces where workspace.allowed {
            var parts = ["Workspace \(workspace.name)", workspace.monitor, "\(workspace.windows) window" + (workspace.windows == 1 ? "" : "s")]
            if workspace.focused { parts.append("focused") } else if workspace.visible { parts.append("on screen") }
            let box = checkbox(parts.joined(separator: "  ·  "), #selector(workspaceToggled(_:)))
            box.identifier = NSUserInterfaceItemIdentifier(workspace.name)
            box.state = workspace.visible ? .on : .off
            workspaceBoxes[workspace.name] = box
            optionStack.addArrangedSubview(box)
        }
    }

    func header(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text.uppercased())
        field.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        field.textColor = .secondaryLabelColor
        return field
    }

    func checkbox(_ title: String, _ action: Selector) -> NSButton {
        NSButton(checkboxWithTitle: title, target: self, action: action)
    }

    func selectedWorkspaces() -> [String] {
        workspaceBoxes.compactMap { $0.value.state == .on ? $0.key : nil }.sorted { Int($0)! < Int($1)! }
    }

    func profile(in table: NSTableView) -> ProfileInfo? {
        let row = table.selectedRow
        return row >= 0 && row < state.profiles.count ? state.profiles[row] : nil
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { max(state.profiles.count, 1) }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let title: NSTextField
        let detail: NSTextField
        if state.profiles.isEmpty {
            title = NSTextField(labelWithString: isLoading ? "Reading workspaces\u{2026}" : "No saved workspaces yet")
            detail = NSTextField(labelWithString: isLoading ? "" : "Create one above.")
        } else {
            let profile = state.profiles[row]
            title = NSTextField(labelWithString: profile.name)
            detail = NSTextField(labelWithString: profile.detail)
        }
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        detail.font = NSFont.systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.toolTip = detail.stringValue
        let stack = NSStackView(views: [title, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 6)
        return stack
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { !state.profiles.isEmpty }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let table = notification.object as? NSTableView, table.selectedRow >= 0 else { return }
        setMode(table === openTable ? .open : .remove)
    }

    // MARK: Mode

    func setMode(_ newMode: Mode) {
        mode = newMode
        createRadio.state = mode == .create ? .on : .off
        openRadio.state = mode == .open ? .on : .off
        removeRadio.state = mode == .remove ? .on : .off
        createSection.alphaValue = mode == .create ? 1 : 0.45
        openSection.alphaValue = mode == .open ? 1 : 0.45
        removeSection.alphaValue = mode == .remove ? 1 : 0.45
        if mode != .open { openTable.deselectAll(nil) }
        if mode != .remove { removeTable.deselectAll(nil) }
        switch mode {
        case .create: goButton.title = "Create"
        case .open: goButton.title = "Open"
        case .remove: goButton.title = "Remove"
        }
    }

    @objc func radioChanged(_ sender: NSButton) {
        setMode(sender === createRadio ? .create : sender === openRadio ? .open : .remove)
    }

    func controlTextDidChange(_ obj: Notification) { if mode != .create { setMode(.create) } }

    @objc func monitorToggled(_ sender: NSButton) {
        setMode(.create)
        guard let monitor = sender.identifier?.rawValue,
              let showing = state.workspaces.first(where: { $0.monitor == monitor && $0.visible }) else { return }
        workspaceBoxes[showing.name]?.state = sender.state
    }

    @objc func workspaceToggled(_ sender: NSButton) { setMode(.create) }

    // MARK: Actions

    // Closes this window; the app quits once Settings is closed too.
    @objc func cancel() { window.performClose(nil) }

    @objc func go() {
        switch mode {
        case .create: createWorkspace()
        case .open: openWorkspace()
        case .remove: removeWorkspace()
        }
    }

    func createWorkspace() {
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return showError(simpleError("Give the new workspace a name.")) }
        let workspaces = selectedWorkspaces()
        if workspaces.isEmpty { return showError(simpleError("Check at least one monitor or workspace to save.")) }
        var args = ["save", name]
        if state.profiles.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            if !confirm("\(name) already exists", "Replace it with what's on screen now?", "Replace") { return }
            args.append("--force")
        }
        for workspace in workspaces { args += ["--workspace", workspace] }
        runWorkflow(args, status: "Saving \(name)\u{2026}") { _ in
            self.inform("Saved \(name)", "Open it again from here, or search \u{201C}Workspace \(name)\u{201D} in Spotlight.")
            NSApp.terminate(nil)
        }
    }

    func openWorkspace() {
        guard let profile = profile(in: openTable) else { return showError(simpleError("Pick a workspace to open.")) }
        runWorkflow(
            ["restore", profile.name],
            status: "Opening \(profile.name)\u{2026}",
            onFailure: { error in
                self.window.makeKeyAndOrderFront(nil)
                self.showError(error)
            },
            onSuccess: { _ in NSApp.terminate(nil) }
        )
        // Get out of the way of the windows being moved, but only after the call is in flight.
        window.orderOut(nil)
    }

    func removeWorkspace() {
        guard let profile = profile(in: removeTable) else { return showError(simpleError("Pick a workspace to remove.")) }
        if !confirm("Remove \(profile.name)?", "This deletes the saved layout and its Spotlight launcher. Your open windows are not touched.", "Remove") { return }
        runWorkflow(["delete", profile.name, "--yes"], status: "Removing \(profile.name)\u{2026}") { _ in
            self.refresh(status: "Removing\u{2026}") {
                self.setMode(.remove)
                self.statusLabel.stringValue = "Removed \(profile.name)."
            }
        }
    }

    // MARK: Alerts

    func confirm(_ title: String, _ message: String, _ button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        return alert.runModal() == .alertFirstButtonReturn
    }

    func inform(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "AeroSpace Extras"
        alert.informativeText = (error as NSError).localizedDescription
        alert.alertStyle = .warning
        alert.runModal()
    }

    func simpleError(_ message: String) -> NSError {
        NSError(domain: "AeroSpace Extras", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
