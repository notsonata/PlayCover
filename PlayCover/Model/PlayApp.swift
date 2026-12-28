//
//  PlayApp.swift
//  PlayCover
//

import Cocoa
import Foundation
import IOKit.pwr_mgt

/// Games PlayCover is starting, or waiting on to quit, by bundle id. Kept apart from the library's
/// PlayApp objects, which a library refresh replaces while a game runs. A game leaves only once
/// everything run after it quits (relocking its keychain, moving its data) has finished.
enum ActiveLaunches {
    private static let lock = NSLock()
    private static var counts: [String: Int] = [:]

    static var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return counts.isEmpty
    }

    static func begin(_ bundleID: String) {
        lock.lock()
        defer { lock.unlock() }
        counts[bundleID, default: 0] += 1
    }

    static func end(_ bundleID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let count = counts[bundleID] else { return }
        counts[bundleID] = count > 1 ? count - 1 : nil
    }

    /// Processes running `executable` now. Taken before a launch, to tell the launched one apart.
    static func runningCopies(of executable: URL) -> Set<pid_t> {
        let path = executable.resolvingSymlinksInPath().standardizedFileURL.path
        return Set(NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.executableURL?.resolvingSymlinksInPath().standardizedFileURL.path == path
        }.map(\.processIdentifier))
    }

    /// Ends a launch PlayCover doesn't wait on, such as one through LLDB, once the game shows up
    /// as running (from then on it's seen among running apps) or after `limit` seconds. Only a process
    /// not in `alreadyRunning` (taken before the launch) counts, so a copy that was already open can't
    /// end it early.
    static func end(_ bundleID: String, whenRunning executable: URL, alreadyRunning: Set<pid_t>,
                    limit: TimeInterval = 60) {
        let copies = { runningCopies(of: executable) }
        Task(priority: .utility) {
            // Uptime, not the wall clock, so changing the clock can't stretch the limit
            let deadline = ProcessInfo.processInfo.systemUptime + limit
            while ProcessInfo.processInfo.systemUptime < deadline {
                if copies().contains(where: { !alreadyRunning.contains($0) }) { break }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            end(bundleID)
        }
    }
}

// swiftlint:disable file_length
class PlayApp: BaseApp {
    // MARK: - Static
    public static let bundleIDCacheURL = PlayTools.playCoverContainer.appendingPathComponent("CACHE")

    public static var bundleIDCache: [String] {
        get throws {
            (try String(contentsOf: bundleIDCacheURL))
                .split(whereSeparator: \.isNewline)
                .map { String($0) }
        }
    }

    // MARK: - Instance State
    var displaySleepAssertionID: IOPMAssertionID?
    public var isStarting = false
    var sessionDisableKeychain: Bool = false
    /// The app's container didn't exist yet at launch, so its data moves to the drive after it quits
    var moveDataAfterExit = false

    // MARK: - Init
    override init(appUrl: URL) {
        super.init(appUrl: appUrl)

        keymapping.reloadKeymapCache()

        removeAlias()
        createAlias()
        // Nothing in the game's container is touched while the library loads: on macOS 14 and
        // later that can make macOS ask for access to other apps' data. Discord is linked at launch.
    }

    // MARK: - Computed
    var searchText: String {
        info.displayName.lowercased()
            .appending(" ")
            .appending(info.bundleName)
            .lowercased()
    }

    var name: String {
        info.displayName.isEmpty ? info.bundleName : info.displayName
    }

    // MARK: - Paths / Singletons
    static let aliasDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Applications")
        .appendingPathComponent("PlayCover")

    lazy var aliasURL = PlayApp.aliasDirectory.appendingPathComponent(name).appendingPathExtension("app")
    lazy var playChainURL = KeyCover.playChainPath.appendingPathComponent(info.bundleIdentifier)

    lazy var settings = AppSettings(info)
    lazy var keymapping = Keymapping(info)
    lazy var container = AppContainer(bundleId: info.bundleIdentifier)

