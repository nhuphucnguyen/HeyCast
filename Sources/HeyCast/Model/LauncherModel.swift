import AppKit
import Combine
import UniformTypeIdentifiers

/// Central launcher state machine. Owns the query/results/pages and dispatches
/// result actions to the native services. All state lives on the main actor.
@MainActor
final class LauncherModel: ObservableObject {
    // MARK: published UI state
    @Published var query = "" {
        didSet { queryChanged() }
    }
    @Published private(set) var results: [ResultItem] = []
    @Published var selectedIndex = 0
    @Published private(set) var page: Page = .main
    @Published private(set) var mode = "default"
    @Published private(set) var theme: Theme
    @Published private(set) var clipboardItems: [ClipboardEntry] = []
    @Published private(set) var assistantMessages: [AssistantMessage] = []
    @Published private(set) var assistantUnread = 0
    @Published private var assistantImages: [Int64: NSImage] = [:]
    private var assistantImageLoads: Set<Int64> = []
    @Published var selectedAssistantID: Int64? = nil
    /// Draft follow-up typed in the Assistant page's reply box.
    @Published var assistantReply = ""
    /// True while that reply box has keyboard focus: the panel's key monitor
    /// then leaves typing keys to it and Enter sends the reply.
    var assistantReplyFocused = false
    @Published var clipboardPreviewIndex: Int? = nil
    @Published private(set) var clipboardPreviewPoppedOut = false
    /// True for the split second while hover moves the clipboard selection —
    /// see hoverSelectClipboardRow(_:).
    @Published var clipboardSelectionFromHover = false
    private var clipboardPopOutTask: Task<Void, Never>?
    /// Pending hover selection — see hoverSelectClipboardRow(_:).
    private var clipboardHoverTask: Task<Void, Never>?
    private var clipboardHoverIndex: Int?
    /// Image pasted with ⌘V that rides along with the next agent question.
    @Published var pendingImage: Data? = nil
    @Published private(set) var showFavoriteHint = false
    /// Human-readable problem with the configured hotkeys (invalid syntax or
    /// a registration conflict); nil when everything registered fine.
    @Published private(set) var hotkeyIssue: String? = nil
    @Published var actionPanelOpen = false
    @Published var actionPanelIndex = 0
    @Published var actionPanelSubmenu: ItemAction?
    @Published var actionPanelSource: ActionPanelSource = .item

    // MARK: config & stores
    var config: Config {
        didSet {
            if config.theme.mode != oldValue.theme.mode { applyAppearance() }
            theme = Theme.resolve(config: config, systemDark: systemDark)
            // Only hotkey settings touch the global registrations — changing
            // e.g. window position must not re-register anything.
            if config.toggleHotkey != oldValue.toggleHotkey
                || config.clipboardHotkey != oldValue.clipboardHotkey
                || config.screenshotHotkey != oldValue.screenshotHotkey
                || config.clipboardHistoryEnabled != oldValue.clipboardHistoryEnabled
                || config.shells != oldValue.shells {
                applyHotkeys()
            }
        }
    }
    var ranking: UsageStore {
        didSet { scheduleRankingSave() }
    }
    /// Suggestion order from the previous time the empty page was built —
    /// kept items get a small bonus so the list doesn't reshuffle over
    /// near-ties (stable beats clever for muscle memory).
    private var lastSuggestionKeys: [String] = []
    /// Suggestions are computed once per panel show, not on every refresh.
    private var sessionSuggestions: [ResultItem]?

    // MARK: services
    let appIndex = AppIndex()
    let clipboardStore = ClipboardStore()
    let assistantService = AssistantService()
    let calendarService = CalendarService()
    let extensions = ExtensionRegistry()

    // MARK: window/session state (wired by PanelController/AppDelegate)
    var frontmostApp: NSRunningApplication?
    var savedInputSource: String?
    var onShowPanel: (() -> Void)?
    var onHidePanel: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onLayoutChanged: (() -> Void)?
    var onAssistantUnread: ((Int) -> Void)?
    var onShowImageViewer: (() -> Void)?
    private var shellHotkeys: [Shortcut: ShellCommandConfig] = [:]
    /// Last shortcut that parsed *and* registered for each config hotkey —
    /// an invalid config value falls back to these instead of leaving the
    /// launcher unreachable.
    private var lastGoodToggle: Shortcut?
    private var lastGoodClipboard: Shortcut?
    private var lastGoodScreenshot: Shortcut?
    private let configWatcher = ConfigWatcher()
    private var rankingSaveTask: Task<Void, Never>?

    static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"

    init() {
        config = Config.load()
        ranking = UsageStore.load()
        NSApp.appearance = config.theme.mode.appearance
        systemDark = Self.appIsDark
        theme = Theme.resolve(config: config, systemDark: systemDark)

        observeSystemAppearance()

        clipboardStore.load(limit: config.clipboardHistorySize) { [weak self] entries in
            self?.clipboardItems = entries
        }
        assistantService.onUpdated = { [weak self] in self?.assistantUpdated() }
        assistantService.onPartial = { [weak self] id, text in self?.applyAssistantPartial(id: id, text: text) }
        assistantUpdated()

        appIndex.load(blacklist: config.blacklist) { [weak self] in
            guard let self, self.page == .main else { return }
            self.refreshResults()
        }
        // Calendar access is NOT requested here — the system prompt only
        // appears when the user actually opens the Events page (see
        // emptyQueryResults).
        applyHotkeys()
        if config.mainPage == .events {
            refreshResults()
        }
        // config.json is documented as hand-editable — apply external edits
        // live. The equality check inside reloadConfig skips our own saves.
        configWatcher.start { [weak self] in
            self?.reloadConfig()
        }
    }

    // MARK: - window control

    @Published private(set) var panelIsVisible = false
    /// Assistant page pin: keep the panel on screen when focus moves to
    /// another app, so a streaming response can be watched while working
    /// elsewhere. Cleared whenever the panel hides.
    @Published var assistantPinned = false

    func toggle() {
        if panelIsVisible { hide() } else { show() }
    }

    func show(to targetPage: Page = .main) {
        frontmostApp = NSWorkspace.shared.frontmostApplication
        sessionSuggestions = nil
        if config.restoreInputSourceOnClose {
            savedInputSource = InputSourceService.currentSourceID()
        }
        if let source = config.inputSourceOnOpen {
            _ = InputSourceService.select(sourceID: source)
        }
        setPage(targetPage)
        query = ""
        selectedIndex = 0
        clipboardPreviewIndex = nil
        cancelClipboardHover()
        clipboardPopOutTask?.cancel()
        setClipboardPopOut(false)
        refreshResults()
        updateClipboardPopOut()
        // Pick up apps installed/removed since the last scan. Runs off the
        // main thread; results refresh only if the list changed.
        appIndex.load(blacklist: config.blacklist) { [weak self] in
            guard let self, self.page == .main else { return }
            self.refreshResults()
        }
        panelIsVisible = true
        onShowPanel?()
    }

