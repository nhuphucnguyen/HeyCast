import AppKit

/// Application lifecycle: accessory activation, menu bar (hidden but provides
/// ⌘Q/⌘C/⌘V), tray icon, panel wiring, URL scheme and clipboard monitoring.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate?

    private var model: LauncherModel!
    private var panelController: PanelController!
    private var statusItemController = StatusItemController()
    private var settingsController = SettingsWindowController()
    private var clipboardService: ClipboardService!
    private var pendingURLs: [URL] = []

    override init() {
        super.init()
        Self.shared = self
    }

    /// Setup runs here (before Apple events like heycast:// URLs arrive).
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        model = LauncherModel()
        panelController = PanelController(model: model)
        statusItemController.install(model: model)

        NotificationService.shared.setup()
        NotificationService.shared.onOpenMessage = { [weak self] id in
            guard let self else { return }
            if let message = self.model.assistantMessages.first(where: { $0.id == id }) {
                self.model.openAssistantMessage(message)
            }
            self.model.show(to: .assistant)
        }
        model.onAssistantUnread = { [weak self] unread in
            self?.statusItemController.updateBadge(unread: unread)
        }
        statusItemController.updateBadge(unread: model.assistantUnread)

        clipboardService = ClipboardService()
        clipboardService.onCapture = { [weak self] capture in
            self?.model.handleClipboardCapture(capture)
        }
        clipboardService.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMainMenu()
        for url in pendingURLs {
            handleURLScheme(url)
        }
        pendingURLs.removeAll()

        if model.config.showOnStartup {
            model.show()
        }
        NSLog("HeyCast started (v%@)", LauncherModel.appVersion)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        model?.saveRankingNow()
    }

    // MARK: URL scheme

    func application(_ application: NSApplication, open urls: [URL]) {
        NSLog("%@", "HeyCast: open URLs called: \(urls)")
        guard model != nil else {
            pendingURLs.append(contentsOf: urls)
            return
        }
        for url in urls where url.scheme?.lowercased() == "heycast" {
            handleURLScheme(url)
        }
    }

    /// Any local app or web page can open heycast:// URLs, so release builds
    /// only show things: commands that would act (ask an agent, launch an
    /// app) prefill the panel and wait for the user to press Enter.
    private func handleURLScheme(_ url: URL) {
        let host = url.host?.lowercased() ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func param(_ name: String) -> String? {
            params.first(where: { $0.name == name })?.value?.removingPercentEncoding
        }
        NSLog("%@", "HeyCast: URL scheme action '\(host)'")
        switch host {
        case "show":
            if !model.panelIsVisible { model.show() }
        case "toggle":
            model.toggle()
        case "page":
            if let name = param("name") {
                model.show(to: Page(name: name))
            }
        case "settings":
            let tab = SettingsTab(rawValue: param("tab")?.lowercased() ?? "") ?? .general
            let add = param("add") == "1"
            let editIndex = param("edit").flatMap(Int.init)
            settingsController.show(model: model, tab: tab, addAgent: add, editAgentIndex: editIndex)
        case "query":
            if let text = param("text") { prefill(text) }
        case "open":
            if let target = param("target") { prefill(target) }
        case "ask":
            guard let text = param("text"), !text.isEmpty else { break }
            let alias = param("agent") ?? model.config.defaultAgent ?? ""
            let prefix = model.config.assistantPrefix
            prefill(prefix.isEmpty || alias.isEmpty ? text : "\(prefix)\(alias) \(text)")
        case "uninstall":
            // Opens the uninstall page; nothing is trashed until the user confirms.
            if let path = param("path") {
                if !model.panelIsVisible { model.show() }
                model.beginUninstall(appPath: path)
            }
        default:
            #if DEBUG
            handleDebugURL(host)
            #endif
        }
    }

    private func prefill(_ text: String) {
        if !model.panelIsVisible { model.show() }
        model.query = text
    }

    #if DEBUG
    /// UI automation for development builds only.
    private func handleDebugURL(_ host: String) {
        switch host {
        case "screenshot":
            panelController.capturePanel(to: PanelController.debugCaptureDirectory.appendingPathComponent("heycast_panel.png"))
        case "capture":
            panelController.captureAllWindows()
        case "down":
            model.moveSelection(1)
        case "up":
            model.moveSelection(-1)
        case "pin":
            if model.page == .clipboard,
               model.filteredClipboardItems.indices.contains(model.selectedIndex) {
                model.toggleClipboardPin(model.filteredClipboardItems[model.selectedIndex])
            }
        case "preview":
            if model.page == .clipboard {
                model.onShowImageViewer?()
            }
        case "enter":
            model.handleMainSubmit()
        case "paste-image":
            model.pasteClipboardImage()
        case "esc":
            model.escPressed()
        case "quit":
            model.saveRankingNow()
            exit(0)
        default:
            break
        }
    }
    #endif

    // MARK: settings

    func showSettings() {
        settingsController.show(model: model)
    }

    func settingsDidClose() {
        panelController.refreshTheme()
        statusItemController.refresh(model: model)
    }
}

/// Minimal main menu so standard shortcuts (⌘Q, ⌘C, ⌘V, ⌘A, ⌘X) work inside
/// the launcher's text field even though the app is an LSUIElement agent.
@MainActor
func buildMainMenu() -> NSMenu {
    let menu = NSMenu()

    let appItem = NSMenuItem()
    menu.addItem(appItem)
    let appMenu = NSMenu()
    appMenu.addItem(NSMenuItem(title: "About HeyCast", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""))
    appMenu.addItem(.separator())
    appMenu.addItem(NSMenuItem(title: "Quit HeyCast", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    appItem.submenu = appMenu

    let editItem = NSMenuItem()
    menu.addItem(editItem)
    let editMenu = NSMenu(title: "Edit")
    editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
    editMenu.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
    editMenu.addItem(.separator())
    editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
    editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
    editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
    editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
    editItem.submenu = editMenu

    return menu
}

