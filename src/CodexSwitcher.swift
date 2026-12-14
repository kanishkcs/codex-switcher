import Cocoa
import Foundation

// MARK: - Models

enum AccountSlot: String, Codable, CaseIterable {
    case account1
    case account2

    var other: AccountSlot {
        self == .account1 ? .account2 : .account1
    }

    var defaultLabel: String {
        self == .account1 ? "Account 1" : "Account 2"
    }

    var shortBadge: String {
        self == .account1 ? "1" : "2"
    }

    var fileName: String {
        "\(rawValue).json"
    }
}

struct SwitcherState: Codable {
    var activeSlot: AccountSlot?
    var autoRestartApp: Bool
    var labels: [String: String]

    init(
        activeSlot: AccountSlot? = .account1,
        autoRestartApp: Bool = true,
        labels: [String: String] = [
            AccountSlot.account1.rawValue: "Account 1",
            AccountSlot.account2.rawValue: "Account 2"
        ]
    ) {
        self.activeSlot = activeSlot
        self.autoRestartApp = autoRestartApp
        self.labels = labels
    }

    func label(for slot: AccountSlot) -> String {
        let custom = labels[slot.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (custom?.isEmpty == false) ? custom! : slot.defaultLabel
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
            saveState()
        }

        bootstrapFirstRunIfNeeded()
    }

    private func bootstrapFirstRunIfNeeded() {
        if !hasProfile(.account1), !hasProfile(.account2), fileManager.fileExists(atPath: activeAuthURL.path) {
            syncActiveAuthBackToMatchingProfile()
            ensureFileAuthStoreConfig()
        }
    }

    func profileURL(for slot: AccountSlot) -> URL {
        profilesDir.appendingPathComponent(slot.fileName)
    }

