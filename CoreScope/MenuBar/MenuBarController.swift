import AppKit
import SwiftUI
import Observation

/// Owns the NSStatusItems (one combined item or one per metric) and the summary popover.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate, NSPopoverDelegate {
    private let store: MonitorStore
    private let settings: AppSettings
    private let actions: AppActions
    private let navigation: AppNavigation
    private let renderer = MenuBarRenderer()
    private var statusItems: [NSStatusItem] = []
    private var itemConfigs: [[MenuBarItemConfig]] = []
    private var visibilityObservations: [NSKeyValueObservation] = []
    private var signature = ""
    private var popover: NSPopover?
    private var popoverMonitors: [Any] = []
    private var popoverActivationObserver: NSObjectProtocol?
    /// When the popover last closed (system uptime, like event timestamps).
    private var popoverClosedAt: TimeInterval = 0
    private var train: TrainItem?

    init(store: MonitorStore, settings: AppSettings, actions: AppActions, navigation: AppNavigation) {
        self.store = store
        self.settings = settings
        self.actions = actions
        self.navigation = navigation
        super.init()
        observeSettings()
        rebuildIfNeeded(force: true)
    }

    private func observeSettings() {
        withObservationTracking {
            _ = settings.menuBarItems
            _ = settings.menuBarMode
            _ = settings.menuBarFontSize
            _ = settings.menuBarSpacing
            _ = settings.temperatureUnit
            _ = settings.train
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.updateTrain()
                self.rebuildIfNeeded(force: false)
                self.update()
                self.observeSettings()
            }
        }
    }

    private func rebuildIfNeeded(force: Bool) {
        let enabled = settings.menuBarItems.filter(\.isEnabled)
        // The train matters here only for the fallback icon, so it rebuilds nothing while metric items are shown.
        let newSignature = settings.menuBarMode.rawValue + "|" + enabled.map(\.id.uuidString).joined(separator: ",")
            + (enabled.isEmpty && settings.train.isEnabled ? "|train" : "")
        guard force || newSignature != signature else { return }
        signature = newSignature
        visibilityObservations.removeAll()
        for item in statusItems { NSStatusBar.system.removeStatusItem(item) }
        statusItems = []
        itemConfigs = []

        let groups: [[MenuBarItemConfig]]
        if enabled.isEmpty {
            // A fallback icon keeps the app reachable, unless the train is in the menu bar.
            groups = settings.train.isEnabled ? [] : [[]]
        } else if settings.menuBarMode == .combined {
            groups = [enabled]
        } else {
            groups = enabled.map { [$0] }
        }
        for (index, group) in groups.enumerated() {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = settings.menuBarMode == .combined || group.isEmpty ? "CoreScopeCombined" : "CoreScopeItem\(group[0].id.uuidString)"
            // People decide what stays in their menu bar (⌘-drag out); the fallback icon must remain.
            item.behavior = group.isEmpty ? [] : .removalAllowed
            item.isVisible = true
            if let button = item.button {
                button.target = self
                button.action = #selector(statusItemClicked(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseDown])
                button.tag = index
                button.imagePosition = .imageOnly
                button.toolTip = "CoreScope"
            }
            if !group.isEmpty {
                let ids = Set(group.map(\.id))
                visibilityObservations.append(item.observe(\.isVisible, options: [.new]) { [weak self] _, change in
                    guard change.newValue == false else { return }
                    DispatchQueue.main.async { self?.disable(ids) }
                })
            }
            statusItems.append(item)
            itemConfigs.append(group)
        }
        update()
    }

    private func disable(_ ids: Set<UUID>) {
        for i in settings.menuBarItems.indices where ids.contains(settings.menuBarItems[i].id) {
            settings.menuBarItems[i].isEnabled = false
        }
    }

    /// Adds or removes the train item; `update()` refreshes it.
    private func updateTrain() {
        if settings.train.isEnabled {
            if train == nil {
                train = TrainItem(settings: settings, store: store, target: self, action: #selector(statusItemClicked(_:)))
            }
        } else if let train {
            train.remove()
            self.train = nil
        }
    }

    /// Re-renders every status item (called each sampling tick).
    func update() {
        if settings.train.isEnabled, train == nil { updateTrain() }
        train?.sample()
        renderer.fontSize = settings.menuBarFontSize.valuePoints
        renderer.spacing = CGFloat(settings.menuBarSpacing)
        for (index, item) in statusItems.enumerated() {
            guard let button = item.button else { continue }
            let configs = itemConfigs[index]
            if configs.isEmpty {
                let image = NSImage(systemSymbolName: "gauge.with.dots.needle.67percent", accessibilityDescription: "CoreScope")
                image?.isTemplate = true
                button.image = image
                continue
            }
            let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]) == .darkAqua
                || button.effectiveAppearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]) == .vibrantDark
            let entries = configs.map { ($0, MenuBarDataSource.data(for: $0, store: store)) }
            button.image = renderer.image(for: entries, dark: dark)
            button.setAccessibilityLabel(entries.map { "\($0.0.metric.title) \($0.1.text)" }.joined(separator: ", "))
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true {
            showContextMenu(for: sender)
            return
        }
        switch settings.menuBarClickAction {
        case .popover: togglePopover(from: sender)
        case .mainWindow: actions.openMainWindow(nil)
        }
    }

    private func showContextMenu(for button: NSStatusBarButton) {
        let isTrain = train?.statusItem.button === button
        guard let item = isTrain ? train?.statusItem : (statusItems.indices.contains(button.tag) ? statusItems[button.tag] : nil)
        else { return }
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: String(localized: "CoreScope 열기"), action: #selector(openMain), keyEquivalent: "").target = self
        if isTrain {
            menu.addItem(withTitle: String(localized: "열차 설정…"), action: #selector(openTrainSettings), keyEquivalent: "").target = self
        } else {
            menu.addItem(withTitle: String(localized: "메뉴 막대 사용자화…"), action: #selector(openMenuBarSettings), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "CoreScope 종료"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        // Native presentation: assign the menu, let the button open it, then detach so left-click keeps the popover.
        item.menu = menu
        button.performClick(nil)
    }

    nonisolated func menuDidClose(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            for item in statusItems where item.menu === menu { item.menu = nil }
            if train?.statusItem.menu === menu { train?.statusItem.menu = nil }
        }
    }

    @objc private func openMain() { actions.openMainWindow(nil) }
    @objc private func openMenuBarSettings() { actions.openSettings(.menubar) }
    @objc private func openTrainSettings() { actions.openSettings(.train) }

    func showPopoverFromFirstItem() {
        if let button = statusItems.first?.button ?? train?.statusItem.button { togglePopover(from: button) }
    }

    func togglePopover(from button: NSStatusBarButton) {
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        // The press of this very click on the item already closed it; the release must not open it again.
        guard ProcessInfo.processInfo.systemUptime - popoverClosedAt > 0.3 else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = true
        let root = PopoverView()
            .environment(store)
            .environment(settings)
            .environment(actions)
            .environment(navigation)
        let hosting = NSHostingController(rootView: root)
        // Size the popover before showing it; letting SwiftUI resize it afterwards makes it grow upwards off-screen.
        hosting.sizingOptions = []
        popover.contentViewController = hosting
        popover.contentSize = hosting.sizeThatFits(in: NSSize(width: 340, height: 4000))
        self.popover = popover
        actions.closePopoverHandler = { [weak popover] in popover?.performClose(nil) }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        watchOutsideClicks(of: popover)
    }

    /// A transient popover closes by itself only while its app is active, and an app opened from the menu bar is not
    /// always allowed to become active. So any press outside it, or a switch to another app, closes it here.
    private func watchOutsideClicks(of popover: NSPopover) {
        stopWatchingClicks()
        let presses: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let others = NSEvent.addGlobalMonitorForEvents(matching: presses, handler: { [weak popover] _ in
            popover?.performClose(nil)
        }) {
            popoverMonitors.append(others)
        }
        if let own = NSEvent.addLocalMonitorForEvents(matching: presses, handler: { [weak popover] event in
            if let popover, event.window !== popover.contentViewController?.view.window { popover.performClose(nil) }
            return event
        }) {
            popoverMonitors.append(own)
        }
        popoverActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak popover] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated { popover?.performClose(nil) }
        }
    }

    private func stopWatchingClicks() {
        popoverMonitors.forEach(NSEvent.removeMonitor)
        popoverMonitors = []
        if let popoverActivationObserver { NSWorkspace.shared.notificationCenter.removeObserver(popoverActivationObserver) }
        popoverActivationObserver = nil
    }

    func popoverWillClose(_ notification: Notification) {
        guard notification.object as? NSPopover === popover else { return }
        popoverClosedAt = ProcessInfo.processInfo.systemUptime
        stopWatchingClicks()
    }
}
