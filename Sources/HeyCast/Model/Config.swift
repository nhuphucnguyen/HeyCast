import Foundation

enum ThemeMode: String, Codable, CaseIterable {
    case dark, light, system
}

enum MainPane: String, Codable, CaseIterable {
    case blank, favourites, suggested, events

    /// "frequentlyUsed" was the pre-suggestions name of `.suggested`.
    init?(rawValue: String) {
        switch rawValue {
        case "blank": self = .blank
        case "favourites": self = .favourites
        case "suggested", "frequentlyUsed": self = .suggested
        case "events": self = .events
        default: return nil
        }
    }

    var displayName: String {
        switch self {
        case .blank: return "HeyCast"
        case .favourites: return "Favourites"
        case .suggested: return "Suggested"
        case .events: return "Events"
        }
    }
}

enum WindowLocation: String, Codable, CaseIterable {
    case mouseScreenTopCenter // "default": top center of the screen under the mouse
    case topLeft, topCenter, topRight
    case middleLeft, middleCenter, middleRight
    case bottomLeft, bottomCenter, bottomRight
}

struct ShellCommandConfig: Codable, Equatable {
    var command: String
    var alias: String
    var hotkey: String?
    var iconPath: String?
}

/// A chat/agent endpoint reachable from the Assistant page. Hermes is one
/// example; any OpenAI-compatible API, the Anthropic API, or an MCP
/// streamable-HTTP server works. Agents hold no key of their own: every
/// agent on the same provider (or, for manual agents, the same host) shares
/// one Keychain entry, `keyAccount` (see SecretStore).
struct AgentConfig: Codable, Equatable {
    var name: String = ""               // display name, e.g. "Hermes"
    var alias: String = ""              // "@alias question" routing prefix
    var type: String = "openai"         // openai | anthropic | mcp
    var baseURL: String = ""            // openai: incl. /v1; mcp: endpoint URL
    var model: String? = nil            // openai/anthropic model id
    var tool: String? = nil             // mcp: tool to call (else first listed)
    var visionModel: String? = nil      // used when a screenshot is attached
    var visionBaseURL: String? = nil    // e.g. z.ai vision lives on the general endpoint
    var provider: String? = nil         // wellknown preset id (see WellknownProviders); nil = manual
    var reasoningEffort: String? = nil  // "low" | "high" | "max"; nil = provider decides
    // Read from config.json written by older builds, migrated on load by
    // Config.migrateLegacyKeys and never written back.
    var legacyAPIKey: String? = nil     // plaintext "apiKey"
    var legacyKeyRef: String? = nil     // "apiKeyRef": per-agent Keychain account

    static func keyAccount(provider: String?, type: String, baseURL: String) -> String? {
        if let provider, !provider.isEmpty { return "provider:\(provider)" }
        var base = baseURL.trimmingCharacters(in: .whitespaces)
        if base.isEmpty, type == "anthropic" { base = "https://api.anthropic.com" }
        guard let host = URL(string: base)?.host?.lowercased(), !host.isEmpty else { return nil }
        return "host:\(host)"
    }

    /// Keychain account of the key this agent sends (all three request
    /// paths, including the vision endpoint). nil when a manual agent's
    /// base URL has no host.
    var keyAccount: String? { Self.keyAccount(provider: provider, type: type, baseURL: baseURL) }

    var resolvedAPIKey: String? {
        guard let account = keyAccount, let key = SecretStore.get(account), !key.isEmpty else { return nil }
        return key
    }

    enum CodingKeys: String, CodingKey {
        case name, alias, type, baseURL, model, tool, visionModel, visionBaseURL, provider, reasoningEffort
        case legacyAPIKey = "apiKey"
        case legacyKeyRef = "apiKeyRef"
    }
}