    func hasProfile(_ slot: AccountSlot) -> Bool {
        fileManager.fileExists(atPath: profileURL(for: slot).path)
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

    func identity(for slot: AccountSlot) -> AuthIdentity? {
        guard let data = try? Data(contentsOf: profileURL(for: slot)) else { return nil }
        return parseIdentity(from: data)
    }

    func activeIdentity() -> AuthIdentity? {
        guard let data = try? Data(contentsOf: activeAuthURL) else { return nil }
        return parseIdentity(from: data)
    }

    func detectActiveSlot() -> AccountSlot? {
        guard let activeData = try? Data(contentsOf: activeAuthURL),
              let activeId = parseIdentity(from: activeData) else {
            return nil
        }

        if let activeKey = activeId.uniqueKey {
            for slot in AccountSlot.allCases {
                if let slotId = identity(for: slot), slotId.uniqueKey == activeKey {
                    return slot
                }
            }
        }

        for slot in AccountSlot.allCases {
            if let slotData = try? Data(contentsOf: profileURL(for: slot)), slotData == activeData {
                return slot
            }
        }

        return nil
    }

    /// Saves the currently active ~/.codex/auth.json back to its matching profile
    /// so rotated OAuth refresh tokens are never lost when switching away.
    func syncActiveAuthBackToMatchingProfile() {
        guard let activeData = try? Data(contentsOf: activeAuthURL),
              let activeId = parseIdentity(from: activeData) else {
            return
        }

        var matchedSlot = detectActiveSlot()
        if matchedSlot == nil, !hasProfile(.account1) {
            matchedSlot = .account1
        }

        guard let slot = matchedSlot else { return }
        if let existingId = identity(for: slot),
           let k1 = existingId.uniqueKey,
           let k2 = activeId.uniqueKey,
           k1 != k2 {
            return
        }

        let targetURL = profileURL(for: slot)
        if let existingData = try? Data(contentsOf: targetURL), existingData == activeData {
            return
        }

        if writeAtomic(data: activeData, to: targetURL, permissions: 0o600) {
            if state.activeSlot != slot {
                state.activeSlot = slot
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
        case success(restartedApp: Bool, subtitle: String)
        case failure(String)
    }

    func switchTo(slot: AccountSlot, completion: @escaping (SwitchResult) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            self.syncActiveAuthBackToMatchingProfile()

            let targetURL = self.profileURL(for: slot)
            guard let targetData = try? Data(contentsOf: targetURL),
                  let targetId = self.parseIdentity(from: targetData) else {
                DispatchQueue.main.async {
                    completion(.failure("Profile for \(self.state.label(for: slot)) is missing or invalid."))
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

            self.state.activeSlot = slot
            self.saveState()

            var restarted = false
            if self.state.autoRestartApp {
                restarted = self.restartCodexAppIfRunning()
            }

            let subtitle = targetId.displaySubtitle
            DispatchQueue.main.async {
                completion(.success(restartedApp: restarted, subtitle: subtitle))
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

        // Allow bundled codex app-server child processes to exit cleanly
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

    func captureCurrentAuth(into slot: AccountSlot) -> Result<AuthIdentity, NSError> {
        guard let data = try? Data(contentsOf: activeAuthURL),
              let id = parseIdentity(from: data) else {
            return .failure(NSError(domain: "CodexSwitcher", code: 1, userInfo: [NSLocalizedDescriptionKey: "No valid ~/.codex/auth.json found."]))
        }
        guard writeAtomic(data: data, to: profileURL(for: slot), permissions: 0o600) else {
            return .failure(NSError(domain: "CodexSwitcher", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not write profile file."]))
        }
        ensureFileAuthStoreConfig()
        state.activeSlot = slot
        saveState()
        return .success(id)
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
    private var activeLoginSlot: AccountSlot?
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

    private func updateStatusBarAppearance() {
        DispatchQueue.main.async {
            guard let button = self.statusItem.button else { return }

            let activeSlot = self.manager.detectActiveSlot()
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
            } else if let slot = activeSlot {
                button.title = " Acc \(slot.shortBadge)"
            } else if activeId != nil {
                button.title = " Acc ?"
            } else {
                button.title = " Out"
            }

            if let slot = activeSlot {
                let label = self.manager.state.label(for: slot)
                let sub = activeId?.displaySubtitle ?? ""
                let detail = sub.isEmpty ? label : "\(label) (\(sub))"
                button.toolTip = "Codex Switcher — \(detail)\nClick for menu · ⌥Click to quick-switch"
            } else {
                button.toolTip = "Codex Switcher\nClick for menu"
            }
        }
    }

    @objc private func statusBarClicked(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.modifierFlags.contains(.option) {
            quickToggle()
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
        let activeSlot = manager.detectActiveSlot()
        let activeId = manager.activeIdentity()

        let headerText: String
        if let slot = activeSlot {
            let label = manager.state.label(for: slot)
            let sub = activeId?.displaySubtitle ?? ""
            headerText = sub.isEmpty ? "Active: \(label)" : "Active: \(label) (\(sub))"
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

        if activeLoginProcess != nil, let loginSlot = activeLoginSlot {
            let waitItem = NSMenuItem(title: "Waiting for browser login (\(manager.state.label(for: loginSlot)))…", action: nil, keyEquivalent: "")
            waitItem.isEnabled = false
            menu.addItem(waitItem)

            let cancelItem = NSMenuItem(title: "Cancel Browser Login", action: #selector(cancelBrowserLogin), keyEquivalent: "")
            cancelItem.target = self
            menu.addItem(cancelItem)
        } else if let current = activeSlot {
            let target = current.other
            if manager.hasProfile(target) {
                let targetLabel = manager.state.label(for: target)
                let targetSub = manager.identity(for: target)?.displaySubtitle ?? ""
                let title = targetSub.isEmpty
                    ? "Switch to \(targetLabel)"
                    : "Switch to \(targetLabel) (\(targetSub))"
                let switchItem = NSMenuItem(title: title, action: #selector(quickToggleAction), keyEquivalent: "s")
                switchItem.target = self
                switchItem.isEnabled = !isSwitching
                menu.addItem(switchItem)
            } else {
                let addItem = NSMenuItem(title: "Add \(manager.state.label(for: target)) (Browser Login)…", action: #selector(loginSlotAction(_:)), keyEquivalent: "")
                addItem.target = self
                addItem.representedObject = target.rawValue
                menu.addItem(addItem)
            }
        } else if manager.hasProfile(.account1) || manager.hasProfile(.account2) {
            for slot in AccountSlot.allCases where manager.hasProfile(slot) {
                let item = NSMenuItem(title: "Activate \(manager.state.label(for: slot))", action: #selector(switchToSlotAction(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = slot.rawValue
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())

        for slot in AccountSlot.allCases {
            let label = manager.state.label(for: slot)
            let exists = manager.hasProfile(slot)
            let sub = manager.identity(for: slot)?.displaySubtitle ?? ""

            let title: String
            if !exists {
                title = "\(label) — Not Configured (Click to Login)"
            } else if sub.isEmpty {
                title = label
            } else {
                title = "\(label) — \(sub)"
            }

            let item = NSMenuItem(title: title, action: #selector(accountItemClicked(_:)), keyEquivalent: slot.shortBadge)
            item.target = self
            item.representedObject = slot.rawValue
            item.state = (activeSlot == slot) ? .on : .off
            item.isEnabled = !isSwitching
            menu.addItem(item)
        }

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

        let advancedMenu = NSMenu()
        for slot in AccountSlot.allCases {
            let loginItem = NSMenuItem(
                title: manager.hasProfile(slot)
                    ? "Re-login \(manager.state.label(for: slot)) via Browser…"
                    : "Login \(manager.state.label(for: slot)) via Browser…",
                action: #selector(loginSlotAction(_:)),
                keyEquivalent: ""
            )
            loginItem.target = self
            loginItem.representedObject = slot.rawValue
            loginItem.isEnabled = (activeLoginProcess == nil)
            advancedMenu.addItem(loginItem)
        }

        advancedMenu.addItem(.separator())

        for slot in AccountSlot.allCases {
            let captureItem = NSMenuItem(
                title: "Save Active ~/.codex/auth.json as \(manager.state.label(for: slot))",
                action: #selector(captureActiveAction(_:)),
                keyEquivalent: ""
            )
            captureItem.target = self
            captureItem.representedObject = slot.rawValue
            advancedMenu.addItem(captureItem)
        }

        advancedMenu.addItem(.separator())

        for slot in AccountSlot.allCases {
            let renameItem = NSMenuItem(
                title: "Rename \(manager.state.label(for: slot))…",
                action: #selector(renameSlotAction(_:)),
                keyEquivalent: ""
            )
            renameItem.target = self
            renameItem.representedObject = slot.rawValue
            advancedMenu.addItem(renameItem)
        }

        advancedMenu.addItem(.separator())

        let loginLaunchItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginLaunchItem.target = self
        loginLaunchItem.state = manager.isLaunchAtLoginEnabled() ? .on : .off
        advancedMenu.addItem(loginLaunchItem)

        let openDirItem = NSMenuItem(
            title: "Open Switcher Folder in Finder",
            action: #selector(openSwitcherFolder),
            keyEquivalent: ""
        )
        openDirItem.target = self
        advancedMenu.addItem(openDirItem)

        let advancedRoot = NSMenuItem(title: "Accounts & Settings", action: nil, keyEquivalent: "")
        advancedRoot.submenu = advancedMenu
        menu.addItem(advancedRoot)

        menu.addItem(.separator())

        let hintItem = NSMenuItem(title: "Tip: ⌥Click menu bar icon to quick-switch", action: nil, keyEquivalent: "")
        hintItem.isEnabled = false
        menu.addItem(hintItem)

        let quitItem = NSMenuItem(title: "Quit Codex Switcher", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    // MARK: - Actions

    @objc private func quickToggleAction() {
        quickToggle()
    }

    private func quickToggle() {
        guard !isSwitching else { return }
        manager.syncActiveAuthBackToMatchingProfile()

        let current = manager.detectActiveSlot() ?? manager.state.activeSlot ?? .account1
        let target = current.other

        if !manager.hasProfile(target) {
            startBrowserLogin(for: target)
            return
        }
        performSwitch(to: target)
    }

    @objc private func accountItemClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let slot = AccountSlot(rawValue: raw) else { return }

        if !manager.hasProfile(slot) {
            startBrowserLogin(for: slot)
            return
        }

        if manager.detectActiveSlot() == slot {
            manager.syncActiveAuthBackToMatchingProfile()
            let sub = manager.identity(for: slot)?.displaySubtitle ?? ""
            notify(
                title: "Codex Switcher",
                message: "\(manager.state.label(for: slot)) is already active" + (sub.isEmpty ? "" : " (\(sub))")
            )
            return
        }

        performSwitch(to: slot)
    }

    @objc private func switchToSlotAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let slot = AccountSlot(rawValue: raw) else { return }
        performSwitch(to: slot)
    }

    private func performSwitch(to target: AccountSlot) {
        guard !isSwitching else { return }
        isSwitching = true
        updateStatusBarAppearance()

        let targetLabel = manager.state.label(for: target)
        manager.switchTo(slot: target) { [weak self] result in
            guard let self = self else { return }
            self.isSwitching = false
            self.updateStatusBarAppearance()

            switch result {
            case .success(let restarted, let subtitle):
                let acctText = subtitle.isEmpty ? targetLabel : "\(targetLabel) (\(subtitle))"
                let msg = restarted
                    ? "Switched to \(acctText) and restarted ChatGPT / Codex."
                    : "Switched to \(acctText). Restart Codex or start a new CLI session to use it."
                self.notify(title: "Codex Switcher", message: msg)
            case .failure(let errorMsg):
                self.notify(title: "Codex Switcher Error", message: errorMsg)
            }
        }
    }

    @objc private func loginSlotAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let slot = AccountSlot(rawValue: raw) else { return }
        startBrowserLogin(for: slot)
    }

    private func startBrowserLogin(for slot: AccountSlot) {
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

        activeLoginProcess = process
        activeLoginSlot = slot
        activeLoginTempDir = tempDir
        updateStatusBarAppearance()

        let label = manager.state.label(for: slot)
        notify(
            title: "Codex Switcher — \(label)",
            message: "Browser opened for \(label). Use an incognito/private window or account chooser if auto-logged into your other account."
        )

        process.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let capturedTemp = tempDir
                let targetSlot = slot

                self.activeLoginProcess = nil
                self.activeLoginSlot = nil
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

                let otherSlot = targetSlot.other
                if let otherId = self.manager.identity(for: otherSlot),
                   let k1 = otherId.uniqueKey,
                   let k2 = newId.uniqueKey,
                   k1 == k2 {
                    self.showSameAccountWarning(targetSlot: targetSlot, email: newId.email)
                    return
                }

                guard self.manager.writeAtomic(data: data, to: self.manager.profileURL(for: targetSlot), permissions: 0o600) else {
                    self.notify(title: "Codex Switcher Error", message: "Login succeeded, but failed to save profile.")
                    return
                }

                let sub = newId.displaySubtitle
                let detail = sub.isEmpty ? label : "\(label) (\(sub))"
                self.notify(title: "Codex Switcher", message: "Saved \(detail)! Click Switch in the menu bar to activate it.")
            }
        }

        do {
            try process.run()
        } catch {
            activeLoginProcess = nil
            activeLoginSlot = nil
            activeLoginTempDir = nil
            try? FileManager.default.removeItem(at: tempDir)
            updateStatusBarAppearance()
            notify(title: "Codex Switcher Error", message: "Failed to launch codex login: \(error.localizedDescription)")
        }
    }

    private func showSameAccountWarning(targetSlot: AccountSlot, email: String?) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Same Account Detected"
        let who = email ?? "the same OpenAI account"
        alert.informativeText = "The browser login returned \(who), which is already saved as \(manager.state.label(for: targetSlot.other)).\n\nTip: Sign out on chatgpt.com in your browser (or use an account chooser / incognito browser) and try Login \(manager.state.label(for: targetSlot)) again."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @objc private func cancelBrowserLogin() {
        activeLoginProcess?.terminate()
        activeLoginProcess = nil
        activeLoginSlot = nil
        if let dir = activeLoginTempDir {
            try? FileManager.default.removeItem(at: dir)
            activeLoginTempDir = nil
        }
        updateStatusBarAppearance()
        notify(title: "Codex Switcher", message: "Cancelled browser login.")
    }

    @objc private func captureActiveAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let slot = AccountSlot(rawValue: raw) else { return }
        switch manager.captureCurrentAuth(into: slot) {
        case .success(let id):
            updateStatusBarAppearance()
            let sub = id.displaySubtitle
            notify(
                title: "Codex Switcher",
                message: "Saved current auth.json as \(manager.state.label(for: slot))" + (sub.isEmpty ? "" : " (\(sub))")
            )
        case .failure(let err):
            notify(title: "Codex Switcher Error", message: err.localizedDescription)
        }
    }

    @objc private func renameSlotAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let slot = AccountSlot(rawValue: raw) else { return }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Rename \(slot.defaultLabel)"
        alert.informativeText = "Enter a short label (e.g. Work, Personal, Team):"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = manager.state.label(for: slot)
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        if alert.runModal() == .alertFirstButtonReturn {
            let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            manager.state.labels[slot.rawValue] = trimmed.isEmpty ? slot.defaultLabel : trimmed
            manager.saveState()
            updateStatusBarAppearance()
        }
    }

    @objc private func toggleAutoRestart() {
        manager.state.autoRestartApp.toggle()
        manager.saveState()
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