    func hide() {
        panelIsVisible = false
        assistantPinned = false
        closeActionPanel()
        extensionPage?.didDisappear()
        cancelClipboardHover()
        clipboardPopOutTask?.cancel()
        setClipboardPopOut(false)
        if config.restoreInputSourceOnClose, let saved = savedInputSource {
            _ = InputSourceService.select(sourceID: saved)
            savedInputSource = nil
        }
        if config.clearOnHide && !query.isEmpty {
            query = ""
            refreshResults()
        }
        onHidePanel?()
    }

    // MARK: - pages

    var extensionPage: ExtensionPage? {
        guard case let .extension(id) = page else { return nil }
        return extensions.page(id)
    }

    var searchPlaceholder: String {
        switch page {
        case .uninstall: return "Filter files and folders…"
        case .extension: return extensionPage?.searchPlaceholder ?? config.placeholder
        default: return config.placeholder
        }
    }

    func switchPage(_ target: Page) {
        closeActionPanel()
        setPage(target)
        query = ""
        selectedIndex = 0
        clipboardPreviewIndex = nil
        refreshResults()
        updateClipboardPopOut()
        onLayoutChanged?()
    }

    private func setPage(_ target: Page) {
        extensionPage?.didDisappear()
        page = target
        extensionPage?.didAppear(ctx: self)
    }

    /// Esc dismisses the launcher entirely, from any page and regardless of
    /// query text. The clipboard/emoji/files pages are transient modes, not
    /// levels of a hierarchy — there is no "back" to go to; their hotkeys or
    /// the next toggle bring the launcher back (on the main page).
    func escPressed() {
        if actionPanelSubmenu != nil {
            closeActionPanelSubmenu()
            return
        }
        if actionPanelOpen {
            closeActionPanel()
            return
        }
        if page == .uninstall, uninstallConfirming {
            uninstallConfirming = false
            return
        }
        hide()
    }

    // MARK: - selection

    var maxSelection: Int {
        switch page {
        case .extension: return extensionPage?.content.items.count ?? 0
        case .clipboard: return filteredClipboardItems.count
        case .assistant: return assistantMessages.count
        case .main: return results.count
        case .uninstall: return filteredUninstallItems.count
        }
    }

    func moveSelectionVertically(_ delta: Int) {
        guard let content = extensionPage?.content, !content.items.isEmpty else {
            moveSelection(delta)
            return
        }
        selectedIndex = content.index(movingVerticallyFrom: selectedIndex, by: delta)
    }

    func moveSelection(_ delta: Int) {
        cancelClipboardHover()
        clipboardSelectionFromHover = false
        let count = maxSelection
        guard count > 0 else { return }
        var next = selectedIndex + delta
        if next < 0 { next = count - 1 }
        if next >= count { next = 0 }
        selectedIndex = next
        if page == .clipboard {
            clipboardPreviewIndex = filteredClipboardItems.indices.contains(selectedIndex) ? selectedIndex : nil
        }
        updateClipboardPopOut()
    }