    // MARK: - Launch
    func launch() async {
        let bundleID = info.bundleIdentifier
        ActiveLaunches.begin(bundleID)
        // Once the game is opened, the wait for it to quit ends the launch instead
        if await !startGame() {
            ActiveLaunches.end(bundleID)
        }
    }

    /// True once the game was opened, so something else ends the launch: `runAppExec` after the
    /// game quits, or for LLDB, `ActiveLaunches` once the game is running
    private func startGame() async -> Bool {
        var handedOff = false
        do {
            isStarting = true

            if prohibitedToPlay {
                await clearAllCache()
                throw PlayCoverError.appProhibited
            } else if maliciousProhibited {
                await clearAllCache()
                deleteApp()
                throw PlayCoverError.appMaliciousProhibited
            }

            if await VersionCheck.shared.checkNewVersion(myApp: self) { return false }

            settings.sync()

            // Install PlugIns/localizations before signing so the bundle is fully
            // assembled before its signature is sealed over its contents.
            // If the app does not have PlayTools, do not install PlugIns
            if hasPlayTools() {
                try PlayTools.installPluginInIPA(url)
            }

            if try !Entitlements.areEntitlementsValid(app: self) {
                sign()
            }

            if try !isInfoPlistSigned() {
                try Shell.signApp(executable)
            }

            // Wait for keychain unlock to finish before continuing
            await unlockKeyCover()

            // Mount the drive volume holding the app's data, so it never starts with an empty
            // data folder on this Mac
            moveDataAfterExit = try AppDataVolumes.shared.prepare(self) == .containerNotCreated
            // After mounting, so the link is in the folder the game sees
            loadDiscordIPC()
            NestedDataPathFix.apply(container: container.containerUrl)
            settings.applyUnrealConfig(container: container.containerUrl)

            if try !PlayTools.isInstalled() {
                Log.shared.error("PlayTools are not installed! Please move PlayCover.app into Applications!")
            } else if try !Macho.isMachoValidArch(executable) {
                Log.shared.error("The app threw an error during conversion.")
            } else {
                // Clear any debug-related env vars that could affect the launched app
                self.clearDebugAffectingEnvironment()

                if settings.openWithLLDB {
                    try launchWithLLDB(executable)
                    handedOff = true
                } else {
                    // The bundle may have been modified and re-signed above, so rebuild the
                    // alias to keep its Info.plist copy in sync with the sealed bundle
                    removeAlias()
                    createAlias()

                    handedOff = true
                    runAppExec() // Splitting to reduce complexity
                }
            }
            isStarting = false
        } catch {
            isStarting = false
            AppDataVolumes.report(error)
        }
        return handedOff
    }

    /// Starts the game under LLDB. PlayCover doesn't wait on that, so the launch ends once the game runs.
    /// The copies already running are noted first, so the new one can be told apart.
    private func launchWithLLDB(_ executable: URL) throws {
        let alreadyRunning = ActiveLaunches.runningCopies(of: executable)
        try Shell.lldb(executable, withTerminalWindow: settings.openLLDBWithTerminal)
        ActiveLaunches.end(info.bundleIdentifier, whenRunning: executable, alreadyRunning: alreadyRunning)
    }
}

// MARK: - Environment Management
extension PlayApp {
    static let introspection: String = "/usr/lib/system/introspection"
    static let iosFrameworks: String = "/System/iOSSupport/System/Library/Frameworks"

    /// Common Metal and capture related environment keys used in multiple places
    private static let metalEnvKeys: [String] = [
        "METAL_DEVICE_WRAPPER_TYPE",
        "METAL_DEBUG_LAYER",
        "MTL_DEBUG_LAYER",
        "METAL_API_VALIDATION",
        "METAL_SHADER_VALIDATION",
        "METAL_SHADER_VALIDATION_OPTIONS",
        "METAL_CAPTURE_ENABLED",
        "METAL_CAPTURE_OUTPUT_FILE",
        "METAL_CAPTURE_TYPE",
        "METAL_FORCE_LAZY_COMPILATION",
        "METAL_FRAME_CAPTURE_ENABLED",
        "METAL_ERROR_MODE",
        "MTLCaptureEnabled"
    ]

