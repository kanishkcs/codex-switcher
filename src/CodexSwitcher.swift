import Cocoa
import Foundation

// MARK: - Models

struct AccountProfile: Codable, Equatable {
    var id: String
    var label: String
    var fileName: String
}

struct SwitcherState: Codable {
    var accounts: [AccountProfile]
    var activeAccountId: String?
    var autoRestartApp: Bool
    var showLabelInMenuBar: Bool

    enum CodingKeys: String, CodingKey {
        case accounts
        case activeAccountId
        case autoRestartApp
        case showLabelInMenuBar
        // Legacy v1.0.0 keys for seamless migration
        case activeSlot
        case labels
    }

    init(
        accounts: [AccountProfile] = [],
        activeAccountId: String? = nil,
        autoRestartApp: Bool = true,
        showLabelInMenuBar: Bool = true
    ) {
        self.accounts = accounts
        self.activeAccountId = activeAccountId
        self.autoRestartApp = autoRestartApp
        self.showLabelInMenuBar = showLabelInMenuBar
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.autoRestartApp = (try? c.decode(Bool.self, forKey: .autoRestartApp)) ?? true
        self.showLabelInMenuBar = (try? c.decode(Bool.self, forKey: .showLabelInMenuBar)) ?? true

        if let decodedAccounts = try? c.decode([AccountProfile].self, forKey: .accounts) {
            self.accounts = decodedAccounts
            self.activeAccountId = try? c.decodeIfPresent(String.self, forKey: .activeAccountId)
        } else {
            // Migrate v1.0.0 state format
            let legacyLabels = (try? c.decode([String: String].self, forKey: .labels)) ?? [:]
            let legacySlot = try? c.decodeIfPresent(String.self, forKey: .activeSlot)
            var migrated: [AccountProfile] = []
            for idx in 1...2 {
                let key = "account\(idx)"
                let label = legacyLabels[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
                migrated.append(AccountProfile(
                    id: key,
                    label: (label?.isEmpty == false) ? label! : "Account \(idx)",
                    fileName: "\(key).json"
                ))
            }
            self.accounts = migrated
            self.activeAccountId = legacySlot
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(accounts, forKey: .accounts)
        try c.encodeIfPresent(activeAccountId, forKey: .activeAccountId)
        try c.encode(autoRestartApp, forKey: .autoRestartApp)
        try c.encode(showLabelInMenuBar, forKey: .showLabelInMenuBar)
    }
}

struct AuthIdentity: Equatable {
    var loginOwnerId: String?
    var accountId: String?
    var email: String?
    var planType: String?
    var authMode: String?

    var uniqueKey: String? {
        if let owner = loginOwnerId, !owner.isEmpty {
            return "owner:\(owner)|acct:\(accountId ?? "")"
        }
        if let email = email, !email.isEmpty {
            return "email:\(email.lowercased())|acct:\(accountId ?? "")"
        }
        if let acct = accountId, !acct.isEmpty {
            return "acct:\(acct)"
        }
        if authMode == "apikey" {
            return "apikey"
        }
        return nil
    }

    var displaySubtitle: String {
        var parts: [String] = []
        if let email = email, !email.isEmpty {
            parts.append(email)
        } else if authMode == "apikey" {
            parts.append("API Key")
        }
        if let plan = planType, !plan.isEmpty {
            parts.append(plan)
        }
        if parts.isEmpty, let acct = accountId, !acct.isEmpty {
            parts.append(String(acct.prefix(8)) + "…")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Auth & Storage Manager

final class CodexAccountManager {
    let fileManager = FileManager.default
    let homeDir: URL
    let codexDir: URL
    let activeAuthURL: URL
    let configTomlURL: URL
    let switcherDir: URL
    let profilesDir: URL
    let stateURL: URL
    let launchAgentURL: URL

    let desktopBundleIds = ["com.openai.codex"]
    let desktopAppPaths = [
        "/Applications/ChatGPT.app",
        "/Applications/Codex.app"
    ]
    let launchAgentLabel = "io.github.codex-switcher"

    var state: SwitcherState

    init() {
        self.homeDir = fileManager.homeDirectoryForCurrentUser
        self.codexDir = homeDir.appendingPathComponent(".codex", isDirectory: true)
        self.activeAuthURL = codexDir.appendingPathComponent("auth.json")
        self.configTomlURL = codexDir.appendingPathComponent("config.toml")
        self.switcherDir = codexDir.appendingPathComponent("switcher", isDirectory: true)
        self.profilesDir = switcherDir.appendingPathComponent("profiles", isDirectory: true)
        self.stateURL = switcherDir.appendingPathComponent("state.json")
        self.launchAgentURL = homeDir
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(launchAgentLabel).plist")

        try? fileManager.createDirectory(at: switcherDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fileManager.createDirectory(at: profilesDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        if let data = try? Data(contentsOf: stateURL),
           let loaded = try? JSONDecoder().decode(SwitcherState.self, from: data) {
            self.state = loaded
        } else {
            self.state = SwitcherState()
        }

        reconcileProfilesOnDisk()
        bootstrapFirstRunIfNeeded()
        saveState()
    }

    private func reconcileProfilesOnDisk() {
        // Keep only entries whose files exist, except if migrating legacy account1/account2
        state.accounts = state.accounts.filter { hasProfileFile($0) }

        // Pick up any orphaned .json profile files in profilesDir
        if let files = try? fileManager.contentsOfDirectory(atPath: profilesDir.path) {
            let sortedFiles = files.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.sorted()
            for file in sortedFiles {
                if !state.accounts.contains(where: { $0.fileName == file }) {
                    let base = String(file.dropLast(5))
                    let pretty = base == "account1" ? "Account 1" : (base == "account2" ? "Account 2" : base)
                    state.accounts.append(AccountProfile(id: base, label: pretty, fileName: file))
                }
            }
        }
    }

    private func bootstrapFirstRunIfNeeded() {
        if state.accounts.isEmpty, fileManager.fileExists(atPath: activeAuthURL.path) {
            _ = addAccountFromActiveAuth(label: "Account 1")
            ensureFileAuthStoreConfig()
        }
    }

    func profileURL(for account: AccountProfile) -> URL {
        profilesDir.appendingPathComponent(account.fileName)
    }

    func hasProfileFile(_ account: AccountProfile) -> Bool {
        fileManager.fileExists(atPath: profileURL(for: account).path)
    }

    func account(withId id: String?) -> AccountProfile? {
        guard let id = id else { return nil }
        return state.accounts.first(where: { $0.id == id })
    }

    func nextDefaultLabel() -> String {
        var idx = state.accounts.count + 1
        let existing = Set(state.accounts.map { $0.label.lowercased() })
        while existing.contains("account \(idx)") {
            idx += 1
        }
        return "Account \(idx)"
    }

    func makeNewAccountProfile(label: String) -> AccountProfile {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel = trimmed.isEmpty ? nextDefaultLabel() : trimmed
        let slug = finalLabel.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let prefix = slug.isEmpty ? "account" : String(slug.prefix(20))
        let uniqueSuffix = String(UUID().uuidString.prefix(6)).lowercased()
        let id = "\(prefix)-\(uniqueSuffix)"
        return AccountProfile(id: id, label: finalLabel, fileName: "\(id).json")
    }

    func saveState() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        _ = writeAtomic(data: data, to: stateURL, permissions: 0o600)
    }

    @discardableResult
    func writeAtomic(data: Data, to destination: URL, permissions: Int = 0o600) -> Bool {
        let parent = destination.deletingLastPathComponent()
        try? fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let tmpURL = parent.appendingPathComponent(".\(destination.lastPathComponent).tmp.\(UUID().uuidString)")

        let created = fileManager.createFile(
            atPath: tmpURL.path,
            contents: data,
            attributes: [.posixPermissions: permissions]
        )
        guard created else { return false }

        if Darwin.rename(tmpURL.path, destination.path) != 0 {
            try? fileManager.removeItem(at: tmpURL)
            return false
        }
        chmod(destination.path, mode_t(permissions))
        return true
    }

    func parseIdentity(from data: Data) -> AuthIdentity? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        var id = AuthIdentity()
        id.authMode = root["auth_mode"] as? String

        if let tokens = root["tokens"] as? [String: Any] {
            id.accountId = tokens["account_id"] as? String
            id.loginOwnerId = tokens["login_owner_id"] as? String

            if let idToken = tokens["id_token"] as? String {
                let parts = idToken.split(separator: ".")
                if parts.count >= 2 {
                    var b64 = String(parts[1])
                        .replacingOccurrences(of: "-", with: "+")
                        .replacingOccurrences(of: "_", with: "/")
                    let rem = b64.count % 4
                    if rem != 0 {
                        b64 += String(repeating: "=", count: 4 - rem)
                    }
                    if let payloadData = Data(base64Encoded: b64),
                       let claims = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] {
                        id.email = claims["email"] as? String
                        if let authClaim = claims["https://api.openai.com/auth"] as? [String: Any] {
                            id.planType = authClaim["chatgpt_plan_type"] as? String
                            if id.accountId == nil {
                                id.accountId = authClaim["chatgpt_account_id"] as? String
                            }
                        }
                    }
                }
            }
        }
        return id
    }

    func identity(for account: AccountProfile) -> AuthIdentity? {
        guard let data = try? Data(contentsOf: profileURL(for: account)) else { return nil }
        return parseIdentity(from: data)
    }

    func activeIdentity() -> AuthIdentity? {
        guard let data = try? Data(contentsOf: activeAuthURL) else { return nil }
        return parseIdentity(from: data)
    }

    func detectActiveAccount() -> AccountProfile? {
        guard let activeData = try? Data(contentsOf: activeAuthURL),
              let activeId = parseIdentity(from: activeData) else {
            return nil
        }

        if let activeKey = activeId.uniqueKey {
            for account in state.accounts {
                if let acctId = identity(for: account), acctId.uniqueKey == activeKey {
                    return account
                }
            }
        }

        for account in state.accounts {
            if let acctData = try? Data(contentsOf: profileURL(for: account)), acctData == activeData {
                return account
            }
        }

        return nil
    }

    func index(of account: AccountProfile) -> Int? {
        state.accounts.firstIndex(where: { $0.id == account.id })
    }

    func nextAccount(after current: AccountProfile?) -> AccountProfile? {
        guard state.accounts.count >= 2 else { return nil }
        guard let current = current, let idx = index(of: current) else {
            return state.accounts.first
        }
        let nextIdx = (idx + 1) % state.accounts.count
        return state.accounts[nextIdx]
    }

    /// Saves the currently active ~/.codex/auth.json back to its matching profile
    /// so rotated OAuth refresh tokens are never lost when switching away.
    func syncActiveAuthBackToMatchingProfile() {
        guard let activeData = try? Data(contentsOf: activeAuthURL),
              let activeId = parseIdentity(from: activeData),
              let matched = detectActiveAccount() else {
            return
        }

        if let existingId = identity(for: matched),
           let k1 = existingId.uniqueKey,
           let k2 = activeId.uniqueKey,
           k1 != k2 {
            return
        }

        let targetURL = profileURL(for: matched)
        if let existingData = try? Data(contentsOf: targetURL), existingData == activeData {
            return
        }

        if writeAtomic(data: activeData, to: targetURL, permissions: 0o600) {
            if state.activeAccountId != matched.id {
                state.activeAccountId = matched.id
                saveState()
            }
        }
    }

    func ensureFileAuthStoreConfig() {
        guard let existing = try? String(contentsOf: configTomlURL, encoding: .utf8) else {
            let initial = "cli_auth_credentials_store = \"file\"\n"
            _ = writeAtomic(data: Data(initial.utf8), to: configTomlURL, permissions: 0o600)
            return
        }
        if !existing.contains("cli_auth_credentials_store") {
            let updated = "cli_auth_credentials_store = \"file\"\n" + existing.trimmingCharacters(in: CharacterSet(charactersIn: "\n")) + "\n"
            _ = writeAtomic(data: Data(updated.utf8), to: configTomlURL, permissions: 0o600)
        }
    }

    enum SwitchResult {
        case success(account: AccountProfile, restartedApp: Bool, subtitle: String)
        case failure(String)
    }

    func switchTo(accountId: String, completion: @escaping (SwitchResult) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            self.syncActiveAuthBackToMatchingProfile()

            guard let target = self.account(withId: accountId) else {
                DispatchQueue.main.async {
                    completion(.failure("Selected account no longer exists."))
                }
                return
            }

            let targetURL = self.profileURL(for: target)
            guard let targetData = try? Data(contentsOf: targetURL),
                  let targetId = self.parseIdentity(from: targetData) else {
                DispatchQueue.main.async {
                    completion(.failure("Profile for \(target.label) is missing or invalid."))
                }
                return
            }

            self.ensureFileAuthStoreConfig()

            guard self.writeAtomic(data: targetData, to: self.activeAuthURL, permissions: 0o600) else {
                DispatchQueue.main.async {
                    completion(.failure("Failed to write ~/.codex/auth.json."))
                }
                return
            }

            self.state.activeAccountId = target.id
            self.saveState()

            var restarted = false
            if self.state.autoRestartApp {
                restarted = self.restartCodexAppIfRunning()
            }

            let subtitle = targetId.displaySubtitle
            DispatchQueue.main.async {
                completion(.success(account: target, restartedApp: restarted, subtitle: subtitle))
            }
        }
    }

    @discardableResult
    func restartCodexAppIfRunning() -> Bool {
        var runningApps: [NSRunningApplication] = []
        for bundleId in desktopBundleIds {
            runningApps.append(contentsOf: NSRunningApplication.runningApplications(withBundleIdentifier: bundleId))
        }
        guard !runningApps.isEmpty else { return false }

        let relaunchURL = runningApps.first?.bundleURL ?? desktopAppPaths
            .map { URL(fileURLWithPath: $0) }
            .first { fileManager.fileExists(atPath: $0.path) }

        for app in runningApps {
            app.terminate()
        }

        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            if runningApps.allSatisfy({ $0.isTerminated }) { break }
            Thread.sleep(forTimeInterval: 0.15)
        }

        for app in runningApps where !app.isTerminated {
            app.forceTerminate()
        }

        Thread.sleep(forTimeInterval: 0.6)

        guard let appURL = relaunchURL, fileManager.fileExists(atPath: appURL.path) else {
            return false
        }

        let sema = DispatchSemaphore(value: 0)
        var launched = false
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { app, _ in
            launched = (app != nil)
            sema.signal()
        }
        _ = sema.wait(timeout: .now() + 5.0)
        return launched
    }

    func findDuplicateAccount(for newIdentity: AuthIdentity, excludingAccountId: String? = nil) -> AccountProfile? {
        guard let newKey = newIdentity.uniqueKey else { return nil }
        for acct in state.accounts where acct.id != excludingAccountId {
            if let existingKey = identity(for: acct)?.uniqueKey, existingKey == newKey {
                return acct
            }
        }
        return nil
    }

    func addAccountFromActiveAuth(label: String) -> Result<(AccountProfile, AuthIdentity), NSError> {
        guard let data = try? Data(contentsOf: activeAuthURL),
              let id = parseIdentity(from: data) else {
            return .failure(NSError(domain: "CodexSwitcher", code: 1, userInfo: [NSLocalizedDescriptionKey: "No valid ~/.codex/auth.json found."]))
        }
        if let dup = findDuplicateAccount(for: id) {
            return .failure(NSError(domain: "CodexSwitcher", code: 3, userInfo: [NSLocalizedDescriptionKey: "This login is already saved as '\(dup.label)'."]))
        }
        let profile = makeNewAccountProfile(label: label)
        guard writeAtomic(data: data, to: profileURL(for: profile), permissions: 0o600) else {
            return .failure(NSError(domain: "CodexSwitcher", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not write profile file."]))
        }
        ensureFileAuthStoreConfig()
        state.accounts.append(profile)
        state.activeAccountId = profile.id
        saveState()
        return .success((profile, id))
    }

    func overwriteAccountWithActiveAuth(accountId: String) -> Result<(AccountProfile, AuthIdentity), NSError> {
        guard let idx = state.accounts.firstIndex(where: { $0.id == accountId }) else {
            return .failure(NSError(domain: "CodexSwitcher", code: 4, userInfo: [NSLocalizedDescriptionKey: "Account not found."]))
        }
        guard let data = try? Data(contentsOf: activeAuthURL),
              let id = parseIdentity(from: data) else {
            return .failure(NSError(domain: "CodexSwitcher", code: 1, userInfo: [NSLocalizedDescriptionKey: "No valid ~/.codex/auth.json found."]))
        }
        let profile = state.accounts[idx]
        guard writeAtomic(data: data, to: profileURL(for: profile), permissions: 0o600) else {
            return .failure(NSError(domain: "CodexSwitcher", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not write profile file."]))
        }
        ensureFileAuthStoreConfig()
        state.activeAccountId = profile.id
        saveState()
        return .success((profile, id))
    }

    func renameAccount(accountId: String, to newLabel: String) {
        guard let idx = state.accounts.firstIndex(where: { $0.id == accountId }) else { return }
        let trimmed = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        state.accounts[idx].label = trimmed
        saveState()
    }

    func moveAccount(accountId: String, offset: Int) {
        guard let idx = state.accounts.firstIndex(where: { $0.id == accountId }) else { return }
        let dest = idx + offset
        guard dest >= 0, dest < state.accounts.count else { return }
        let item = state.accounts.remove(at: idx)
        state.accounts.insert(item, at: dest)
        saveState()
    }

    func removeAccount(accountId: String) {
        guard let idx = state.accounts.firstIndex(where: { $0.id == accountId }) else { return }
        let removed = state.accounts.remove(at: idx)
        try? fileManager.removeItem(at: profileURL(for: removed))
        if state.activeAccountId == accountId {
            state.activeAccountId = detectActiveAccount()?.id
        }
        saveState()
    }

    func resolveCodexCLIPath() -> String? {
        let candidates = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            homeDir.appendingPathComponent(".npm-global/bin/codex").path
        ]
        for path in candidates where fileManager.isExecutableFile(atPath: path) {
            return path
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["which", "codex"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus == 0 {
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let path = out, !path.isEmpty, fileManager.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    // MARK: - LaunchAgent

    func isLaunchAtLoginEnabled() -> Bool {
        fileManager.fileExists(atPath: launchAgentURL.path)
    }

    func setLaunchAtLogin(enabled: Bool) {
        if enabled {
            guard let execPath = Bundle.main.executablePath else { return }
            let plist: [String: Any] = [
                "Label": launchAgentLabel,
                "ProgramArguments": [execPath],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? fileManager.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                _ = writeAtomic(data: data, to: launchAgentURL, permissions: 0o644)
                runLaunchctl(["bootstrap", "gui/\(getuid())", launchAgentURL.path])
            }
        } else {
            runLaunchctl(["bootout", "gui/\(getuid())/\(launchAgentLabel)"])
            try? fileManager.removeItem(at: launchAgentURL)
        }
    }

    private func runLaunchctl(_ args: [String]) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = args
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
    }
}

// MARK: - AppDelegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let manager = CodexAccountManager()
    private var statusItem: NSStatusItem!
    private var syncTimer: Timer?
    private var isSwitching = false
    private var activeLoginProcess: Process?
    private var activeLoginTargetLabel: String?
    private var activeLoginTempDir: URL?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusBarClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        manager.syncActiveAuthBackToMatchingProfile()
        updateStatusBarAppearance()

        syncTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            self?.manager.syncActiveAuthBackToMatchingProfile()
            self?.updateStatusBarAppearance()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        activeLoginProcess?.terminate()
        if let dir = activeLoginTempDir {
            try? FileManager.default.removeItem(at: dir)
        }
        manager.syncActiveAuthBackToMatchingProfile()
    }

    // MARK: - Status Bar UI

    private func shortMenuBarText(for account: AccountProfile, index: Int) -> String {
        if manager.state.showLabelInMenuBar {
            let trimmed = account.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "Account \(index + 1)" {
                return " Acc \(index + 1)"
            }
            let maxLen = 14
            if trimmed.count > maxLen {
                return " " + String(trimmed.prefix(maxLen - 1)) + "…"
            }
            return " \(trimmed)"
        }
        return " Acc \(index + 1)"
    }

    private func updateStatusBarAppearance() {
        DispatchQueue.main.async {
            guard let button = self.statusItem.button else { return }

            let activeAccount = self.manager.detectActiveAccount()
            let activeId = self.manager.activeIdentity()

            if let image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "Codex Switcher") {
                image.isTemplate = true
                let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
                button.image = image.withSymbolConfiguration(config)
                button.imagePosition = .imageLeading
            }

            if self.isSwitching {
                button.title = " Switching…"
            } else if self.activeLoginProcess != nil {
                button.title = " Login…"
            } else if let acct = activeAccount, let idx = self.manager.index(of: acct) {
                button.title = self.shortMenuBarText(for: acct, index: idx)
            } else if activeId != nil {
                button.title = " Unsaved"
            } else {
                button.title = " Out"
            }

            if let acct = activeAccount {
                let sub = activeId?.displaySubtitle ?? ""
                let detail = sub.isEmpty ? acct.label : "\(acct.label) (\(sub))"
                button.toolTip = "Codex Switcher — \(detail)\nClick for menu · ⌥Click to cycle accounts"
            } else {
                button.toolTip = "Codex Switcher\nClick for menu"
            }
        }
    }

    @objc private func statusBarClicked(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.modifierFlags.contains(.option) {
            quickCycle()
            return
        }

        manager.syncActiveAuthBackToMatchingProfile()
        updateStatusBarAppearance()

        let menu = buildMenu()
        menu.delegate = self
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        statusItem.menu = nil
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let activeAccount = manager.detectActiveAccount()
        let activeId = manager.activeIdentity()

        let headerText: String
        if let acct = activeAccount {
            let sub = activeId?.displaySubtitle ?? ""
            headerText = sub.isEmpty ? "Active: \(acct.label)" : "Active: \(acct.label) (\(sub))"
        } else if let id = activeId {
            let sub = id.displaySubtitle
            headerText = sub.isEmpty ? "Active: Unsaved Login" : "Active: Unsaved (\(sub))"
        } else {
            headerText = "Active: Not Logged In"
        }
        let headerItem = NSMenuItem(title: headerText, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        // Primary 1-Click Action
        if activeLoginProcess != nil, let label = activeLoginTargetLabel {
            let waitItem = NSMenuItem(title: "Waiting for browser login (\(label))…", action: nil, keyEquivalent: "")
            waitItem.isEnabled = false
            menu.addItem(waitItem)

            let cancelItem = NSMenuItem(title: "Cancel Browser Login", action: #selector(cancelBrowserLogin), keyEquivalent: "")
            cancelItem.target = self
            menu.addItem(cancelItem)
        } else if let next = manager.nextAccount(after: activeAccount) {
            let nextSub = manager.identity(for: next)?.displaySubtitle ?? ""
            let title = nextSub.isEmpty
                ? "Switch to Next: \(next.label)"
                : "Switch to Next: \(next.label) (\(nextSub))"
            let switchItem = NSMenuItem(title: title, action: #selector(quickCycleAction), keyEquivalent: "s")
            switchItem.target = self
            switchItem.isEnabled = !isSwitching
            menu.addItem(switchItem)
        } else if manager.state.accounts.count <= 1 {
            let addItem = NSMenuItem(title: "+ Add Another Account (Browser Login)…", action: #selector(addNewAccountViaBrowser), keyEquivalent: "n")
            addItem.target = self
            menu.addItem(addItem)
        }

        menu.addItem(.separator())

        // Account List (1-click switching across N accounts)
        if manager.state.accounts.isEmpty {
            let emptyItem = NSMenuItem(title: "No saved accounts yet", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            for (idx, account) in manager.state.accounts.enumerated() {
                let sub = manager.identity(for: account)?.displaySubtitle ?? ""
                let title = sub.isEmpty ? account.label : "\(account.label) — \(sub)"
                let key = idx < 9 ? "\(idx + 1)" : ""
                let item = NSMenuItem(title: title, action: #selector(accountItemClicked(_:)), keyEquivalent: key)
                item.target = self
                item.representedObject = account.id
                item.state = (activeAccount?.id == account.id) ? .on : .off
                item.isEnabled = !isSwitching
                menu.addItem(item)
            }
        }

        let addMoreItem = NSMenuItem(title: "+ Add Account…", action: #selector(addNewAccountViaBrowser), keyEquivalent: "+")
        addMoreItem.target = self
        addMoreItem.isEnabled = (activeLoginProcess == nil && !isSwitching)
        menu.addItem(addMoreItem)

        menu.addItem(.separator())

        let autoRestartItem = NSMenuItem(
            title: "Auto-Restart ChatGPT / Codex App",
            action: #selector(toggleAutoRestart),
            keyEquivalent: ""
        )
        autoRestartItem.target = self
        autoRestartItem.state = manager.state.autoRestartApp ? .on : .off
        menu.addItem(autoRestartItem)

        let restartNowItem = NSMenuItem(
            title: "Restart ChatGPT / Codex App Now",
            action: #selector(restartCodexNow),
            keyEquivalent: "r"
        )
        restartNowItem.target = self
        menu.addItem(restartNowItem)

        // Manage Accounts Submenu
        let manageMenu = NSMenu()
        for (idx, account) in manager.state.accounts.enumerated() {
            let acctSubmenu = NSMenu()

            let renameItem = NSMenuItem(title: "Rename…", action: #selector(renameAccountAction(_:)), keyEquivalent: "")
            renameItem.target = self
            renameItem.representedObject = account.id
            acctSubmenu.addItem(renameItem)

            let reloginItem = NSMenuItem(title: "Re-login via Browser…", action: #selector(reloginAccountAction(_:)), keyEquivalent: "")
            reloginItem.target = self
            reloginItem.representedObject = account.id
            reloginItem.isEnabled = (activeLoginProcess == nil)
            acctSubmenu.addItem(reloginItem)

            let overwriteItem = NSMenuItem(title: "Overwrite with Active ~/.codex/auth.json", action: #selector(overwriteAccountAction(_:)), keyEquivalent: "")
            overwriteItem.target = self
            overwriteItem.representedObject = account.id
            acctSubmenu.addItem(overwriteItem)

            if manager.state.accounts.count > 1 {
                acctSubmenu.addItem(.separator())
                let upItem = NSMenuItem(title: "Move Up", action: #selector(moveAccountUpAction(_:)), keyEquivalent: "")
                upItem.target = self
                upItem.representedObject = account.id
                upItem.isEnabled = (idx > 0)
                acctSubmenu.addItem(upItem)

                let downItem = NSMenuItem(title: "Move Down", action: #selector(moveAccountDownAction(_:)), keyEquivalent: "")
                downItem.target = self
                downItem.representedObject = account.id
                downItem.isEnabled = (idx < manager.state.accounts.count - 1)
                acctSubmenu.addItem(downItem)
            }

            acctSubmenu.addItem(.separator())
            let removeItem = NSMenuItem(title: "Remove Account…", action: #selector(removeAccountAction(_:)), keyEquivalent: "")
            removeItem.target = self
            removeItem.representedObject = account.id
            acctSubmenu.addItem(removeItem)

            let rootItem = NSMenuItem(title: account.label, action: nil, keyEquivalent: "")
            rootItem.submenu = acctSubmenu
            manageMenu.addItem(rootItem)
        }

        if !manager.state.accounts.isEmpty {
            manageMenu.addItem(.separator())
        }

        let captureNewItem = NSMenuItem(
            title: "Save Active ~/.codex/auth.json as New Account…",
            action: #selector(captureActiveAsNewAction),
            keyEquivalent: ""
        )
        captureNewItem.target = self
        manageMenu.addItem(captureNewItem)

        let manageRoot = NSMenuItem(title: "Manage Accounts", action: nil, keyEquivalent: "")
        manageRoot.submenu = manageMenu
        menu.addItem(manageRoot)

        // Settings Submenu
        let settingsMenu = NSMenu()
        let showNameItem = NSMenuItem(
            title: "Show Account Name in Menu Bar",
            action: #selector(toggleShowLabelInMenuBar),
            keyEquivalent: ""
        )
        showNameItem.target = self
        showNameItem.state = manager.state.showLabelInMenuBar ? .on : .off
        settingsMenu.addItem(showNameItem)

        let loginLaunchItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginLaunchItem.target = self
        loginLaunchItem.state = manager.isLaunchAtLoginEnabled() ? .on : .off
        settingsMenu.addItem(loginLaunchItem)

        let openDirItem = NSMenuItem(
            title: "Open Switcher Folder in Finder",
            action: #selector(openSwitcherFolder),
            keyEquivalent: ""
        )
        openDirItem.target = self
        settingsMenu.addItem(openDirItem)

        let settingsRoot = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        settingsRoot.submenu = settingsMenu
        menu.addItem(settingsRoot)

        menu.addItem(.separator())

        let hintItem = NSMenuItem(title: "Tip: ⌥Click menu bar icon to cycle accounts", action: nil, keyEquivalent: "")
        hintItem.isEnabled = false
        menu.addItem(hintItem)

        let quitItem = NSMenuItem(title: "Quit Codex Switcher", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    // MARK: - Actions

    @objc private func quickCycleAction() {
        quickCycle()
    }

    private func quickCycle() {
        guard !isSwitching else { return }
        manager.syncActiveAuthBackToMatchingProfile()

        let current = manager.detectActiveAccount() ?? manager.account(withId: manager.state.activeAccountId)
        guard let next = manager.nextAccount(after: current) else {
            addNewAccountViaBrowser()
            return
        }
        performSwitch(to: next.id)
    }

    @objc private func accountItemClicked(_ sender: NSMenuItem) {
        guard let accountId = sender.representedObject as? String,
              let target = manager.account(withId: accountId) else { return }

        if manager.detectActiveAccount()?.id == target.id {
            manager.syncActiveAuthBackToMatchingProfile()
            let sub = manager.identity(for: target)?.displaySubtitle ?? ""
            notify(
                title: "Codex Switcher",
                message: "\(target.label) is already active" + (sub.isEmpty ? "" : " (\(sub))")
            )
            return
        }

        performSwitch(to: target.id)
    }

    private func performSwitch(to accountId: String) {
        guard !isSwitching else { return }
        isSwitching = true
        updateStatusBarAppearance()

        manager.switchTo(accountId: accountId) { [weak self] result in
            guard let self = self else { return }
            self.isSwitching = false
            self.updateStatusBarAppearance()

            switch result {
            case .success(let account, let restarted, let subtitle):
                let acctText = subtitle.isEmpty ? account.label : "\(account.label) (\(subtitle))"
                let msg = restarted
                    ? "Switched to \(acctText) and restarted ChatGPT / Codex."
                    : "Switched to \(acctText). Restart Codex or start a new CLI session to use it."
                self.notify(title: "Codex Switcher", message: msg)
            case .failure(let errorMsg):
                self.notify(title: "Codex Switcher Error", message: errorMsg)
            }
        }
    }

    @objc private func addNewAccountViaBrowser() {
        guard activeLoginProcess == nil else {
            notify(title: "Codex Switcher", message: "A browser login is already in progress.")
            return
        }

        if let label = promptForLabel(
            title: "Add Codex Account",
            message: "Name this account (e.g. Work, Personal, Alt #3):",
            defaultValue: manager.nextDefaultLabel(),
            actionTitle: "Login in Browser"
        ) {
            startBrowserLogin(mode: .newAccount(label: label))
        }
    }

    @objc private func reloginAccountAction(_ sender: NSMenuItem) {
        guard let accountId = sender.representedObject as? String,
              let account = manager.account(withId: accountId) else { return }
        startBrowserLogin(mode: .existingAccount(account))
    }

    private enum BrowserLoginMode {
        case newAccount(label: String)
        case existingAccount(AccountProfile)

        var displayLabel: String {
            switch self {
            case .newAccount(let label): return label
            case .existingAccount(let acct): return acct.label
            }
        }

        var existingId: String? {
            switch self {
            case .newAccount: return nil
            case .existingAccount(let acct): return acct.id
            }
        }
    }

    private func startBrowserLogin(mode: BrowserLoginMode) {
        guard activeLoginProcess == nil else {
            notify(title: "Codex Switcher", message: "A browser login is already in progress.")
            return
        }
        guard let codexPath = manager.resolveCodexCLIPath() else {
            notify(title: "Codex Switcher Error", message: "Could not find Codex CLI binary. Install ChatGPT desktop app or Codex CLI.")
            return
        }

        manager.syncActiveAuthBackToMatchingProfile()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-login-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            notify(title: "Codex Switcher Error", message: "Failed to create temporary login directory.")
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: codexPath)
        process.arguments = ["-c", "cli_auth_credentials_store=\"file\"", "login"]
        var env = ProcessInfo.processInfo.environment
        env["CODEX_HOME"] = tempDir.path
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let label = mode.displayLabel
        activeLoginProcess = process
        activeLoginTargetLabel = label
        activeLoginTempDir = tempDir
        updateStatusBarAppearance()

        notify(
            title: "Codex Switcher — \(label)",
            message: "Browser opened for \(label). Use an incognito/private window or account chooser if auto-logged into another account."
        )

        process.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let capturedTemp = tempDir

                self.activeLoginProcess = nil
                self.activeLoginTargetLabel = nil
                self.activeLoginTempDir = nil

                defer {
                    try? FileManager.default.removeItem(at: capturedTemp)
                    self.updateStatusBarAppearance()
                }

                let tempAuth = capturedTemp.appendingPathComponent("auth.json")
                guard proc.terminationStatus == 0,
                      let data = try? Data(contentsOf: tempAuth),
                      let newId = self.manager.parseIdentity(from: data) else {
                    if proc.terminationReason != .uncaughtSignal {
                        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let msg = errText.isEmpty ? "Browser login did not complete." : String(errText.prefix(160))
                        self.notify(title: "Codex Login Cancelled/Failed", message: msg)
                    }
                    return
                }

                if let dup = self.manager.findDuplicateAccount(for: newId, excludingAccountId: mode.existingId) {
                    self.showSameAccountWarning(targetLabel: label, existingLabel: dup.label, email: newId.email)
                    return
                }

                let savedProfile: AccountProfile
                switch mode {
                case .newAccount(let name):
                    let profile = self.manager.makeNewAccountProfile(label: name)
                    guard self.manager.writeAtomic(data: data, to: self.manager.profileURL(for: profile), permissions: 0o600) else {
                        self.notify(title: "Codex Switcher Error", message: "Login succeeded, but failed to save profile.")
                        return
                    }
                    self.manager.state.accounts.append(profile)
                    self.manager.saveState()
                    savedProfile = profile
                case .existingAccount(let existing):
                    guard self.manager.writeAtomic(data: data, to: self.manager.profileURL(for: existing), permissions: 0o600) else {
                        self.notify(title: "Codex Switcher Error", message: "Login succeeded, but failed to update profile.")
                        return
                    }
                    savedProfile = existing
                }

                let sub = newId.displaySubtitle
                let detail = sub.isEmpty ? savedProfile.label : "\(savedProfile.label) (\(sub))"
                self.notify(title: "Codex Switcher", message: "Saved \(detail)! Click it in the menu bar to switch.")
            }
        }

        do {
            try process.run()
        } catch {
            activeLoginProcess = nil
            activeLoginTargetLabel = nil
            activeLoginTempDir = nil
            try? FileManager.default.removeItem(at: tempDir)
            updateStatusBarAppearance()
            notify(title: "Codex Switcher Error", message: "Failed to launch codex login: \(error.localizedDescription)")
        }
    }

    private func showSameAccountWarning(targetLabel: String, existingLabel: String, email: String?) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Same Account Detected"
        let who = email ?? "that OpenAI account"
        alert.informativeText = "Browser login returned \(who), which is already saved as '\(existingLabel)'.\n\nTip: Sign out on chatgpt.com in your browser (or use an incognito window / account chooser) and try adding '\(targetLabel)' again."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @objc private func cancelBrowserLogin() {
        activeLoginProcess?.terminate()
        activeLoginProcess = nil
        activeLoginTargetLabel = nil
        if let dir = activeLoginTempDir {
            try? FileManager.default.removeItem(at: dir)
            activeLoginTempDir = nil
        }
        updateStatusBarAppearance()
        notify(title: "Codex Switcher", message: "Cancelled browser login.")
    }

    @objc private func captureActiveAsNewAction() {
        guard let label = promptForLabel(
            title: "Save Active Login",
            message: "Name for the currently active ~/.codex/auth.json:",
            defaultValue: manager.nextDefaultLabel(),
            actionTitle: "Save Account"
        ) else { return }

        switch manager.addAccountFromActiveAuth(label: label) {
        case .success(let (acct, id)):
            updateStatusBarAppearance()
            let sub = id.displaySubtitle
            notify(
                title: "Codex Switcher",
                message: "Saved '\(acct.label)'" + (sub.isEmpty ? "" : " (\(sub))")
            )
        case .failure(let err):
            notify(title: "Codex Switcher Error", message: err.localizedDescription)
        }
    }

    @objc private func overwriteAccountAction(_ sender: NSMenuItem) {
        guard let accountId = sender.representedObject as? String else { return }
        switch manager.overwriteAccountWithActiveAuth(accountId: accountId) {
        case .success(let (acct, id)):
            updateStatusBarAppearance()
            let sub = id.displaySubtitle
            notify(
                title: "Codex Switcher",
                message: "Updated '\(acct.label)'" + (sub.isEmpty ? "" : " (\(sub))")
            )
        case .failure(let err):
            notify(title: "Codex Switcher Error", message: err.localizedDescription)
        }
    }

    @objc private func renameAccountAction(_ sender: NSMenuItem) {
        guard let accountId = sender.representedObject as? String,
              let account = manager.account(withId: accountId) else { return }

        if let newLabel = promptForLabel(
            title: "Rename Account",
            message: "Enter a new label for '\(account.label)':",
            defaultValue: account.label,
            actionTitle: "Save"
        ) {
            manager.renameAccount(accountId: accountId, to: newLabel)
            updateStatusBarAppearance()
        }
    }

    @objc private func moveAccountUpAction(_ sender: NSMenuItem) {
        guard let accountId = sender.representedObject as? String else { return }
        manager.moveAccount(accountId: accountId, offset: -1)
        updateStatusBarAppearance()
    }

    @objc private func moveAccountDownAction(_ sender: NSMenuItem) {
        guard let accountId = sender.representedObject as? String else { return }
        manager.moveAccount(accountId: accountId, offset: 1)
        updateStatusBarAppearance()
    }

    @objc private func removeAccountAction(_ sender: NSMenuItem) {
        guard let accountId = sender.representedObject as? String,
              let account = manager.account(withId: accountId) else { return }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Remove '\(account.label)'?"
        alert.informativeText = "This removes the saved profile from Codex Switcher. Your chat history and active ~/.codex/auth.json are not deleted."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")

        if alert.runModal() == .alertFirstButtonReturn {
            manager.removeAccount(accountId: accountId)
            updateStatusBarAppearance()
            notify(title: "Codex Switcher", message: "Removed '\(account.label)'.")
        }
    }

    private func promptForLabel(title: String, message: String, defaultValue: String, actionTitle: String) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 250, height: 24))
        field.stringValue = defaultValue
        alert.accessoryView = field
        alert.addButton(withTitle: actionTitle)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field

        if alert.runModal() == .alertFirstButtonReturn {
            let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? defaultValue : trimmed
        }
        return nil
    }

    @objc private func toggleAutoRestart() {
        manager.state.autoRestartApp.toggle()
        manager.saveState()
    }

    @objc private func toggleShowLabelInMenuBar() {
        manager.state.showLabelInMenuBar.toggle()
        manager.saveState()
        updateStatusBarAppearance()
    }

    @objc private func restartCodexNow() {
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = self.manager.restartCodexAppIfRunning()
            DispatchQueue.main.async {
                self.notify(
                    title: "Codex Switcher",
                    message: ok ? "Restarted ChatGPT / Codex app." : "ChatGPT / Codex app was not running."
                )
            }
        }
    }

    @objc private func toggleLaunchAtLogin() {
        let next = !manager.isLaunchAtLoginEnabled()
        manager.setLaunchAtLogin(enabled: next)
        notify(
            title: "Codex Switcher",
            message: next ? "Enabled Launch at Login." : "Disabled Launch at Login."
        )
    }

    @objc private func openSwitcherFolder() {
        NSWorkspace.shared.open(manager.switcherDir)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - Notifications

    private func notify(title: String, message: String) {
        let escTitle = title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let escMsg = message.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "display notification \"\(escMsg)\" with title \"\(escTitle)\""
        DispatchQueue.global(qos: .utility).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", script]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try? proc.run()
            proc.waitUntilExit()
        }
    }
}

// MARK: - Entrypoint

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