// Tolerant decoding (see notes on Config) lives in an extension so the
// memberwise initializer keeps working for call sites that build agents.
extension AgentConfig {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try c.decodeIfPresent(String.self, forKey: .name) { name = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .alias) { alias = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .type) { type = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .baseURL) { baseURL = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .model) { model = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .tool) { tool = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .visionModel) { visionModel = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .visionBaseURL) { visionBaseURL = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .provider) { provider = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .reasoningEffort) { reasoningEffort = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .legacyAPIKey), !v.isEmpty { legacyAPIKey = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .legacyKeyRef), !v.isEmpty { legacyKeyRef = v }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(alias, forKey: .alias)
        try c.encode(type, forKey: .type)
        try c.encode(baseURL, forKey: .baseURL)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encodeIfPresent(tool, forKey: .tool)
        try c.encodeIfPresent(visionModel, forKey: .visionModel)
        try c.encodeIfPresent(visionBaseURL, forKey: .visionBaseURL)
        try c.encodeIfPresent(provider, forKey: .provider)
        try c.encodeIfPresent(reasoningEffort, forKey: .reasoningEffort)
    }
}

struct ThemeConfig: Codable, Equatable {
    var mode: ThemeMode = .dark
    var blur: Bool = true
    /// Liquid Glass panel background (macOS 26+); ignored on older systems.
    var liquidGlass: Bool = true
    var showIcons: Bool = true
    var showScrollBar: Bool = false
    var backgroundColor: String? = nil  // hex like "#101014", overrides preset
    var textColor: String? = nil
    var fontName: String? = nil

    init() {}

    // Tolerant decoding: a config written by an older build (missing keys)
    // must fall back to the declared defaults instead of failing the whole
    // file — the synthesized decoder throws keyNotFound for missing keys,
    // which used to reset every setting whenever a new field shipped.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let raw = try c.decodeIfPresent(String.self, forKey: .mode),
           let value = ThemeMode(rawValue: raw) { mode = value }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .blur) { blur = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .liquidGlass) { liquidGlass = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .showIcons) { showIcons = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .showScrollBar) { showScrollBar = v }
        backgroundColor = try c.decodeIfPresent(String.self, forKey: .backgroundColor)
        textColor = try c.decodeIfPresent(String.self, forKey: .textColor)
        fontName = try c.decodeIfPresent(String.self, forKey: .fontName)
    }
}

struct Config: Codable, Equatable {
    var toggleHotkey: String = "ALT+SPACE"
    var clipboardHotkey: String = "SUPER+SHIFT+C"
    var screenshotHotkey: String = "SUPER+SHIFT+2"
    var screenshotIncludePointer: Bool = false
    var placeholder: String = "Time to be productive!"
    var searchURL: String = "https://duckduckgo.com/?q=%s"
    var hapticFeedback: Bool = false
    var showTrayIcon: Bool = true
    var theme: ThemeConfig = ThemeConfig()
    var windowLocation: WindowLocation = .mouseScreenTopCenter
    var mainPage: MainPane = .suggested
    var clearOnHide: Bool = false
    var clearOnEnter: Bool = true
    var startAtLogin: Bool = false
    var showOnStartup: Bool = false
    var clipboardHistoryEnabled: Bool = true
    var clipboardPasteOnSelect: Bool = false
    var clipboardImagePreviewPopOut: Bool = true
    var clipboardCapturePaused: Bool = false
    var clipboardHistorySize: Int = 200
    var shells: [ShellCommandConfig] = []
    var modes: [String: String] = [:]
    var aliases: [String: String] = [:]
    var searchDirs: [String] = ["~"]
    var blacklist: [String] = []
    var debounceDelayMS: Int = 300
    var eventDurationMinutes: Int = 60
    var inputSourceOnOpen: String? = nil
    var restoreInputSourceOnClose: Bool = true
    var agents: [AgentConfig] = []
    var defaultAgent: String? = nil  // alias of the agent ⌘↵ / the ask page use
    /// Provider keys the Keychain refused to store, by keyAccount, so a
    /// Keychain failure never loses a key. Moved to the Keychain on load.
    var fallbackAPIKeys: [String: String] = [:]
    // Notes capture prefixes typed in the main search; "" disables one.
    // Trigger prefixes are unified: special triggers always start with "@"
    // or "/" ("/" is the default style). Values saved by older builds that
    // still equal the old defaults migrate to the new slash defaults.
    var assistantPrefix: String = "/"         // "/alias question" (was "@" hardcoded)
    var notesInboxPrefix: String = "/todo "   // todo/thought capture (was "/t ", then ";")
    var notesWordPrefix: String = "/word "    // vocabulary capture (was "/w ", then "w ")
    var notesNotePrefix: String = "/note "    // titled note capture (was "/n ", then "n ")
    var tcPrefix: String = "/tc"              // Thanh Cong TC feed
    // Thanh Cong TC feed (/tc) — read-only Mighty Networks reader. The data
    // access rules are documented in the thanhcongtc repo
    // (docs/mighty-networks-data-access.md): browser-session cookies in a
    // Netscape jar, GETs only, client-side author filter.
    var tcCookiePath: String = "~/.cache/thanhcongtc.cookies.txt"
    var tcAuthor: String = "Thanh Cong Vu"
    var tcRootSpaceID: Int = 23859093
    var tcSpaces: [Int] = [23941095, 23877153, 23894431, 24278852]
    var tcRefreshMinutes: Int = 15