    // clear environment variables that can force debug wrappers or validation layers
    func clearDebugAffectingEnvironment() {
        // Clear DYLD_* variables inherited from Xcode or other debuggers
        for (key, _) in ProcessInfo.processInfo.environment where key.hasPrefix("DYLD_") {
            unsetenv(key)
        }

        // Clear common Metal debug and capture related variables
        for key in PlayApp.metalEnvKeys {
            unsetenv(key)
        }
    }

    /// Ends the launch in `ActiveLaunches` once the game has quit and its cleanup is done
    func runAppExec() {
        let bundleID = info.bundleIdentifier
        let config = NSWorkspace.OpenConfiguration()
        if settings.settings.metalHUD { config.environment = settings.settings.metalHUDConfig.environment }

        // Prevent propagating debugging-related variables to child process
        for (key, _) in ProcessInfo.processInfo.environment where key.hasPrefix("DYLD_") {
            unsetenv(key)
        }
        for key in PlayApp.metalEnvKeys {
            unsetenv(key)
        }

        NSWorkspace.shared.openApplication(
            at: aliasURL,
            configuration: config,
            completionHandler: { runningApp, error in
                guard error == nil else {
                    ActiveLaunches.end(bundleID)
                    return
                }
                // Run a thread loop in the background to handle background tasks
                Task(priority: .background) {
                    if let runningApp = runningApp {
                        while !(runningApp.isTerminated) {
                            if runningApp.isActive {
                                self.disableTimeOut()
                            } else {
                                self.enableTimeOut()
                            }
                            sleep(1)
                        }
                        sleep(1)
                    }
                    // Things that are run after the app is closed
                    self.lockKeyCover()
                    self.runAfterExitTasks()
                    ActiveLaunches.end(bundleID)
                }
            }
        )
    }
}

// MARK: - Management
extension PlayApp {
    func disableTimeOut() {
        if displaySleepAssertionID != nil { return }

        let reason = "PlayCover: \(info.bundleIdentifier) is disabling sleep" as CFString
        var assertionID: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypeNoDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &assertionID
        )
        if result == kIOReturnSuccess {
            displaySleepAssertionID = assertionID
        }
    }

    func enableTimeOut() {
        if let assertionID = displaySleepAssertionID {
            IOPMAssertionRelease(assertionID)
            displaySleepAssertionID = nil
        }
    }
}

// MARK: - KeyCover
extension PlayApp {
    func unlockKeyCover() async {
        if KeyCover.shared.isKeyCoverEnabled() {
            let keychain = KeyCover.shared.listKeychains()
                .first(where: { $0.appBundleID == self.info.bundleIdentifier })

            if let keychain = keychain, keychain.chainEncryptionStatus {
                // Whether a key was known is decided under the KeyCover gate, never mid password change.
                // A failed unlock with a known key still keeps the keychain enabled, as before.
                let keyKnown = (try? await KeyCover.shared.unlockChain(keychain)) ?? true

                if !keyKnown {
                    // Pop an alert telling the user that keychain was not unlocked
                    // and keychain is disabled for the session
                    Task { @MainActor in
                        let alert = NSAlert()
                        alert.messageText = NSLocalizedString("keycover.alert.title", comment: "")
                        alert.informativeText = NSLocalizedString("keycover.alert.content", comment: "")
                        alert.alertStyle = .warning
                        alert.addButton(withTitle: NSLocalizedString("button.OK", comment: ""))
                        alert.runModal()
                    }
                    settings.settings.playChain = false
                    sessionDisableKeychain = true
                }
            }
        }
    }

    func lockKeyCover() {
        if KeyCover.shared.isKeyCoverEnabled() {
            if sessionDisableKeychain {
                settings.settings.playChain = true
                sessionDisableKeychain = false
                return
            }

            let keychain = KeyCover.shared.listKeychains()
                .first(where: { $0.appBundleID == self.info.bundleIdentifier })

            if let keychain = keychain, !keychain.chainEncryptionStatus {
                try? KeyCover.shared.lockChain(keychain)
            }
        }
    }
}

