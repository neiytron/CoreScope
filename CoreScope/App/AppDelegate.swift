import AppKit
import SwiftUI
import Observation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let settings = AppSettings()
    let navigation = AppNavigation()
    let actions = AppActions()
    private(set) var store: MonitorStore!
    private var sampler: Sampler!
    private var menuBar: MenuBarController!
    private var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var settingsTabs: SettingsTabController?
    private var helperPromptShown = false
    private var launched = false
    private var launchedAsLoginItem = false
    private var pendingURLs: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Opened at login: stay quiet (no prompts) until the user opens the window.
        if let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication,
           event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem {
            launchedAsLoginItem = true
        }
        // The bundle starts as a menu bar app (LSUIElement), so a hidden Dock icon never flashes at launch; the
        // regular policy is set here, before the app is first activated, so its menu bar shows normally.
        if !settings.hideFromDock || opensWindowAtLaunch { NSApp.setActivationPolicy(.regular) }
    }

    private var opensWindowAtLaunch: Bool { settings.showMainWindowAtLaunch && !launchedAsLoginItem }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let info = SystemInfoProvider.gather()
        store = MonitorStore(info: info)
        sampler = Sampler(info: info, interval: settings.updateInterval)
        let profiling = ProcessInfo.processInfo.environment["CORESCOPE_PROFILE"] != nil
        sampler.onSnapshot = { [weak self] snapshot in
            guard let self else { return }
            let t0 = CFAbsoluteTimeGetCurrent()
            self.store.apply(snapshot)
            let t1 = CFAbsoluteTimeGetCurrent()
            self.menuBar.update()
            if profiling {
                let t2 = CFAbsoluteTimeGetCurrent()
                print(String(format: "[profile] main: store.apply %.2fms | menuBar.update %.2fms", (t1 - t0) * 1000, (t2 - t1) * 1000))
            }
        }
        sampler.helper.onStateChange = { [weak self] state in
            self?.store.helperState = state
            self?.checkHelperVersion()
        }
        store.onProcessDemandChange = { [weak self] wants in self?.sampler.setWantsProcesses(wants) }
        store.onDetailDemandChange = { [weak self] wants in self?.sampler.setDetailMode(wants) }
        sampler.setPinnedSensors(settings.menuBarItems.compactMap(\.sensorID))

        actions.installHelperHandler = { [weak self] in self?.installHelper() }
        actions.uninstallHelperHandler = { [weak self] in self?.uninstallHelper() }
        actions.openMainWindowHandler = { [weak self] page in self?.showMainWindow(page: page) }
        actions.openSettingsHandler = { [weak self] tab in self?.showSettings(tab: tab) }
        actions.relaunchHandler = { Self.relaunch() }

        buildMainMenu()
        menuBar = MenuBarController(store: store, settings: settings, actions: actions, navigation: navigation)
        sampler.start()
        observeSettings()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            var details = info
            SystemInfoProvider.profilerDetails(into: &details)
            DispatchQueue.main.async { [weak self] in self?.store.info = details }
        }

        // Developer conveniences (launch arguments): -CSOpenSettings YES / -CSShowPopover YES / -CSAppearance dark|light
        let args = UserDefaults(suiteName: UserDefaults.argumentDomain)
        switch args?.string(forKey: "CSAppearance") {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }

        if opensWindowAtLaunch {
            showMainWindow(page: nil)
        }
        if args?.bool(forKey: "CSOpenSettings") == true { showSettings(tab: nil) }
        if args?.bool(forKey: "CSShowPopover") == true {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.menuBar.showPopoverFromFirstItem() }
        }

        launched = true
        if !pendingURLs.isEmpty {
            let urls = pendingURLs
            pendingURLs = []
            DispatchQueue.main.async { [weak self] in self?.application(NSApp, open: urls) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// corescope://page/<overview|cpu|gpu|memory|power|sensors|network|processes|system>
    /// corescope://settings/<general|menubar|train|helper>, corescope://popover, corescope://hide
    func application(_ application: NSApplication, open urls: [URL]) {
        // URL events can arrive before launch has finished; handle them once everything exists.
        guard launched else {
            pendingURLs.append(contentsOf: urls)
            return
        }
        for url in urls where url.scheme == "corescope" {
            let argument = url.pathComponents.dropFirst().first
            switch url.host {
            case "page":
                showMainWindow(page: argument.flatMap { Page(rawValue: $0) })
            case "settings":
                showSettings(tab: argument.flatMap { SettingsTab(rawValue: $0) })
            case "popover":
                menuBar.showPopoverFromFirstItem()
            case "hide":
                mainWindow?.performClose(nil)
            default:
                showMainWindow(page: nil)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow(page: nil) }
        return true
    }

    private func observeSettings() {
        withObservationTracking {
            _ = settings.updateInterval
            _ = settings.hideFromDock
            _ = settings.menuBarItems
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.sampler.setInterval(self.settings.updateInterval)
                self.sampler.setPinnedSensors(self.settings.menuBarItems.compactMap(\.sensorID))
                self.updateDockPolicy()
                self.observeSettings()
            }
        }
    }

    // MARK: Windows

    func showMainWindow(page: Page?) {
        if let page { navigation.page = page }
        if mainWindow == nil {
            let root = MainView()
                .environment(store)
                .environment(settings)
                .environment(actions)
                .environment(navigation)
            let hosting = NSHostingController(rootView: root)
            // Title, subtitle, toolbar items and search are declared in SwiftUI and bridged to the window.
            hosting.sceneBridgingOptions = .all
            let window = NSWindow(contentViewController: hosting)
            window.title = navigation.page.title
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            window.isReleasedWhenClosed = false
            // Wide enough for the fixed page column with its margins; while the sidebar shows, the hosting view adds its
            // width to this minimum itself.
            window.minSize = NSSize(width: Space.detailMinWidth, height: 560)
            window.setContentSize(NSSize(width: 1240, height: 820))
            window.delegate = self
            if !window.setFrameUsingName("CoreScopeMainWindow") { window.center() }
            window.setFrameAutosaveName("CoreScopeMainWindow")
            mainWindow = window
        }
        present(mainWindow)
        // The helper is requested once per launch, in the main window's context.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.promptForHelperIfNeeded() }
    }

    func showSettings(tab: SettingsTab?) {
        if settingsWindow == nil {
            let tabs = SettingsTabController()
            tabs.tabStyle = .toolbar
            for pane in SettingsTab.allCases {
                let view: AnyView
                switch pane {
                case .general: view = AnyView(GeneralSettingsView())
                case .train: view = AnyView(TrainSettingsView())
                case .menubar: view = AnyView(MenuBarSettingsView())
                case .helper: view = AnyView(HelperSettingsView())
                }
                let hosting = NSHostingController(rootView: AnyView(view
                    .environment(store)
                    .environment(settings)
                    .environment(actions)
                    .environment(navigation)))
                hosting.sizingOptions = .preferredContentSize
                hosting.title = pane.title
                let item = NSTabViewItem(viewController: hosting)
                item.label = pane.title
                item.image = NSImage(systemSymbolName: pane.systemImage, accessibilityDescription: pane.title)
                item.identifier = pane.rawValue
                tabs.addTabViewItem(item)
            }
            let window = NSWindow(contentViewController: tabs)
            window.styleMask = [.titled, .closable]
            window.toolbarStyle = .preference
            window.isReleasedWhenClosed = false
            window.delegate = self
            tabs.onSelect = { [weak window] pane in
                window?.title = pane.title
                UserDefaults.standard.set(pane.rawValue, forKey: "settingsTab")
            }
            settingsTabs = tabs
            settingsWindow = window
            let restored = SettingsTab(rawValue: UserDefaults.standard.string(forKey: "settingsTab") ?? "") ?? .general
            tabs.select(tab ?? restored)
            window.center()
        } else if let tab {
            settingsTabs?.select(tab)
        }
        present(settingsWindow)
    }

    /// Brings a window to the front, with the Dock icon it keeps while it is open.
    private func present(_ window: NSWindow?) {
        window?.makeKeyAndOrderFront(nil)
        if !updateDockPolicy(front: window) { NSApp.activate(ignoringOtherApps: true) }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === mainWindow {
            // Release the SwiftUI hierarchy so nothing renders while the window is closed.
            mainWindow = nil
        } else if window === settingsWindow {
            settingsWindow = nil
            settingsTabs = nil
        }
        // Once the window is gone.
        DispatchQueue.main.async { [weak self] in self?.updateDockPolicy() }
    }

    /// Regular app with a Dock icon, or menu bar only (accessory: no Dock icon, no app switcher entry, no menu bar
    /// menus). An app hidden from the Dock is still in it while a window is open, minimized ones included. Returns
    /// whether it became regular, and so brings itself to the front.
    @discardableResult
    private func updateDockPolicy(front: NSWindow? = nil) -> Bool {
        let hidden = settings.hideFromDock && mainWindow == nil && settingsWindow == nil
        let policy: NSApplication.ActivationPolicy = hidden ? .accessory : .regular
        guard NSApp.activationPolicy() != policy else { return false }
        NSApp.setActivationPolicy(policy)
        guard policy == .regular else { return false }
        // An app that becomes regular while already active gets its menu bar only on its next activation: hand the
        // focus to the Dock for a moment and take it back.
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NSApp.activate(ignoringOtherApps: true)
            front?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    /// Opens a new copy of the app once this one has quit (for a language change).
    private static func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.1; done; /usr/bin/open \"$0\"",
                             Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier)]
        try? process.run()
        NSApp.terminate(nil)
    }

    // MARK: Helper

    private func promptForHelperIfNeeded() {
        guard !helperPromptShown, launched else { return }
        if HelperInstaller.isInstalled {
            checkHelperVersion()
            return
        }
        guard !settings.helperPromptSuppressed, let window = mainWindow, window.isVisible, window.attachedSheet == nil else { return }
        helperPromptShown = true
        let alert = NSAlert()
        alert.messageText = String(localized: "권한 헬퍼를 설치할까요?")
        alert.informativeText = String(localized: "CPU 전력과 전체 프로세스 목록에 필요합니다. 관리자 암호가 필요합니다.")
        alert.addButton(withTitle: String(localized: "헬퍼 설치…"))
        alert.addButton(withTitle: String(localized: "나중에"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "다시 묻지 않기")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            if alert.suppressionButton?.state == .on { self.settings.helperPromptSuppressed = true }
            if response == .alertFirstButtonReturn { self.installHelper() }
        }
    }

    private var versionPromptShown = false

    private func checkHelperVersion() {
        guard !versionPromptShown, case .connected(let version, _) = store.helperState,
              version != HelperConstants.helperVersion, let window = mainWindow, window.isVisible, window.attachedSheet == nil else { return }
        versionPromptShown = true
        let alert = NSAlert()
        alert.messageText = String(localized: "권한 헬퍼를 업데이트할까요?")
        alert.informativeText = String(localized: "\(version) → \(HelperConstants.helperVersion). 관리자 암호가 필요합니다.")
        alert.addButton(withTitle: String(localized: "업데이트…"))
        alert.addButton(withTitle: String(localized: "나중에"))
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.installHelper() }
        }
    }

    private func installHelper() {
        guard !actions.helperBusy else { return }
        actions.helperBusy = true
        actions.helperMessage = String(localized: "관리자 암호를 기다리는 중…")
        HelperInstaller.install { [weak self] result in
            guard let self else { return }
            self.actions.helperBusy = false
            switch result {
            case .success:
                self.actions.helperMessage = String(localized: "권한 헬퍼를 설치했습니다.")
                self.sampler.helper.reconnect()
            case .failure(.cancelled):
                self.actions.helperMessage = nil
            case .failure(let error):
                self.actions.helperMessage = error.localizedDescription
                let alert = NSAlert()
                alert.messageText = String(localized: "권한 헬퍼를 설치하지 못했습니다")
                alert.informativeText = error.localizedDescription
                if let window = NSApp.keyWindow ?? self.mainWindow {
                    alert.beginSheetModal(for: window)
                } else {
                    alert.runModal()
                }
            }
        }
    }

    private func uninstallHelper() {
        guard !actions.helperBusy else { return }
        actions.helperBusy = true
        HelperInstaller.uninstall { [weak self] result in
            guard let self else { return }
            self.actions.helperBusy = false
            switch result {
            case .success:
                self.actions.helperMessage = String(localized: "권한 헬퍼를 제거했습니다.")
                self.sampler.helper.reconnect()
            case .failure(.cancelled):
                self.actions.helperMessage = nil
            case .failure(let error):
                self.actions.helperMessage = error.localizedDescription
            }
        }
    }

    // MARK: Menu actions

    @objc private func showAbout() {
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "CoreScope", .credits: NSAttributedString(string: "")])
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func openSettingsAction() { showSettings(tab: nil) }
    @objc private func openMenuBarSettingsAction() { showSettings(tab: .menubar) }
    @objc private func openHelperSettingsAction() { showSettings(tab: .helper) }
    @objc private func openMainWindowAction() { showMainWindow(page: nil) }

    @objc private func goToPage(_ sender: NSMenuItem) {
        guard let page = Page.allCases.first(where: { $0.rawValue == sender.representedObject as? String }) else { return }
        showMainWindow(page: page)
    }

    @objc private func setTimeRange(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? Double else { return }
        settings.chartWindow = seconds
    }

    /// 보기 › 최소·최대 초기화: restarts every sensor's min/max/average and the clock distributions.
    @objc private func resetStatsAction() { store.resetStats() }

    /// Edit › 찾기: focus the toolbar search field of the main window (Sensors, Processes).
    @objc private func focusSearch(_ sender: Any?) {
        guard let window = NSApp.keyWindow ?? mainWindow,
              let search = window.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first else {
            NSSound.beep()
            return
        }
        search.beginSearchInteraction()
    }

    private func buildMainMenu() {
        let main = NSMenu()

        let appMenu = NSMenu(title: "CoreScope")
        appMenu.addItem(withTitle: String(localized: "CoreScope에 관하여"), action: #selector(showAbout), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "설정…"), action: #selector(openSettingsAction), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: String(localized: "메뉴 막대 사용자화…"), action: #selector(openMenuBarSettingsAction), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "CoreScope 가리기"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: String(localized: "기타 가리기"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: String(localized: "모두 보기"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "CoreScope 종료"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu: appMenu)

        let fileMenu = NSMenu(title: String(localized: "파일"))
        fileMenu.addItem(withTitle: String(localized: "닫기"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(submenu: fileMenu)

        let editMenu = NSMenu(title: String(localized: "편집"))
        editMenu.addItem(withTitle: String(localized: "실행 취소"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: String(localized: "실행 복귀"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: String(localized: "오려두기"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: String(localized: "복사하기"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: String(localized: "붙여넣기"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: String(localized: "전체 선택"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: String(localized: "찾기"), action: #selector(focusSearch(_:)), keyEquivalent: "f").target = self
        main.addItem(submenu: editMenu)

        let viewMenu = NSMenu(title: String(localized: "보기"))
        for (index, page) in Page.allCases.enumerated() {
            let item = viewMenu.addItem(withTitle: page.title, action: #selector(goToPage(_:)), keyEquivalent: "\(index + 1)")
            item.target = self
            item.representedObject = page.rawValue
        }
        viewMenu.addItem(.separator())
        let rangeMenu = NSMenu(title: String(localized: "그래프 기간"))
        for (index, range) in TimeRange.allCases.enumerated() {
            let item = rangeMenu.addItem(withTitle: range.title, action: #selector(setTimeRange(_:)), keyEquivalent: "\(index + 1)")
            item.keyEquivalentModifierMask = [.command, .option]
            item.target = self
            item.representedObject = range.rawValue
        }
        let rangeItem = viewMenu.addItem(withTitle: String(localized: "그래프 기간"), action: nil, keyEquivalent: "")
        rangeItem.submenu = rangeMenu
        let reset = viewMenu.addItem(withTitle: String(localized: "최소·최대 초기화"), action: #selector(resetStatsAction), keyEquivalent: "r")
        reset.keyEquivalentModifierMask = [.command, .option]
        reset.target = self
        viewMenu.addItem(.separator())
        let sidebar = viewMenu.addItem(withTitle: String(localized: "사이드바 가리기"), action: #selector(NSSplitViewController.toggleSidebar(_:)), keyEquivalent: "s")
        sidebar.keyEquivalentModifierMask = [.command, .control]
        main.addItem(submenu: viewMenu)

        let windowMenu = NSMenu(title: String(localized: "윈도우"))
        windowMenu.addItem(withTitle: String(localized: "최소화"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: String(localized: "확대/축소"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "CoreScope", action: #selector(openMainWindowAction), keyEquivalent: "0").target = self
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: String(localized: "모두 앞으로 가져오기"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        main.addItem(submenu: windowMenu)
        NSApp.windowsMenu = windowMenu

        let helpMenu = NSMenu(title: String(localized: "도움말"))
        helpMenu.addItem(withTitle: String(localized: "권한 헬퍼 설정…"), action: #selector(openHelperSettingsAction), keyEquivalent: "").target = self
        main.addItem(submenu: helpMenu)
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = main
    }
}

private extension NSMenu {
    func addItem(submenu: NSMenu) {
        let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        addItem(item)
    }
}

/// Settings window controller with toolbar-style panes that remembers the selection.
final class SettingsTabController: NSTabViewController {
    var onSelect: ((SettingsTab) -> Void)?

    func select(_ tab: SettingsTab) {
        if let index = tabViewItems.firstIndex(where: { ($0.identifier as? String) == tab.rawValue }) {
            selectedTabViewItemIndex = index
            onSelect?(tab)
        }
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let id = tabViewItem?.identifier as? String, let tab = SettingsTab(rawValue: id) {
            onSelect?(tab)
        }
    }
}