    /// Mouse hover over a clipboard row moves the selection so the preview
    /// follows the pointer. Marks the change hover-originated: the list then
    /// skips scroll-to-selection, because a stationary cursor must not push
    /// the list around (centering an item scrolls other rows under the
    /// cursor, which would re-trigger hover and loop).
    ///
    /// Delayed until the pointer rests on the row, so sweeping across the
    /// list toward a far row doesn't load a preview for every row passed.
    func hoverSelectClipboardRow(_ index: Int) {
        clipboardHoverTask?.cancel()
        clipboardHoverIndex = index
        clipboardHoverTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, let self else { return }
            self.clipboardHoverIndex = nil
            guard self.filteredClipboardItems.indices.contains(index), index != self.selectedIndex else { return }
            self.clipboardSelectionFromHover = true
            self.selectedIndex = index
            self.clipboardPreviewIndex = index
            self.updateClipboardPopOut()
        }
    }

    /// Pointer left a row: drop its pending hover selection (if a newer row
    /// hasn't already replaced it).
    func hoverExitClipboardRow(_ index: Int) {
        guard clipboardHoverIndex == index else { return }
        cancelClipboardHover()
    }

    private func cancelClipboardHover() {
        clipboardHoverTask?.cancel()
        clipboardHoverTask = nil
        clipboardHoverIndex = nil
    }

    /// The entry the preview pane (and the full-size image viewer) shows.
    var selectedClipboardEntry: ClipboardEntry? {
        filteredClipboardItems.indices.contains(selectedIndex)
            ? filteredClipboardItems[selectedIndex]
            : nil
    }

    /// Maccy's slideout, adapted: when the clipboard selection rests on an
    /// image, the panel widens so the preview pane becomes a large image
    /// surface; moving to a text/URL entry slides it back. Debounced, so
    /// sweeping the pointer across mixed rows doesn't thrash the window.
    private func updateClipboardPopOut() {
        guard config.clipboardImagePreviewPopOut, page == .clipboard,
              selectedClipboardEntry?.kind == .image else {
            clipboardPopOutTask?.cancel()
            setClipboardPopOut(false)
            return
        }
        clipboardPopOutTask?.cancel()
        clipboardPopOutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            self?.setClipboardPopOut(true)
        }
    }

    private func setClipboardPopOut(_ popped: Bool) {
        guard clipboardPreviewPoppedOut != popped else { return }
        clipboardPreviewPoppedOut = popped
        onLayoutChanged?()
    }

    func openFocused() {
        switch page {
        case .main:
            guard results.indices.contains(selectedIndex) else { return }
            openResult(results[selectedIndex])
        case .clipboard:
            guard filteredClipboardItems.indices.contains(selectedIndex) else { return }
            copyClipboardEntry(filteredClipboardItems[selectedIndex])
        case .extension:
            if let item = selectedItem { openResult(item) }
        case .assistant:
            // With a query: ask the default agent. Without: read the
            // highlighted inbox entry (marks it viewed).
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                sendToDefaultAgent(text)
            } else if assistantMessages.indices.contains(selectedIndex) {
                openAssistantMessage(assistantMessages[selectedIndex])
            }
        case .uninstall:
            if uninstallConfirming {
                confirmUninstall()
            } else {
                toggleUninstallItem(at: selectedIndex)
            }
        }
    }

    // MARK: - query pipeline

    private func queryChanged() {
        closeActionPanel()
        switch page {
        case .main:
            refreshResults()
            HapticsService.tick(enabled: config.hapticFeedback)
        case .extension:
            extensionPage?.queryChanged(query, ctx: self)
            selectedIndex = 0
        case .clipboard:
            selectedIndex = 0
            clipboardPreviewIndex = nil
            cancelClipboardHover()
            clipboardSelectionFromHover = false
            updateClipboardPopOut()
        case .assistant, .uninstall:
            selectedIndex = 0
        }
        onLayoutChanged?()
    }

    // MARK: main page result assembly

    func refreshResults() {
        guard page == .main else { return }
        if query.isEmpty {
            results = emptyQueryResults()
        } else {
            results = searchResults(for: query)
            // "@alias question" gets a first-class row so the destination is
            // visible as soon as the alias is typed (before the question).
            if let request = agentRequest(in: query) {
                let actionable = !request.text.isEmpty
                results.insert(ResultItem(
                    id: "ask-agent",
                    title: actionable
                        ? "Ask \(request.agent.name): \(request.text)"
                        : "Ask \(request.agent.name) — type your question",
                    subtitle: "Assistant — the response arrives in your inbox",
                    icon: .symbol("sparkles"),
                    searchName: nil,
                    action: actionable
                        ? .askAgent(alias: request.agent.alias, text: request.text)
                        : .display),
                    at: 0)
            }
        }
        if !results.indices.contains(selectedIndex) { selectedIndex = 0 }
        onLayoutChanged?()
    }

    /// Tab on a highlighted trigger suggestion ("/to" → "/todo ", "/her" →
    /// "/hermes "): fills the search bar with the full trigger (trailing
    /// space included) so the content can be typed right away. Returns true
    /// when the key was consumed.
    @discardableResult
    func completeWithTab() -> Bool {
        guard page == .main, !actionPanelOpen,
              let text = selectedItem?.completionText else { return false }
        query = text
        return true
    }

    private func emptyQueryResults() -> [ResultItem] {
        switch config.mainPage {
        case .favourites:
            let favs = appIndex.apps.filter { ranking.isFavorite($0.searchName) }
                .sorted { $0.name < $1.name }
                .map { self.result(for: $0) }
            return favs.isEmpty ? builtinResults().filter { $0.action != .display } : favs + builtinResults()
        case .suggested:
            if let cached = sessionSuggestions { return cached }
            let rows = suggestedResults()
            // Wait for the app index before freezing the list for this show.
            if !appIndex.apps.isEmpty { sessionSuggestions = rows }
            return rows
        case .events:
            // The calendar permission prompt fires here — the first time the
            // user actually engages the Events page — and the list refreshes
            // once they grant access.
            calendarService.requestAccess { [weak self] in
                self?.refreshResults()
            }
            let events = calendarService.upcomingEvents(withinMinutes: config.eventDurationMinutes)
            return events.map { event in
                ResultItem(id: "event-\(event.id)",
                           title: event.title,
                           subtitle: event.subtitle,
                           icon: .symbol("calendar"),
                           action: .openEvent(event.id))
            }
        case .blank:
            return builtinResults()
        }
    }

    private func shellResult(_ shell: ShellCommandConfig) -> ResultItem {
        ResultItem(id: "shell-\(shell.alias)",
                   title: shell.alias,
                   subtitle: "Shell Command",
                   icon: .symbol("terminal"),
                   searchName: "shell:\(shell.alias)",
                   action: .runShell(shell.command))
    }

    private func modeResult(_ name: String, _ command: String) -> ResultItem {
        ResultItem(id: "mode-\(name)",
                   title: "\(name.capitalized) Mode",
                   subtitle: "Switch Modes",
                   icon: .symbol("switch.2"),
                   searchName: "mode:\(name)",
                   action: .runShell(command))
    }

    static let suggestionLimit = 8

    /// The empty page: favourites pinned first (in a fixed order), then what
    /// is used most lately, tilted towards what is usually opened at this
    /// hour. The app the launcher was summoned from is left out — it's
    /// already open. With nothing learned yet it shows the built-in commands.
    private func suggestedResults() -> [ResultItem] {
        var byKey: [String: ResultItem] = [:]
        for app in appIndex.apps { byKey[app.searchName] = result(for: app) }
        for shell in config.shells { let r = shellResult(shell); byKey[r.searchName!] = r }
        for (name, command) in config.modes { let r = modeResult(name, command); byKey[r.searchName!] = r }
        for builtin in builtinResults() {
            if let key = builtin.searchName { byKey[key] = byKey[key] ?? builtin }
        }

        let frontmostKey = frontmostApp?.bundleURL.flatMap { url in
            appIndex.apps.first { $0.path == url.path }?.searchName
        }
        let favourites = ranking.favorites.sorted()
            .filter { $0 != frontmostKey }
            .compactMap { byKey[$0] }

        let now = Date.now
        let previous = Set(lastSuggestionKeys)
        var candidates: [(key: String, score: Double)] = []
        for key in ranking.items.keys
        where !ranking.isFavorite(key) && key != frontmostKey && byKey[key] != nil {
            let stickiness: Double = previous.contains(key) ? 1.15 : 1
            candidates.append((key, ranking.suggestionScore(key, now: now) * stickiness))
        }
        candidates.sort { $0.score != $1.score ? $0.score > $1.score : $0.key < $1.key }
        let learned = candidates.prefix(max(0, Self.suggestionLimit - favourites.count)).map(\.key)
        lastSuggestionKeys = learned

        let rows = favourites + learned.compactMap { byKey[$0] }
        return rows.isEmpty ? builtinResults() : rows
    }

    private func result(for entry: AppIndex.Entry) -> ResultItem {
        ResultItem(id: "app-\(entry.path)",
                   title: entry.name,
                   subtitle: "Application",
                   icon: .app(entry.icon),
                   favorite: ranking.isFavorite(entry.searchName),
                   searchName: entry.searchName,
                   actions: Self.appActions(url: URL(fileURLWithPath: entry.path),
                                            searchName: entry.searchName,
                                            favorite: ranking.isFavorite(entry.searchName),
                                            learned: ranking.hasUsage(entry.searchName)))
    }

    private func searchResults(for rawQuery: String) -> [ResultItem] {
        var query = rawQuery
        if let expanded = config.aliases[query.lowercased()] {
            query = expanded
        }

        // Easter eggs: exact matches short-circuit everything else.
        if let egg = easterEggResult(for: query.lowercased()) {
            return [egg]
        }

        let claimed = extensions.results(for: rawQuery, phase: .claim, ctx: self)
        if !claimed.isEmpty { return claimed }

        // Partial trigger ("/", "/todo", "/gl"…): list the special triggers it
        // could complete to. Once a trigger is complete enough for its owner
        // (claim, agent request) that owner takes over instead.
        let suggestions = triggerSuggestions(for: rawQuery)
        if !suggestions.isEmpty { return suggestions }

        // Apps, shells, modes and commands compete on one score: fuzzy
        // match quality plus what was learned from past picks (UsageStore).
        // Ties keep the order they were gathered in.
        var scored: [(item: ResultItem, score: Int)] = []
        func add(_ item: ResultItem, _ match: Int) {
            let boost = item.searchName.map { ranking.searchBoost($0, query: rawQuery) } ?? 0
            scored.append((item, match + boost))
        }

        for (entry, score) in appIndex.search(query).prefix(60) {
            add(result(for: entry), score)
        }
        for shell in config.shells {
            if let s = FuzzyMatch.score(query, shell.alias.lowercased()) {
                add(shellResult(shell), s)
            }
        }
        for (name, command) in config.modes.sorted(by: { $0.key < $1.key }) {
            if let s = FuzzyMatch.score(query, "\(name) mode") {
                add(modeResult(name, command), s)
            }
        }
        for builtin in builtinResults() {
            if let s = FuzzyMatch.score(query, builtin.title.lowercased()) {
                add(builtin, s)
            }
        }

        let order: [Int] = scored.indices.sorted { a, b in
            scored[a].score != scored[b].score ? scored[a].score > scored[b].score : a < b
        }
        var out: [ResultItem] = order.map { scored[$0].item }

        out.append(contentsOf: extensions.results(for: query, phase: .search, ctx: self))

        // Quit …
        if query.lowercased().hasPrefix("quit") {
            out.append(ResultItem(id: "builtin-quit-self",
                                  title: "Quit HeyCast",
                                  subtitle: "Utility",
                                  icon: .symbol("power"),
                                  action: .quitSelf))
            out.append(ResultItem(id: "builtin-quit-all",
                                  title: "Quit All Apps",
                                  subtitle: "Utility",
                                  icon: .symbol("power.dotted"),
                                  action: .quitAll))
            for app in AppIndex.runningAppNames() where app.name.lowercased().hasPrefix(String(query.dropFirst(4)).trimmingCharacters(in: .whitespaces).lowercased()) || query.lowercased() == "quit" {
                out.append(ResultItem(id: "quit-\(app.name)",
                                      title: "Quit \(app.name)",
                                      subtitle: "Quit App",
                                      icon: app.path.map { .app(AppIndex.icon(for: $0)) } ?? .symbol("xmark.app"),
                                      action: .quitApp(app.name)))
            }
        }

        if out.isEmpty {
            out = extensions.results(for: query, phase: .instantAnswer, ctx: self)
                + extensions.results(for: query, phase: .fallback, ctx: self)
        }
        return Array(out.prefix(30))
    }

    /// When the query is a partial trigger — "/", "/todo", "/gl", "@h"… — list
    /// the special triggers it could complete to: the TC feed, the note
    /// captures and every agent. The row title IS the trigger (that's what
    /// the user types); the description sits on the right. Selecting a
    /// capture/agent suggestion fills the search bar with the trigger so
    /// typing continues; the feed opens right away. Exact triggers are
    /// skipped here — their owners handle them (claim / capture hint /
    /// agent ask-row).
    private func triggerSuggestions(for query: String) -> [ResultItem] {
        let lowered = query.lowercased()
        guard !lowered.isEmpty else { return [] }

        var suggestions: [(sortKey: String, row: ResultItem)] = []
        /// `match` is what completes the trigger (trailing space included);
        /// `title` is the short command shown to the user.
        func suggest(_ match: String, _ title: String, _ subtitle: String,
                     _ symbol: String, _ action: ResultAction?) {
            let trimmed = match.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            let m = match.lowercased()
            guard m.hasPrefix(lowered), lowered != m else { return }
            suggestions.append((title, ResultItem(id: "trigger-\(title)-\(symbol)",
                                                  title: title, subtitle: subtitle,
                                                  icon: .symbol(symbol), action: action ?? .display,
                                                  completionText: match)))
        }

        let tcPrefix = config.tcPrefix.trimmingCharacters(in: .whitespaces)
        suggest(tcPrefix, tcPrefix, "Thanh Cong TC Feed — open the community reader",
                "newspaper", .switchPage(.extension("tc")))

        if !config.notesInboxPrefix.isEmpty {
            suggest(config.notesInboxPrefix, config.notesInboxPrefix.trimmingCharacters(in: .whitespaces),
                    "Add to Inbox — what's on your mind, saved for later",
                    "tray.and.arrow.down", .setQuery(config.notesInboxPrefix))
        }
        if !config.notesWordPrefix.isEmpty {
            suggest(config.notesWordPrefix, config.notesWordPrefix.trimmingCharacters(in: .whitespaces),
                    "Save Word — word + example sentence",
                    "character.book.closed", .setQuery(config.notesWordPrefix))
        }
        if !config.notesNotePrefix.isEmpty {
            suggest(config.notesNotePrefix, config.notesNotePrefix.trimmingCharacters(in: .whitespaces),
                    "Create Note — opens the note editor",
                    "square.and.pencil", .setQuery(config.notesNotePrefix))
        }
        if !config.assistantPrefix.isEmpty {
            for agent in config.agents where !agent.alias.isEmpty {
                let match = config.assistantPrefix + agent.alias + " "
                suggest(match, config.assistantPrefix + agent.alias,
                        "Ask \(agent.name) — the answer lands in the inbox",
                        "sparkles", .setQuery(match))
            }
        }

        return suggestions.sorted { $0.sortKey < $1.sortKey }.map(\.row)
    }

    private func easterEggResult(for query: String) -> ResultItem? {        switch query {
        case "randomvar":
            let n = Int.random(in: 0...100)
            return ResultItem(id: "egg-randomvar", title: "\(n)", subtitle: "Easter egg",
                              icon: .symbol("dice"), action: .copyText("\(n)"))
        case "67":
            return ResultItem(id: "egg-67", title: "67", subtitle: "Easter egg",
                              icon: .symbol("dice"), action: .copyText("67"))
        case "lemon":
            return ResultItem(id: "egg-lemon", title: "Lemon", subtitle: "🍋 Easter egg",
                              icon: .emoji("🍋"), action: .display)
        case "zombo":
            return ResultItem(id: "egg-zombo", title: "🫳 🌱", subtitle: "Welcome to zombo.com",
                              icon: .none, action: .openURL(URL(string: "https://zombo.com")!))
        default:
            return nil
        }
    }

    private func builtinResults() -> [ResultItem] {
        var out = [
            ResultItem(id: "builtin-settings", title: "Open HeyCast Preferences", subtitle: "Settings",
                       icon: .symbol("gearshape"), searchName: "settings", action: .openSettings),
            ResultItem(id: "builtin-clipboard", title: "Clipboard History", subtitle: "Clipboard",
                       icon: .symbol("clipboard"), searchName: "clipboard", action: .switchPage(.clipboard)),
            ResultItem(id: "builtin-assistant", title: "Assistant", subtitle: "Ask an agent — answers land in your inbox",
                       icon: .symbol("sparkles"), searchName: "assistant", action: .switchPage(.assistant)),
            ResultItem(id: "builtin-reload", title: "Reload HeyCast", subtitle: "Reloads config & apps",
                       icon: .symbol("arrow.clockwise"), searchName: "reload", action: .reload),
            ResultItem(id: "builtin-version", title: "HeyCast v\(Self.appVersion)", subtitle: "Ready when you are.",
                       icon: .app(NSApp.applicationIconImage), action: .display),
        ]
        // favourites toggle hint for app rows is handled in the row UI
        out.append(contentsOf: extensions.commands(self))
        return out
    }

    // MARK: - actions

    func openResult(_ item: ResultItem) {
        guard let primary = item.actions.first else { return }
        perform(primary, on: item)
    }

    func afterOpen(searchName: String?, hideWindow: Bool) {
        if hideWindow {
            hide()
            if config.clearOnEnter { query = "" }
        }
    }

    /// Learn from the main page's primary (↵) action on a rankable row —
    /// one with a `searchName`. Secondary actions (Show in Finder, Copy
    /// Path, Uninstall…) and utility rows (quit, triggers) don't count.
    func recordUse(of item: ResultItem, action: ItemAction) {
        guard page == .main, let key = item.searchName,
              action == item.actions.first else { return }
        switch action.kind {
        case .launchApp, .openURL, .runShell, .switchPage, .openSettings, .reload, .extension:
            ranking.recordUse(key, query: query)
        default:
            break
        }
    }

    func resetRanking(_ item: ResultItem) {
        guard let key = item.searchName else { return }
        ranking.reset(key)
        sessionSuggestions = nil
        refreshResults()
    }

    func resetAllRanking() {
        ranking.resetAll()
        sessionSuggestions = nil
        lastSuggestionKeys = []
        refreshResults()
    }

    func copyText(_ text: String) {
        ClipboardService.copy(text: text)
        afterOpen(searchName: nil, hideWindow: true)
    }

    func copyClipboardEntry(_ entry: ClipboardEntry) {
        ClipboardService.copy(entry: entry)
        // Selecting an entry promotes it to the top, Maccy-style: it
        // re-captures its own copies with a fresh timestamp; ours updates
        // the row directly (the org.heycast.self marker keeps the capture
        // poller from promoting it a second time).
        if config.clipboardHistoryEnabled {
            clipboardStore.touchExisting(kind: entry.kind, text: entry.text,
                                         imageData: entry.imageData) { [weak self] updated in
                guard let self, let updated else { return }
                self.clipboardItems.removeAll { $0.id == updated.id }
                self.clipboardItems.append(updated)
                self.resortClipboardItems()
            }
        }
        if config.clipboardPasteOnSelect, let pid = frontmostApp?.processIdentifier {
            hide()
            ClipboardService.simulatePaste(toPid: pid)
        } else {
            afterOpen(searchName: nil, hideWindow: true)
        }
    }

    func deleteClipboardEntry(_ entry: ClipboardEntry) {
        clipboardStore.delete(id: entry.id)
        clipboardItems.removeAll { $0.id == entry.id }
    }

    func clearClipboard() {
        clipboardStore.deleteAll()  // pinned entries survive (Maccy behavior)
        clipboardItems.removeAll { !$0.isPinned }
    }

    func toggleFavorite(_ item: ResultItem) {
        guard let name = item.searchName else { return }
        ranking.toggleFavorite(name)
        sessionSuggestions = nil
        refreshResults()
    }

    var filteredClipboardItems: [ClipboardEntry] {
        let q = query.lowercased()
        guard !q.isEmpty else { return clipboardItems }
        return clipboardItems.filter { entry in
            switch entry.kind {
            case .image: return "image".contains(q) || q.contains("image")
            case .url, .text: return entry.text?.lowercased().contains(q) ?? false
            }
        }
    }

    // MARK: - uninstall

    @Published private(set) var uninstallTarget: AppUninstaller.Target?
    @Published private(set) var uninstallItems: [AppUninstaller.Item] = []
    @Published private(set) var uninstallLoading = false
    /// The "Move N items to the Trash?" step — Enter confirms, Esc backs out.
    @Published private(set) var uninstallConfirming = false
    @Published private(set) var uninstallInProgress = false
    @Published private(set) var uninstallMessage: String?
    private var uninstallScanTask: Task<Void, Never>?

    var filteredUninstallItems: [AppUninstaller.Item] {
        let q = query.lowercased()
        guard !q.isEmpty else { return uninstallItems }
        return uninstallItems.filter { $0.name.lowercased().contains(q) || $0.path.lowercased().contains(q) }
    }

    var uninstallTargetIsRunning: Bool {
        uninstallTarget.map { !AppUninstaller.runningInstances(of: $0).isEmpty } ?? false
    }

    /// Opens the uninstall page for an app: the bundle plus every leftover
    /// file found, all checked, sizes filling in as they're measured.
    func beginUninstall(appPath: String) {
        uninstallScanTask?.cancel()
        uninstallItems = []
        uninstallConfirming = false
        uninstallInProgress = false
        uninstallMessage = nil
        uninstallTarget = AppUninstaller.Target(appPath: appPath)
        switchPage(.uninstall)

        guard let target = uninstallTarget else {
            uninstallMessage = "The app is no longer at \(FileSearchService.displayPath(appPath))."
            return
        }
        if AppUninstaller.isProtected(target) {
            uninstallMessage = AppUninstaller.UninstallError.protectedApp(target.name).errorDescription
            return
        }
        uninstallLoading = true
        uninstallScanTask = Task { [weak self] in
            let items = await Task.detached(priority: .userInitiated) {
                AppUninstaller.findFiles(for: target)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.uninstallItems = items
            self.uninstallLoading = false
            self.onLayoutChanged?()
            await self.measureUninstallSizes(items.map(\.path))
        }
    }

    private func measureUninstallSizes(_ paths: [String]) async {
        // A few at a time: a big Application Support folder shouldn't hold
        // up the sizes of the small files listed after it.
        for chunk in stride(from: 0, to: paths.count, by: 4).map({ Array(paths[$0..<min($0 + 4, paths.count)]) }) {
            let sizes = await withTaskGroup(of: (String, Int64?).self) { group in
                for path in chunk {
                    group.addTask(priority: .utility) { (path, AppUninstaller.size(of: path)) }
                }
                var out: [String: Int64] = [:]
                for await (path, size) in group { out[path] = size }
                return out
            }
            guard !Task.isCancelled else { return }
            for (path, size) in sizes {
                if let i = uninstallItems.firstIndex(where: { $0.path == path }) {
                    uninstallItems[i].size = size
                }
            }
        }
    }

    /// Index is into filteredUninstallItems (what the list shows).
    func toggleUninstallItem(at index: Int) {
        guard !uninstallInProgress else { return }
        let visible = filteredUninstallItems
        guard visible.indices.contains(index),
              let i = uninstallItems.firstIndex(where: { $0.path == visible[index].path }) else { return }
        uninstallItems[i].isSelected.toggle()
        uninstallConfirming = false
    }

    func requestUninstall() {
        guard page == .uninstall, !uninstallInProgress, !uninstallLoading else { return }
        guard uninstallItems.contains(where: \.isSelected) else {
            HapticsService.failure(enabled: config.hapticFeedback)
            return
        }
        uninstallMessage = nil
        uninstallConfirming = true
    }

    func cancelUninstallConfirm() {
        uninstallConfirming = false
    }

    /// Quits the app if it's running, then trashes every checked item.
    /// Root-owned items go through Finder, whose password prompt takes focus
    /// and hides the panel — the outcome is also posted as a notification.
    func confirmUninstall() {
        guard let target = uninstallTarget, uninstallConfirming, !uninstallInProgress else { return }
        let paths = uninstallItems.filter(\.isSelected).map(\.path)
        let freed = uninstallItems.filter(\.isSelected).compactMap(\.size).reduce(0, +)
        uninstallConfirming = false
        uninstallInProgress = true
        uninstallScanTask?.cancel()

        Task { [weak self] in
            if !AppUninstaller.runningInstances(of: target).isEmpty,
               !(await AppUninstaller.quit(target)) {
                self?.finishUninstall(target: target, failed: nil, freed: 0,
                                      error: AppUninstaller.UninstallError.stillRunning(target.name).errorDescription)
                return
            }
            let failed = await Task.detached(priority: .userInitiated) {
                AppUninstaller.moveToTrash(paths)
            }.value
            self?.finishUninstall(target: target, failed: failed, freed: freed, error: nil)
        }
    }

    private func finishUninstall(target: AppUninstaller.Target, failed: [String]?, freed: Int64, error: String?) {
        uninstallInProgress = false
        appIndex.load(blacklist: config.blacklist) { [weak self] in
            guard let self, self.page == .main else { return }
            self.refreshResults()
        }

        let title: String
        let body: String
        if let error {
            title = "Couldn't uninstall \(target.name)"
            body = error
        } else if let failed, !failed.isEmpty {
            title = "\(target.name) partly uninstalled"
            body = failed.count == 1
                ? "1 item couldn't be moved to the Trash."
                : "\(failed.count) items couldn't be moved to the Trash."
            // Keep only what's still there, so the user can retry or
            // reveal it in Finder.
            let remaining = Set(failed)
            uninstallItems.removeAll { $0.isSelected && !remaining.contains($0.path) }
        } else {
            title = "Uninstalled \(target.name)"
            body = freed > 0 ? "Moved \(AppUninstaller.formatSize(freed)) to the Trash." : "Moved to the Trash."
        }

        let succeeded = error == nil && (failed ?? []).isEmpty
        if panelIsVisible, page == .uninstall {
            if succeeded {
                switchPage(.main)
            } else {
                uninstallMessage = "\(title). \(body)"
                selectedIndex = 0
                onLayoutChanged?()
            }
        }
        if !succeeded { HapticsService.failure(enabled: config.hapticFeedback) }
        NotificationService.shared.postInfo(title: title, body: body)
    }

    // MARK: - clipboard capture

    func handleClipboardCapture(_ capture: ClipboardService.Capture) {
        guard config.clipboardHistoryEnabled, !config.clipboardCapturePaused else { return }
        let content: (kind: ClipboardEntry.Kind, text: String?, imageData: Data?)
        switch capture.content {
        case .text(let t): content = (.text, t, nil)
        case .url(let t): content = (.url, t, nil)
        case .image(let data): content = (.image, nil, data)
        }
        // Maccy-style dedup: a repeat copy promotes the existing entry
        // (refreshing its timestamp + copy count) instead of adding a row.
        let source = capture.source
        let keep = config.clipboardHistorySize
        clipboardStore.record(kind: content.kind, text: content.text, imageData: content.imageData,
                              sourceBundleID: source?.bundleID, sourceName: source?.name,
                              keep: keep) { [weak self] stored in
            guard let self else { return }
            // Entries need a unique, stable ID for SwiftUI identity: use the
            // SQLite row id, falling back to a negative counter if the write failed.
            let entry = stored ?? ClipboardEntry(id: self.nextFallbackClipboardID(), kind: content.kind,
                                                 text: content.text, imageData: content.imageData,
                                                 createdAt: Date(), sourceBundleID: source?.bundleID,
                                                 sourceName: source?.name)
            self.clipboardItems.removeAll { $0.id == entry.id }
            self.clipboardItems.append(entry)
            self.resortClipboardItems()
            if self.clipboardItems.count > keep {
                self.clipboardItems.removeLast(self.clipboardItems.count - keep)
            }
            // A capture re-sorts the list under the selection, so the selected
            // entry may no longer be an image — the slideout must follow.
            self.updateClipboardPopOut()
        }
    }

    /// Canonical clipboard order: pinned entries first (Maccy), then by copy
    /// recency. id desc breaks ties so same-millisecond entries stay stable.
    private func resortClipboardItems() {
        clipboardItems.sort {
            if $0.isPinned != $1.isPinned { return $0.isPinned }
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id > $1.id
        }
    }

    /// Maccy's ⌘P: pinning keeps an entry at the top and exempts it from
    /// Clear History and history-size pruning.
    func toggleClipboardPin(_ entry: ClipboardEntry) {
        let newValue = !entry.isPinned
        clipboardStore.setPinned(id: entry.id, isPinned: newValue)
        guard let index = clipboardItems.firstIndex(where: { $0.id == entry.id }) else { return }
        clipboardItems[index].isPinned = newValue
        resortClipboardItems()
    }

    private func nextFallbackClipboardID() -> Int64 {
        fallbackClipboardID -= 1
        return fallbackClipboardID
    }
    private var fallbackClipboardID: Int64 = 0

    // MARK: - assistant (fire-and-forget agents)

    /// Re-reads the inbox off the main thread. Answers still streaming keep
    /// their in-memory text, which is ahead of what has been persisted.
    private func assistantUpdated() {
        assistantService.store.load { [weak self] messages, unread in
            guard let self else { return }
            self.assistantMessages = messages.map { message in
                guard message.status == .pending,
                      let live = self.assistantService.liveResponse(for: message.id) else { return message }
                var patched = message
                patched.response = live
                return patched
            }
            self.assistantUnread = unread
            self.onAssistantUnread?(unread)
        }
    }

    private func applyAssistantPartial(id: Int64, text: String) {
        guard let index = assistantMessages.firstIndex(where: { $0.id == id }),
              assistantMessages[index].status == .pending else { return }
        assistantMessages[index].response = text
    }

    /// Screenshot attached to a conversation, loaded on first display.
    func assistantImage(for message: AssistantMessage) -> NSImage? {
        guard message.hasImage else { return nil }
        if let image = assistantImages[message.id] { return image }
        if !assistantImageLoads.contains(message.id) {
            assistantImageLoads.insert(message.id)
            Task { [weak self] in
                guard let self,
                      let data = await self.assistantService.store.imageData(id: message.id),
                      let image = NSImage(data: data) else { return }
                self.assistantImages[message.id] = image
            }
        }
        return nil
    }

    private func agent(forAlias alias: String) -> AgentConfig? {
        config.agents.first { $0.alias.lowercased() == alias.lowercased() }
            ?? config.agents.first { $0.name.lowercased() == alias.lowercased() }
    }

    /// ⌘V with an image on the clipboard: attach it for the next agent
    /// question. The chip under the search bar acknowledges it.
    func pasteClipboardImage() {
        if let image = ClipboardService.clipboardImagePNG() {
            pendingImage = image
        }
    }

    func clearPendingImage() {
        pendingImage = nil
    }

    /// Only an explicit ⌘V attachment (shown by the chip) is sent. Whatever
    /// image happens to sit on the clipboard is never attached on its own —
    /// an old screenshot there would ride along with every text question.
    private func nextAgentImage() -> Data? {
        let image = pendingImage
        pendingImage = nil
        return image
    }

    /// Routes "<assistantPrefix><alias> question" typed in the main bar —
    /// "/hermes what is X" by default; "@" keeps working when configured.
    /// Matches as soon as the space after the alias is typed — `text` may
    /// still be empty.
    private func agentRequest(in query: String) -> (agent: AgentConfig, text: String)? {
        let prefix = config.assistantPrefix
        guard !prefix.isEmpty, query.hasPrefix(prefix), let space = query.firstIndex(of: " ") else { return nil }
        let aliasStart = query.index(query.startIndex, offsetBy: prefix.count)
        guard aliasStart < space else { return nil }
        let alias = String(query[aliasStart..<space])
        guard let agent = agent(forAlias: alias) else { return nil }
        let text = query[query.index(after: space)...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (agent, text)
    }

    @discardableResult
    func sendToAgent(alias: String, text: String, showLoading: Bool = true) -> Bool {
        guard let agent = agent(forAlias: alias) else { return false }
        assistantService.send(agent: agent, text: text, imageData: nextAgentImage()) { [weak self] id in
            if showLoading { self?.presentPendingAssistant(id) }
        }
        return true
    }

    /// ⌘↵ in the main bar and Enter on the assistant page. Interactive sends
    /// flip to the Assistant page with a spinner so the send visibly worked;
    /// Esc there dismisses the panel back to work.
    func sendToDefaultAgent(_ text: String, showLoading: Bool = true) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let agent = config.agents.first { $0.alias == config.defaultAgent } ?? config.agents.first
        guard let agent else { return }
        assistantService.send(agent: agent, text: trimmed, imageData: nextAgentImage()) { [weak self] id in
            if showLoading { self?.presentPendingAssistant(id) }
        }
        query = ""
    }

    /// The "loading screen": the Assistant inbox with the new pending
    /// request selected (spinner in the detail pane). The response replaces
    /// the spinner when it lands — even if the panel was dismissed meanwhile.
    private func presentPendingAssistant(_ id: Int64) {
        show(to: .assistant)
        selectedAssistantID = id
    }

    /// Main-bar entry point: an "@alias question" sends immediately (the
    /// panel switches to the loading view; Esc returns to work).
    /// "@alias " with no question yet keeps the panel open for typing.
    func handleMainSubmit() {
        if let request = agentRequest(in: query) {
            guard !request.text.isEmpty else { return }
            sendToAgent(alias: request.agent.alias, text: request.text)
        } else {
            openFocused()
        }
    }

    func openAssistantMessage(_ message: AssistantMessage) {
        assistantService.store.markViewed(id: message.id)
        selectedAssistantID = message.id
        if let index = assistantMessages.firstIndex(where: { $0.id == message.id }),
           assistantMessages[index].viewedAt == nil {
            assistantMessages[index].viewedAt = Date()
        }
        assistantUpdated()
    }

    /// The conversation shown in the Assistant page's detail pane: the one
    /// opened last, else the highlighted row.
    var selectedAssistantMessage: AssistantMessage? {
        if let id = selectedAssistantID, let match = assistantMessages.first(where: { $0.id == id }) {
            return match
        }
        return assistantMessages.indices.contains(selectedIndex) ? assistantMessages[selectedIndex] : nil
    }

    /// Enter in the reply box: continue the open conversation with the same
    /// agent. Ignored while its previous answer is still streaming.
    func submitAssistantReply() {
        guard let message = selectedAssistantMessage else { return }
        let configured = config.agents.first { $0.name == message.agent }
            ?? config.agents.first { $0.alias == config.defaultAgent }
        if assistantService.reply(to: message, agent: configured, text: assistantReply) {
            assistantReply = ""
            selectedAssistantID = message.id
            assistantUpdated()
        }
    }

    func retryAssistantMessage(_ message: AssistantMessage) {
        // Prefer the current config for this agent so a fixed URL/key applies.
        let configured = config.agents.first { $0.name == message.agent }
            ?? config.agents.first { $0.alias == config.defaultAgent }
        assistantService.retry(message: message, agent: configured)
        assistantUpdated()
    }

    func deleteAssistantMessage(_ message: AssistantMessage) {
        // Deleting another row (the inbox's hover trash button) keeps the
        // highlight on the same message rather than on the same index.
        let kept = assistantMessages.indices.contains(selectedIndex)
            && assistantMessages[selectedIndex].id != message.id
            ? assistantMessages[selectedIndex].id : nil
        assistantService.store.delete(id: message.id)
        if selectedAssistantID == message.id { selectedAssistantID = nil }
        assistantMessages.removeAll { $0.id == message.id }
        assistantImages[message.id] = nil
        assistantUpdated()
        if let kept, let index = assistantMessages.firstIndex(where: { $0.id == kept }) {
            selectedIndex = index
        } else {
            selectedIndex = min(selectedIndex, max(0, assistantMessages.count - 1))
        }
    }

    // MARK: - hotkeys

    /// Resolves a config hotkey string: empty disables on purpose, valid
    /// values update the last-good shortcut, invalid ones keep whatever
    /// worked before and surface an issue instead of silently dropping the
    /// hotkey.
    private func resolveHotkey(_ string: String, label: String, fallback: inout Shortcut?,
                               issues: inout [String]) -> Shortcut? {
        let trimmed = string.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            fallback = nil
            return nil
        }
        if let shortcut = Shortcut(string: trimmed) {
            fallback = shortcut
            return shortcut
        }
        let kept = fallback.map { "still using \($0.displayString)" } ?? "no shortcut is set — try ALT+SPACE style"
        issues.append("\(label) “\(trimmed)” isn’t valid, \(kept)")
        return fallback
    }

    private func applyHotkeys() {
        var shortcuts: [Shortcut] = []
        var issues: [String] = []

        if let toggle = resolveHotkey(config.toggleHotkey, label: "Toggle hotkey",
                                      fallback: &lastGoodToggle, issues: &issues) {
            shortcuts.append(toggle)
        }
        if config.clipboardHistoryEnabled,
           let clipboard = resolveHotkey(config.clipboardHotkey, label: "Clipboard hotkey",
                                         fallback: &lastGoodClipboard, issues: &issues) {
            shortcuts.append(clipboard)
        }
        if let screenshot = resolveHotkey(config.screenshotHotkey, label: "Screenshot hotkey",
                                          fallback: &lastGoodScreenshot, issues: &issues) {
            shortcuts.append(screenshot)
        }

        shellHotkeys = [:]
        for shell in config.shells {
            guard let hkString = shell.hotkey, let hk = Shortcut(string: hkString) else { continue }
            shellHotkeys[hk] = shell
            shortcuts.append(hk)
        }

        HotKeyManager.shared.onHotKey = { [weak self] shortcut in
            guard let self else { return }
            // Match against the registered (last-good) shortcuts — the raw
            // config string may be mid-edit and unparseable.
            if let toggle = self.lastGoodToggle, shortcut == toggle {
                self.toggle()
            } else if self.config.clipboardHistoryEnabled,
                      let cb = self.lastGoodClipboard, shortcut == cb {
                if self.panelIsVisible && self.page == .clipboard {
                    self.hide()
                } else {
                    self.show(to: .clipboard)
                }
            } else if let shell = self.shellHotkeys[shortcut] {
                ShellRunner.run(shell.command)
            } else if let screenshot = self.lastGoodScreenshot, shortcut == screenshot {
                self.extensions.perform(extensionID: ScreenshotExtension.extensionID,
                                        key: ScreenshotExtension.captureNowKey, payload: "", ctx: self)
            }
        }
        let failures = HotKeyManager.shared.update(shortcuts: shortcuts)
        for failure in failures {
            issues.append("\(failure.shortcut.displayString) couldn’t be registered — another app " +
                          "probably owns that combo. Change it in Settings or config.json.")
        }
        hotkeyIssue = issues.isEmpty ? nil : issues.joined(separator: " ")
    }

    // MARK: - config reload

    func updateConfig(_ newConfig: Config) {
        config = newConfig
        config.save()
        theme = Theme.resolve(config: config, systemDark: systemDark)
        refreshResults()
        onLayoutChanged?()
    }

    /// Reloads config.json. `force` (⌘R / tray Refresh) also refreshes the
    /// app index even when the config is unchanged; the file watcher passes
    /// false so the app's own saves are no-ops. A missing or half-written
    /// file never wipes the running configuration.
    func reloadConfig(force: Bool = false) {
        guard let fresh = try? Config.loadFromDisk() else {
            NSLog("HeyCast: config.json missing or unreadable — keeping the current configuration")
            return
        }
        guard force || fresh != config else { return }
        config = fresh
        appIndex.load(blacklist: config.blacklist) { [weak self] in
            self?.refreshResults()
        }
        refreshResults()
        onLayoutChanged?()
    }

    func saveConfig() {
        config.save()
    }

    // MARK: - layout

    static let windowWidth: CGFloat = 550
    static let clipboardWindowWidth: CGFloat = 720
    /// Extra width the panel gains while the clipboard image preview has
    /// popped out (Maccy's slideout), clamped to the screen in
    /// popOutWidthThatFits.
    static let clipboardPopOutWidth: CGFloat = 620
    static let searchHeaderHeight: CGFloat = 56
    static let rowHeight: CGFloat = 48
    static let footerHeight: CGFloat = 26
    /// Gap between the last list row and the footer.
    static let listBottomInset: CGFloat = 8
    static let maxVisibleRows = 5
    static let chromePadding: CGFloat = 14

    var desiredWindowSize: NSSize {
        switch page {
        case .main:
            return listWindowSize(rowCount: results.count)
        case .extension:
            guard let preferred = extensionPage?.preferredSize else {
                return listWindowSize(rowCount: extensionPage?.content.items.count ?? 0)
            }
            let fitsActionPanel = Self.chromePadding + Self.searchHeaderHeight + actionPanelHeight
                + Self.footerHeight + Self.chromePadding
            return NSSize(width: preferred.width, height: max(preferred.height, fitsActionPanel))
        case .clipboard:
            let width = Self.clipboardWindowWidth
                + (clipboardPreviewPoppedOut ? popOutWidthThatFits : 0)
            return NSSize(width: width, height: 640)
        case .assistant:
            // Reading page: use generous horizontal space (60% of the screen,
            // clamped) so long responses stay readable.
            let screenWidth = NSScreen.main?.visibleFrame.width ?? 1280
            let width = min(1080, max(Self.clipboardWindowWidth, screenWidth * 0.6))
            return NSSize(width: width, height: 500)
        case .uninstall:
            return NSSize(width: Self.windowWidth, height: 520)
        }
    }

    private func listWindowSize(rowCount: Int) -> NSSize {
        let rowCount = min(rowCount, Self.maxVisibleRows)
        // The ⌘K panel overlays the list.
        let listHeight = max(CGFloat(rowCount) * Self.rowHeight, actionPanelHeight)
        let height = Self.chromePadding + Self.searchHeaderHeight
            + listHeight + Self.listBottomInset + Self.footerHeight
            + Self.chromePadding / 2
        return NSSize(width: Self.windowWidth, height: height)
    }

    /// Pop-out width clamped so the widened panel still fits the screen with
    /// a margin (the resize logic anchors the panel to one of its edges).
    private var popOutWidthThatFits: CGFloat {
        let available = (NSScreen.main?.visibleFrame.width ?? 1280) - Self.clipboardWindowWidth - 40
        return min(Self.clipboardPopOutWidth, max(280, available))
    }

    var footerText: String {
        if !mode.isEmpty && mode != "default" {
            return "\(mode.capitalized) Mode"
        }
        switch page {
        case .main:
            if query.isEmpty { return config.mainPage.displayName }
            let count = results.count
            let countText = count == 1 ? "1 result found"
                : count == 0 ? "No results found" : "\(count) results found"
            // Trigger suggestions announce Tab completion while it applies.
            return selectedItem?.completionText != nil ? countText + " · Tab completes" : countText
        case .clipboard: return "Clipboard history"
        case .extension: return selectedItem?.title ?? ""
        case .assistant: return "Assistant inbox"
        case .uninstall:
            if uninstallLoading || uninstallItems.isEmpty { return "" }
            let selected = uninstallItems.filter(\.isSelected)
            let size = selected.compactMap(\.size).reduce(0, +)
            let sizeText = size > 0 ? " · \(AppUninstaller.formatSize(size))" : ""
            return "\(selected.count) of \(uninstallItems.count) selected\(sizeText)"
        }
    }

    // MARK: - system appearance

    private var appearanceObserver: NSKeyValueObservation?

    /// The theme mode drives every window through NSApp.appearance: nil for
    /// System (windows follow macOS live), a fixed aqua/darkAqua otherwise.
    private func applyAppearance() {
        let appearance = config.theme.mode.appearance
        NSApp.appearance = appearance
        // Ordered-out windows (a closed Settings window) otherwise keep the
        // appearance they last resolved and reopen in the old theme.
        for window in NSApp.windows { window.appearance = appearance }
    }

    private static var appIsDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// effectiveAppearance changes both when macOS switches Light/Dark (or
    /// Increase Contrast) and when applyAppearance sets a fixed one.
    private func observeSystemAppearance() {
        appearanceObserver = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.systemDark = Self.appIsDark
                self.onLayoutChanged?()
            }
        }
    }

    private var systemDark = LauncherModel.appIsDark {
        didSet {
            guard systemDark != oldValue else { return }
            theme = Theme.resolve(config: config, systemDark: systemDark)
        }
    }

    // MARK: - ranking persistence

    private func scheduleRankingSave() {
        rankingSaveTask?.cancel()
        rankingSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.saveRankingNow()
        }
    }

    func saveRankingNow() {
        ranking.save()
    }
}

extension Shortcut {
    /// canonical lowercase config-style key for comparisons
    var stringKey: String {
        var out = ""
        if modifiers.contains(.control) { out += "ctrl+" }
        if modifiers.contains(.option) { out += "alt+" }
        if modifiers.contains(.shift) { out += "shift+" }
        if modifiers.contains(.command) { out += "super+" }
        if let name = Shortcut.keyName(for: keyCode) {
            let mapped = ["space": "space", "return": "return", "enter": "return", "escape": "escape"]
            out += (mapped[name] ?? name.lowercased())
        } else {
            out += "\(keyCode)"
        }
        return out
    }
}

/// Fire-and-forget shell execution.
enum ShellRunner {
    static func run(_ command: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        try? process.run()
    }
}