// MARK: - Tools
extension PlayApp {
    func hasPlayTools() -> Bool {
        do {
            return try PlayTools.installedInExec(atURL: url.appendingEscapedPathComponent(info.executableName))
        } catch {
            Log.shared.error(error)
            return true
        }
    }

    func changeDyldLibraryPath(set: Bool? = nil, path: String) async -> Bool {
        info.lsEnvironment["DYLD_LIBRARY_PATH"] = info.lsEnvironment["DYLD_LIBRARY_PATH"] ?? ""

        if let set = set {
            if set {
                info.lsEnvironment["DYLD_LIBRARY_PATH"]? += "\(path):"
            } else {
                info.lsEnvironment["DYLD_LIBRARY_PATH"] = info.lsEnvironment["DYLD_LIBRARY_PATH"]?
                    .replacingOccurrences(of: "\(path):", with: "")
            }

            do {
                try Shell.signApp(executable)
            } catch {
                Log.shared.error(error)
            }
        }

        guard let result = info.lsEnvironment["DYLD_LIBRARY_PATH"] else {
            return false
        }
        return result.contains(path)
    }
}

// MARK: - FS / Codesign
extension PlayApp {
    func hasAlias() -> Bool {
        FileManager.default.fileExists(atPath: aliasURL.path)
    }

    func isInfoPlistSigned() throws -> Bool {
        try Shell.run("/usr/bin/codesign", "-dv", executable.path).contains("Info.plist entries")
    }

    func showInFinder() {
        URL(fileURLWithPath: url.path).showInFinderAndSelectLastComponent()
    }

    func openAppCache() {
        container.containerUrl.showInFinderAndSelectLastComponent()
    }

    func clearAllCache() async {
        do {
            try AppDataVolumes.shared.removeVolume(for: info.bundleIdentifier)
        } catch {
            Log.shared.error(error)
        }
        Uninstaller.clearExternalCache(info.bundleIdentifier)
    }

    func clearPlayChain() {
        FileManager.default.delete(at: playChainURL)
        FileManager.default.delete(at: playChainURL.appendingPathExtension("keyCover"))
        FileManager.default.delete(at: playChainURL.appendingPathExtension("db"))
    }

    func deleteApp() {
        FileManager.default.delete(at: URL(fileURLWithPath: url.path))
        InstallLocations.shared.forget(info.bundleIdentifier)
        AppsVM.shared.fetchApps()
    }

    func sign() {
        do {
            let tmpDir = FileManager.default.temporaryDirectory
            let tmpEnts = tmpDir
                .appendingEscapedPathComponent(ProcessInfo().globallyUniqueString)
                .appendingPathExtension("plist")
            let conf = try Entitlements.composeEntitlements(self)
            try conf.store(tmpEnts)
            try Shell.signAppWith(executable, entitlements: tmpEnts)
            try FileManager.default.removeItem(at: tmpEnts)
        } catch {
            print(error)
            Log.shared.error(error)
        }
    }
}

// MARK: - Policies
extension PlayApp {
    var prohibitedToPlay: Bool {
        PlayApp.PROHIBITED_APPS.contains(info.bundleIdentifier)
    }

    var maliciousProhibited: Bool {
        PlayApp.MALICIOUS_APPS.contains(info.bundleIdentifier)
    }

    static let PROHIBITED_APPS = [
        "com.activision.callofduty.shooter",
        "com.ea.ios.apexlegendsmobilefps",
        "com.tencent.tmgp.cod",
        "com.tencent.ig",
        "com.pubg.newstate",
        "com.pubg.imobile",
        "com.tencent.tmgp.pubgmhd",
        "com.dts.freefireth",
        "com.dts.freefiremax",
        "vn.vng.codmvn",
        "com.ngame.allstar.eu",
        "com.axlebolt.standoff2",
        "com.tencent.lolm"
    ]

    static let MALICIOUS_APPS = [
        "com.zhiliaoapp.musically"
    ]
}
