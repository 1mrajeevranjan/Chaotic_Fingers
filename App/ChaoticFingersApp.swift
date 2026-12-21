import SwiftUI
import AppKit
import ServiceManagement
import ApplicationServices
import ChaoticFingersCore

@main
struct ChaoticFingersApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // The scene exists only because an App needs one, and because SwiftUI
        // opens it at launch it is parked out of sight immediately. The real
        // settings window is hosted by the delegate: SwiftUI reapplies its own
        // title bar whenever this scene is shown, which clobbered the centred
        // title and the native title bar metrics every time.
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { AppDelegate.shared?.openSettings() }
                    .keyboardShortcut(",", modifiers: .command)
            }
            AppCommands()
            CommandGroup(replacing: .appInfo) {
                Button("About Chaotic Fingers") {
                    NSApp.orderFrontStandardAboutPanel(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    /// `NSApp.delegate as? AppDelegate` returns nil under
    /// `@NSApplicationDelegateAdaptor` — SwiftUI does not leave our instance
    /// there — so every view and command that looked the delegate up that way
    /// silently did nothing. Hold an explicit reference instead.
    private(set) static var shared: AppDelegate?

    let blocker = InputBlocker()
    private var updates: UpdateController?
    private let releaseNotes = ReleaseNotesModel()
    var mainWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private lazy var statusPanel = BlockingStatusPanel()

    enum DefaultsKey {
        static let showInMenuBar = "showInMenuBar"
        static let launchAtLogin = "launchAtLogin"
        static let appAppearance = "appAppearance"
        static let defaultBlockingMode = "defaultBlockingMode"

        static let registered: [String: Any] = [
            showInMenuBar: false,
            launchAtLogin: false,
            appAppearance: AppAppearance.system.rawValue,
            defaultBlockingMode: BlockingMode.keyboard.rawValue
        ]
    }

    // Read straight from the store. `@AppStorage` is a DynamicProperty: outside
    // a SwiftUI view nothing drives its updates, so it can hand back the value
    // it was initialised with long after the store has moved on.
    private var showInMenuBar: Bool { UserDefaults.standard.bool(forKey: DefaultsKey.showInMenuBar) }
    private var launchAtLogin: Bool { UserDefaults.standard.bool(forKey: DefaultsKey.launchAtLogin) }

    private var appAppearance: AppAppearance {
        AppAppearance(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.appAppearance) ?? "") ?? .system
    }

    private var defaultBlockingMode: BlockingMode {
        BlockingMode(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.defaultBlockingMode) ?? "") ?? .keyboard
    }

    static let appName = "Chaotic Fingers"

    private var warningReset: DispatchWorkItem?
    private var mouseMonitor: Any?
    /// Set from the mouse-down that precedes the button's mouse-up action.
    private var lastClickWasSecondary = false
    private var hasPromptedForAccessibility = false

    /// SwiftUI's settings window, parked out of sight at launch.
    private var settingsWindow: NSWindow?

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: DefaultsKey.registered)

        blocker.onDeactivate = { [weak self] mode in
            guard let self else { return }
            self.mainWindow?.level = .normal
            self.refreshStatusItem()
            self.statusPanel.show(mode, blocked: false)
            self.updates?.blockingEnded()
        }

        applyLoginItemSettings()
        applyAppearanceSettings()
        applyAccessMode(menuBar: showInMenuBar)
        updates = UpdateController(isBlocking: { [weak self] in self?.blocker.isBlocking ?? false })
        Task { await releaseNotes.load() }

        if !showInMenuBar && !AXIsProcessTrusted() {
            showOnboarding()
        }

        captureSettingsWindow()
    }

    /// Closing the window must not quit the app when the menu bar item is the
    /// only remaining way back in.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !showInMenuBar
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let toggle = NSMenuItem(
            title: blocker.isBlocking ? "Stop Blocking" : "Start Blocking (\(defaultBlockingMode.shortTitle))",
            action: #selector(toggleFromDock),
            keyEquivalent: ""
        )
        toggle.target = self
        menu.addItem(toggle)

        let dashboard = NSMenuItem(title: "Dashboard", action: #selector(showMainWindow), keyEquivalent: "")
        dashboard.target = self
        menu.addItem(dashboard)
        return menu
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Leaving a tap installed would keep input dead after the app is gone.
        // Skip the confirmation panel during shutdown.
        blocker.onDeactivate = nil
        blocker.stopBlocking()
    }

    @objc private func toggleFromDock() {
        toggleBlocking()
    }

    /// `Settings` is the only SwiftUI scene in the App body, so SwiftUI opens
    /// it at launch on top of the real window. Park it out of sight instead of
    /// closing it — a closed scene window leaves `showSettingsWindow:` with
    /// nothing to reopen, which made "Settings…" fall through to merely
    /// activating the app and surfacing the dashboard instead.
    private func captureSettingsWindow() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for window in NSApp.windows where self.isStraySettingsScene(window) {
                window.orderOut(nil)
            }
        }
    }

    private func isStraySettingsScene(_ window: NSWindow) -> Bool {
        window !== mainWindow
            && window !== settingsWindow
            && window.identifier?.rawValue == "com_apple_SwiftUI_Settings_window"
    }

    // MARK: - Settings application

    func applyAccessMode(menuBar: Bool) {
        GlobalHotKeys.setEnabled(menuBar)
        if menuBar {
            setupStatusItem()
            mainWindow?.orderOut(nil)
            NSApp.setActivationPolicy(.accessory)
        } else {
            NSApp.setActivationPolicy(.regular)
            removeStatusItem()
            showMainWindow()
        }

        // Keep Settings in front when changing modes from the picker.
        if settingsWindow?.isVisible == true {
            NSApp.activate(ignoringOtherApps: true)
            settingsWindow?.makeKeyAndOrderFront(nil)
        }
    }

    func applyLoginItemSettings(_ enabled: Bool? = nil) {
        let launchAtLogin = enabled ?? self.launchAtLogin
        let service = SMAppService.mainApp
        do {
            if launchAtLogin, service.status != .enabled {
                try service.register()
            } else if !launchAtLogin, service.status == .enabled {
                try service.unregister()
            }
        } catch {
            NSLog("Failed to update login item status: \(error.localizedDescription)")
        }
    }

    func applyAppearanceSettings(_ appearance: AppAppearance? = nil) {
        let target: NSAppearance?
        switch appearance ?? appAppearance {
        case .light:  target = NSAppearance(named: .aqua)
        case .dark:   target = NSAppearance(named: .darkAqua)
        case .system: target = nil
        }

        // AppKit appearance only, never SwiftUI's `preferredColorScheme`: once
        // that has been `.dark`, setting it back to nil leaves the hosting view
        // pinned dark inside a window that has gone light. Each window is told
        // directly, as the dashboard otherwise keeps the old theme.
        NSApp.appearance = target
        for window in NSApp.windows {
            window.appearance = target
        }
    }

    // MARK: - Menu bar item

    private func setupStatusItem() {
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            // A menu assigned to the status item swallows the button action
            // outright, so the menu is popped up by hand on a secondary click.
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        // The button action fires on mouse-up, where neither
        // `NSApp.currentEvent` (nil in some dispatches) nor
        // `NSEvent.pressedMouseButtons` (already released) can say which button
        // was used. The preceding mouse-down can, so record it here. A left
        // mouse-down always clears the flag, so a secondary click elsewhere in
        // the app cannot leak into the next click on the icon.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.lastClickWasSecondary = event.type == .rightMouseDown
                || event.modifierFlags.contains(.control)
            return event
        }

        statusItem = item
        refreshStatusItem()
    }

    private func removeStatusItem() {
        if let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
        }
        statusItem = nil
    }

    /// Repaints the icon and tooltip for the current blocking state. Safe to
    /// call when the menu bar item is switched off.
    func refreshStatusItem() {
        guard let button = statusItem?.button else { return }

        let blocking = blocker.isBlocking
        // Hollow hand while inputs are live, solid once they are locked.
        let symbol = blocking ? "hand.raised.fill" : "hand.raised"
        let description = blocking
            ? "\(Self.appName) — \(blocker.currentMode.title) locked"
            : "\(Self.appName) — inputs active"

        warningReset?.cancel()
        warningReset = nil
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        button.toolTip = blocking
            ? "\(blocker.currentMode.title) locked. Click to unlock, right-click for more."
            : "Click to lock \(defaultBlockingMode.title). Right-click for more."
    }

    @objc private func statusItemClicked() {
        if isSecondaryClick() {
            showStatusMenu()
        } else {
            toggleFromStatusItem()
        }
    }

    /// Right click, two-finger tap and Control-click all open the menu.
    private func isSecondaryClick() -> Bool {
        if let event = NSApp.currentEvent {
            switch event.type {
            case .rightMouseDown, .rightMouseUp:
                return true
            case .leftMouseDown, .leftMouseUp:
                return event.modifierFlags.contains(.control)
            default:
                break
            }
        }
        return lastClickWasSecondary
    }

    private func toggleFromStatusItem() {
        toggleBlocking()
    }

    private func toggleBlocking() {
        guard !blocker.isBlocking else {
            stopBlocking()
            return
        }

        startBlocking(mode: defaultBlockingMode)

        // Nothing was locked, so the icon correctly stays hollow. Report it in
        // the menu bar instead of opening the dashboard — a click on a toggle
        // should never turn into a window.
        if blocker.permissionDenied {
            signalMissingAccessibility()
        }
    }

    /// Flags a failed lock without stealing focus: prompt once per launch (macOS
    /// shows its dialog at most once anyway), then flash the icon so a later
    /// click still visibly reports that nothing happened.
    private func signalMissingAccessibility() {
        if !hasPromptedForAccessibility {
            hasPromptedForAccessibility = true
            AppSetup.shared.promptForAccessibility()
        }

        guard let button = statusItem?.button else { return }

        warningReset?.cancel()
        button.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill",
                               accessibilityDescription: "\(Self.appName) — Accessibility access required")
        button.toolTip = "\(Self.appName) needs Accessibility access before it can lock anything."

        let reset = DispatchWorkItem { [weak self] in self?.refreshStatusItem() }
        warningReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: reset)
    }

    private func showStatusMenu() {
        guard let item = statusItem, let button = item.button else { return }
        // Rebuilt on every open so checkmarks and Stop track the live state.
        item.menu = makeStatusMenu()
        button.performClick(nil)
        item.menu = nil
    }

    private func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(menuItem("Dashboard", #selector(showMainWindow), symbol: "macwindow"))

        // No attachment icon: macOS decorates the standard Settings item with
        // its own gear, and adding one here renders two side by side.
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: "")
        settings.target = self
        settings.keyEquivalent = ","
        settings.keyEquivalentModifierMask = .command
        menu.addItem(settings)

        let more = NSMenuItem(title: "More", action: nil, keyEquivalent: "")
        more.attributedTitle = Self.menuTitle("More", symbol: "ellipsis.circle")
        more.submenu = makeMoreMenu()
        menu.addItem(more)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit \(Self.appName)",
                              action: #selector(NSApplication.terminate(_:)),
                              keyEquivalent: "q")
        quit.attributedTitle = Self.menuTitle("Quit \(Self.appName)", symbol: "power")
        menu.addItem(quit)
        return menu
    }

    private func makeMoreMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(menuItem("About", #selector(showAbout), symbol: "info.circle"))
        menu.addItem(linkItem("Support & Feedback", AppLinks.support, symbol: "envelope"))

        menu.addItem(.separator())

        menu.addItem(menuItem("Tips", #selector(showTips), symbol: "lightbulb"))
        menu.addItem(linkItem("FAQ", AppLinks.faq, symbol: "questionmark.circle"))
        menu.addItem(linkItem("Website", AppLinks.website, symbol: "globe"))

        menu.addItem(.separator())

        menu.addItem(linkItem("Rate App", AppLinks.rateApp, symbol: "star"))
        menu.addItem(menuItem("Share App", #selector(shareApp), symbol: "square.and.arrow.up"))
        menu.addItem(linkItem("More Apps by Me", AppLinks.moreApps, symbol: "square.grid.2x2"))

        return menu
    }

    /// Opens `url`, or shows the item greyed out when it has not been set.
    private func linkItem(_ title: String, _ url: URL?, symbol: String) -> NSMenuItem {
        let item = menuItem(title, #selector(openLink(_:)), symbol: symbol)
        item.representedObject = url
        if url == nil {
            item.isEnabled = false
            item.attributedTitle = Self.menuTitle(title, symbol: symbol, enabled: false)
            item.toolTip = "Set this URL in Utilities/AppLinks.swift"
        }
        return item
    }

    private func menuItem(_ title: String, _ action: Selector, symbol: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.attributedTitle = Self.menuTitle(title, symbol: symbol)
        return item
    }

    /// Icon drawn inside the title as a text attachment.
    ///
    /// Current macOS ignores `NSMenuItem.image` for this app, so the symbol
    /// rides along with the title text instead, which the menu does render.
    /// Disabled items get the dimmed label colour by hand, because an
    /// attributed title opts out of the automatic disabled styling.
    private static func menuTitle(_ title: String,
                                  symbol: String,
                                  enabled: Bool = true) -> NSAttributedString {
        let line = NSMutableAttributedString()

        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            image.size = NSSize(width: 14, height: 14)
            image.isTemplate = true

            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: -3, width: 14, height: 14)
            line.append(NSAttributedString(attachment: attachment))
            line.append(NSAttributedString(string: "  "))
        }

        line.append(NSAttributedString(
            string: title,
            attributes: [.foregroundColor: enabled ? NSColor.labelColor : NSColor.disabledControlTextColor]
        ))
        return line
    }

    // MARK: - Menu actions

    @objc func openSettings() {
        NSApp.activate(ignoringOtherApps: true)

        if settingsWindow == nil {
            let hosting = NSHostingView(rootView: SettingsView())

            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            installCenteredTitle("Settings", in: window)
            window.isReleasedWhenClosed = false
            window.contentView = hosting

            window.setContentSize(hosting.fittingSize)
            window.center()
            settingsWindow = window
        }

        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func openLink(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func showTips() {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = "Tips"
        alert.informativeText = """
        • One click on the menu bar icon locks and unlocks your default mode.         Change that mode in Settings.
        • Right-click or two-finger tap the icon for Dashboard, Settings, More and Quit.
        • The dashboard window stays clickable while inputs are locked, so         Stop is always reachable.

        If the window is hidden, hold the pair for 3 seconds to unlock:
        • Keyboard mode — both Shift keys
        • Trackpad mode — both Option keys
        • Both mode — both Command keys

        Last resort: press Esc, Esc, Return, Return to quit the app.
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @objc private func shareApp() {
        guard let button = statusItem?.button else { return }
        let item: Any = AppLinks.website
            ?? "\(Self.appName) — lock your Mac's keyboard and trackpad so small hands cannot cause chaos."
        let picker = NSSharingServicePicker(items: [item])
        picker.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    @objc private func showAbout() {
        NSApp.orderFrontStandardAboutPanel(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Title bar

    /// Centres the window title and merges the bar into the content.
    ///
    /// The current macOS chrome left-aligns a plain titled window's title beside
    /// the traffic lights and AppKit exposes no alignment control, so the real
    /// title is hidden and a centred label is placed in the title bar instead.
    /// `titlebarSeparatorStyle = .none` alone still leaves the hairline —
    /// making the bar transparent is what actually removes it.
    private func installCenteredTitle(_ title: String, in window: NSWindow) {
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none

        guard let titlebar = window.standardWindowButton(.closeButton)?.superview else { return }

        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        label.textColor = .labelColor
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false

        titlebar.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: titlebar.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: titlebar.centerYAnchor)
        ])
    }

    // MARK: - Windows

    @objc func showMainWindow() {
        if mainWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0,
                                    width: AppTheme.Window.idealWidth,
                                    height: AppTheme.Window.idealHeight),
                // Not `.resizable`: the layout is a fixed-size panel, and the
                // green button zooms by resizing, so locking the size is what
                // actually disables it rather than just greying the button.
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            installCenteredTitle(Self.appName, in: window)

            window.minSize = NSSize(width: AppTheme.Window.minWidth,
                                    height: AppTheme.Window.minHeight)
            window.isReleasedWhenClosed = false
            let hosting = makeLandingHost()
            window.contentView = hosting

            // Zoom and full screen do nothing useful for a fixed-size panel.
            // The button stays visible — hiding a traffic light is worse — but
            // inert.
            window.collectionBehavior.insert(.fullScreenNone)
            window.standardWindowButton(.zoomButton)?.isEnabled = false
            window.delegate = self

            // Autosave first: restoring a saved frame overwrites the size, so
            // the content size has to be forced afterwards or a frame saved at
            // some other size locks the window at it.
            window.setFrameAutosaveName("DashboardWindow2")
            window.setContentSize(NSSize(width: AppTheme.Window.idealWidth,
                                         height: hosting.fittingSize.height))
            if window.frame.origin == .zero { window.center() }
            mainWindow = window
        }

        applyAppearanceSettings()
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
        Task { await releaseNotes.load() }
    }

    /// The dashboard has no spare space to hand out, so the window takes the
    /// content's own height: the min/max constraints make the window follow it
    /// when the content changes, such as the permission warning appearing.
    private func makeLandingHost() -> NSView {
        let hosting = NSHostingView(rootView: LandingView(onAction: { [weak self] mode in
            self?.startBlocking(mode: mode)
        })
        .environment(blocker)
        .environment(releaseNotes))
        hosting.sizingOptions = [.minSize, .maxSize]
        return hosting
    }

    func showOnboarding() {
        let view = OnboardingView(onComplete: { [weak self] in
            guard let self else { return }
            self.applyLoginItemSettings()
            self.applyAppearanceSettings()
            let hosting = self.makeLandingHost()
            self.mainWindow?.contentView = hosting
            self.setMainWindowContentHeight(hosting.fittingSize.height)
            self.applyAccessMode(menuBar: self.showInMenuBar)
        })

        mainWindow?.contentView = NSHostingView(rootView: view)
        setMainWindowContentHeight(AppTheme.Window.onboardingHeight)
    }

    /// Resizes from the bottom edge so the title bar stays put.
    private func setMainWindowContentHeight(_ height: CGFloat) {
        guard let window = mainWindow else { return }

        let content = NSRect(x: 0, y: 0, width: window.contentLayoutRect.width, height: height)
        let target = window.frameRect(forContentRect: content)

        var frame = window.frame
        frame.origin.y += frame.height - target.height
        frame.size.height = target.height
        window.setFrame(frame, display: true)
    }

    // MARK: - NSWindowDelegate

    /// Blocks zoom from every route. Disabling the green button only covers
    /// clicks on it — a double-click on the title bar and Window ▸ Zoom both
    /// still zoom the window otherwise.
    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        false
    }

    // MARK: - Blocking

    func startBlocking(mode: BlockingMode) {
        guard !blocker.isBlocking else { return }
        blocker.startBlocking(mode)
        guard blocker.isBlocking else { return }
        mainWindow?.level = .floating
        refreshStatusItem()
        statusPanel.show(blocker.currentMode, blocked: true)
    }

    func stopBlocking() {
        blocker.stopBlocking()
    }
}