    init() {}

    // Tolerant decoding — see ThemeConfig.init(from:). Invalid enum values
    // also fall back to their defaults instead of discarding the file.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try c.decodeIfPresent(String.self, forKey: .toggleHotkey) { toggleHotkey = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .clipboardHotkey) { clipboardHotkey = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .screenshotHotkey) { screenshotHotkey = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .screenshotIncludePointer) { screenshotIncludePointer = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .placeholder) { placeholder = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .searchURL) { searchURL = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .hapticFeedback) { hapticFeedback = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .showTrayIcon) { showTrayIcon = v }
        theme = try c.decodeIfPresent(ThemeConfig.self, forKey: .theme) ?? theme
        if let raw = try c.decodeIfPresent(String.self, forKey: .windowLocation),
           let v = WindowLocation(rawValue: raw) { windowLocation = v }
        if let raw = try c.decodeIfPresent(String.self, forKey: .mainPage),
           let v = MainPane(rawValue: raw) { mainPage = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .clearOnHide) { clearOnHide = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .clearOnEnter) { clearOnEnter = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .startAtLogin) { startAtLogin = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .showOnStartup) { showOnStartup = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .clipboardHistoryEnabled) { clipboardHistoryEnabled = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .clipboardPasteOnSelect) { clipboardPasteOnSelect = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .clipboardImagePreviewPopOut) { clipboardImagePreviewPopOut = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .clipboardCapturePaused) { clipboardCapturePaused = v }
        if let v = try c.decodeIfPresent(Int.self, forKey: .clipboardHistorySize), (10...1000).contains(v) { clipboardHistorySize = v }
        if let v = try c.decodeIfPresent([ShellCommandConfig].self, forKey: .shells) { shells = v }
        if let v = try c.decodeIfPresent([String: String].self, forKey: .modes) { modes = v }
        if let v = try c.decodeIfPresent([String: String].self, forKey: .aliases) { aliases = v }
        if let v = try c.decodeIfPresent([String].self, forKey: .searchDirs) { searchDirs = v }
        if let v = try c.decodeIfPresent([String].self, forKey: .blacklist) { blacklist = v }
        if let v = try c.decodeIfPresent(Int.self, forKey: .debounceDelayMS) { debounceDelayMS = v }
        if let v = try c.decodeIfPresent(Int.self, forKey: .eventDurationMinutes) { eventDurationMinutes = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .inputSourceOnOpen) { inputSourceOnOpen = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .restoreInputSourceOnClose) { restoreInputSourceOnClose = v }
        if let v = try c.decodeIfPresent([AgentConfig].self, forKey: .agents) { agents = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .defaultAgent) { defaultAgent = v }
        if let v = try c.decodeIfPresent([String: String].self, forKey: .fallbackAPIKeys) { fallbackAPIKeys = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .notesInboxPrefix) { notesInboxPrefix = Self.migratedTrigger(v, oldDefault: "/t ", newDefault: "/todo ") }
        if let v = try c.decodeIfPresent(String.self, forKey: .notesWordPrefix) { notesWordPrefix = Self.migratedTrigger(v, oldDefault: "/w ", newDefault: "/word ") }
        if let v = try c.decodeIfPresent(String.self, forKey: .notesNotePrefix) { notesNotePrefix = Self.migratedTrigger(v, oldDefault: "/n ", newDefault: "/note ") }
        if let v = try c.decodeIfPresent(String.self, forKey: .assistantPrefix) { assistantPrefix = Self.migratedTrigger(v, oldDefault: "", newDefault: "/") }
        if let v = try c.decodeIfPresent(String.self, forKey: .tcPrefix) { tcPrefix = Self.migratedTrigger(v, oldDefault: "", newDefault: "/tc") }
        if let v = try c.decodeIfPresent(String.self, forKey: .tcCookiePath) { tcCookiePath = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .tcAuthor) { tcAuthor = v }
        if let v = try c.decodeIfPresent(Int.self, forKey: .tcRootSpaceID) { tcRootSpaceID = v }
        if let v = try c.decodeIfPresent([Int].self, forKey: .tcSpaces) { tcSpaces = v }
        if let v = try c.decodeIfPresent(Int.self, forKey: .tcRefreshMinutes), (5...1440).contains(v) { tcRefreshMinutes = v }
    }

    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("HeyCast", isDirectory: true)
    }()

    static var fileURL: URL { directory.appendingPathComponent("config.json") }

    enum FileIssue: Error { case missing }

    /// Reads + decodes config.json. Throws `.missing` when the file isn't
    /// there and the decoding error when the JSON is broken (e.g. an editor
    /// mid-save) — callers that must not lose the running config use this
    /// instead of `load()`.
    static func loadFromDisk() throws -> Config {
        guard let data = try? Data(contentsOf: fileURL) else { throw FileIssue.missing }
        var config = try JSONDecoder().decode(Config.self, from: data)
        restrictPermissions(fileURL)
        SecretStore.setFileKeys(config.fallbackAPIKeys)
        let movedFallback = config.moveFallbackKeysToKeychain()
        let migrated = config.migrateLegacyKeys()
        SecretStore.setFileKeys(config.fallbackAPIKeys)
        if movedFallback || migrated { config.save() }
        return config
    }

    /// Same config with every API key removed, for extensions.
    var withoutSecrets: Config {
        var copy = self
        copy.fallbackAPIKeys = [:]
        for i in copy.agents.indices {
            copy.agents[i].legacyAPIKey = nil
            copy.agents[i].legacyKeyRef = nil
        }
        return copy
    }

    /// Stores a provider key: Keychain first, config.json (fallbackAPIKeys)
    /// only if the Keychain write fails. The caller saves the config.
    mutating func storeAPIKey(_ key: String, for account: String) {
        if SecretStore.set(key, for: account) {
            fallbackAPIKeys[account] = nil
        } else {
            fallbackAPIKeys[account] = key
        }
    }

    mutating func deleteAPIKey(for account: String) {
        SecretStore.delete(account)
        fallbackAPIKeys[account] = nil
    }

    /// Accounts with a saved key, in the Keychain or in the file fallback.
    var savedKeyAccounts: [String] {
        Set(SecretStore.accounts()).union(fallbackAPIKeys.keys).sorted()
    }

    private mutating func moveFallbackKeysToKeychain() -> Bool {
        var changed = false
        for (account, key) in fallbackAPIKeys where SecretStore.set(key, for: account) {
            fallbackAPIKeys[account] = nil
            changed = true
        }
        return changed
    }

    struct LegacyKey: Equatable {
        let agent: String
        let account: String?
        let key: String
    }

    /// Per-agent keys → one key per provider account. The first agent's key
    /// wins; `conflicts` names agents whose different key was dropped and
    /// `unplaced` agents that have no account (manual URL without a host).
    static func providerKeys(from legacy: [LegacyKey])
        -> (keys: [String: String], conflicts: [String], unplaced: [String]) {
        var keys: [String: String] = [:]
        var conflicts: [String] = []
        var unplaced: [String] = []
        for entry in legacy {
            guard let account = entry.account else { unplaced.append(entry.agent); continue }
            if let kept = keys[account] {
                if kept != entry.key { conflicts.append(entry.agent) }
            } else {
                keys[account] = entry.key
            }
        }
        return (keys, conflicts, unplaced)
    }

    /// Moves keys saved by older builds (plaintext apiKey, or a per-agent
    /// Keychain entry named after the alias) into the provider entries, then
    /// removes the per-agent entries. An existing provider key is kept.
    private mutating func migrateLegacyKeys() -> Bool {
        guard agents.contains(where: { $0.legacyAPIKey != nil || $0.legacyKeyRef != nil }) else { return false }
        var legacy: [LegacyKey] = []
        var migratedRefs: [String] = []
        for agent in agents {
            let key = agent.legacyAPIKey ?? agent.legacyKeyRef.flatMap(SecretStore.get)
            guard let key, !key.isEmpty else { continue }
            legacy.append(LegacyKey(agent: agent.alias.isEmpty ? agent.name : agent.alias,
                                    account: agent.keyAccount, key: key))
            if let ref = agent.legacyKeyRef, agent.keyAccount != nil { migratedRefs.append(ref) }
        }
        let plan = Self.providerKeys(from: legacy)
        for (account, key) in plan.keys where SecretStore.get(account) == nil {
            storeAPIKey(key, for: account)
        }
        for agent in plan.conflicts {
            NSLog("HeyCast: agent '%@' had a different API key than another agent on its provider; kept the first", agent)
        }
        for agent in plan.unplaced {
            NSLog("HeyCast: agent '%@' has no provider or base URL host, so its API key could not be migrated", agent)
        }
        let accounts = Set(plan.keys.keys)
        for ref in Set(migratedRefs) where !accounts.contains(ref) {
            SecretStore.delete(ref)
        }
        for i in agents.indices {
            agents[i].legacyAPIKey = nil
            agents[i].legacyKeyRef = nil
        }
        return true
    }

    private static func restrictPermissions(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func load() -> Config {
        let defaults = Config()
        do {
            return try loadFromDisk()
        } catch FileIssue.missing {
            defaults.save()
            return defaults
        } catch {
            // Keep valid parts by decoding field-by-field is overkill; fall back
            // to defaults but preserve the broken file for the user to inspect.
            let backup = directory.appendingPathComponent("config.json.invalid")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: fileURL, to: backup)
            restrictPermissions(backup)
            return defaults
        }
    }

    // MARK: - search trigger prefixes

    /// Unified trigger style: special triggers always start with "@" or "/",
    /// or are empty (which disables a notes capture trigger). Anything else —
    /// including values saved before the unification that match the old
    /// defaults — falls back to the new default.
    static func migratedTrigger(_ stored: String, oldDefault: String, newDefault: String) -> String {
        if stored.isEmpty { return oldDefault.isEmpty ? newDefault : stored }
        if stored == oldDefault { return newDefault }
        if stored.hasPrefix("@") || stored.hasPrefix("/") { return stored }
        return newDefault
    }

    /// Same rule for values edited in Settings (applied before saving).
    static func sanitizedTrigger(_ value: String, fallback: String, allowEmpty: Bool) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return allowEmpty ? "" : fallback }
        if trimmed.hasPrefix("@") || trimmed.hasPrefix("/") { return value }
        return fallback
    }

    /// Writes config.json (0600). API keys live in the Keychain; only keys
    /// it refused are in fallbackAPIKeys.
    func save() {
        SecretStore.setFileKeys(fallbackAPIKeys)
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) {
            try? data.write(to: Self.fileURL, options: .atomic)
            Self.restrictPermissions(Self.fileURL)
        }
    }
}
