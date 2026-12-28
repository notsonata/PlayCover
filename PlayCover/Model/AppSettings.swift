//
//  AppSettings.swift
//  PlayCover
//

import AppKit
import Foundation
import UniformTypeIdentifiers

struct AppSettingsData: Codable {
    var bundleIdentifier: String = ""

    var keymapping = true
    /// The game gets the real mouse and keyboard instead of touches. Overrides keymapping and
    /// disableBuiltinMouse, which stay as they were for when it's turned off again.
    var nativeInput = false
    var sensitivity: Float = 50

    var disableTimeout = false
    var displayRotation = 0
    var iosDeviceModel = "iPad13,8"
    var windowWidth = 1920
    var windowHeight = 1080
    var customScaler = 2.0
    var resolution = 1
    var aspectRatio = 1
    var notch: Bool = NSScreen.hasNotch()
    var bypass = false
    var discordActivity = DiscordActivity()
    var version = "3.0.0"
    var playChain = true
    var playChainDebugging = false
    var inverseScreenValues = false
    var metalHUD = false {
        didSet {
            do {
                try Shell.setMetalHUD(bundleIdentifier, enabled: metalHUD)
            } catch {
                Log.shared.error(error)
            }
        }
    }
    var metalHUDConfig = MetalHUDConfig()
    var windowFixMethod = 0
    var injectIntrospection = false
    var rootWorkDir = true
    var noKMOnInput = true
    var enableScrollWheel = true
    var hideTitleBar = false
    var floatingWindow = false
    var checkMicPermissionSync = false
    var limitMotionUpdateFrequency = false
    var disableBuiltinMouse = false
    /// Whether the Unreal Engine default for disableBuiltinMouse has been applied once
    var checkedUnrealMouseDefault = false
    /// Key that shows the pointer while held: command, control, shift or off
    var cursorPeekKey = "command"
    var resizableAspectRatioType = 0
    var resizableAspectRatioWidth = 0
    var resizableAspectRatioHeight = 0
    var blockSleepSpamming = false
    var ignoreUnityKeyboardInitializationError = false
    /// Answer os_proc_available_memory with the real headroom when the system reports 0
    var reportAvailableMemory = false
    /// Raise the QoS of Unreal and Unity render and worker threads
    var raiseRenderThreadPriority = false
    /// Unreal Engine render height in pixels written to the game's config at launch; 0 keeps the game default
    var unrealRenderHeight = 0
    /// Unreal Engine frame rate limit written to the game's config at launch; 0 keeps the game default
    var unrealFrameRateLimit = 0

    init() {}

    // handle old 2.x settings where PlayChain did not exist yet
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier) ?? ""
        keymapping = try container.decodeIfPresent(Bool.self, forKey: .keymapping) ?? true
        nativeInput = try container.decodeIfPresent(Bool.self, forKey: .nativeInput) ?? false
        sensitivity = try container.decodeIfPresent(Float.self, forKey: .sensitivity) ?? 50
        disableTimeout = try container.decodeIfPresent(Bool.self, forKey: .disableTimeout) ?? false
        displayRotation = try container.decodeIfPresent(Int.self, forKey: .displayRotation) ?? 0
        iosDeviceModel = try container.decodeIfPresent(String.self, forKey: .iosDeviceModel) ?? "iPad13,8"
        windowWidth = try container.decodeIfPresent(Int.self, forKey: .windowWidth) ?? 1920
        windowHeight = try container.decodeIfPresent(Int.self, forKey: .windowHeight) ?? 1080
        customScaler = try container.decodeIfPresent(Double.self, forKey: .customScaler) ?? 2.0
        resolution = try container.decodeIfPresent(Int.self, forKey: .resolution) ?? 1
        aspectRatio = try container.decodeIfPresent(Int.self, forKey: .aspectRatio) ?? 1
        notch = try container.decodeIfPresent(Bool.self, forKey: .notch) ?? NSScreen.hasNotch()
        bypass = try container.decodeIfPresent(Bool.self, forKey: .bypass) ?? false
        discordActivity = try container.decodeIfPresent(DiscordActivity.self,
                                                        forKey: .discordActivity) ?? DiscordActivity()
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? "3.0.0"
        playChain = try container.decodeIfPresent(Bool.self, forKey: .playChain) ?? true
        playChainDebugging = try container.decodeIfPresent(Bool.self, forKey: .playChainDebugging) ?? false
        inverseScreenValues = try container.decodeIfPresent(Bool.self, forKey: .inverseScreenValues) ?? false
        metalHUD = try container.decodeIfPresent(Bool.self, forKey: .metalHUD) ?? false
        metalHUDConfig = try container.decodeIfPresent(MetalHUDConfig.self, forKey: .metalHUDConfig)
            ?? MetalHUDConfig()
        windowFixMethod = try container.decodeIfPresent(Int.self, forKey: .windowFixMethod) ?? 0
        injectIntrospection = try container.decodeIfPresent(Bool.self, forKey: .injectIntrospection) ?? false
        rootWorkDir = try container.decodeIfPresent(Bool.self, forKey: .rootWorkDir) ?? true
        noKMOnInput = try container.decodeIfPresent(Bool.self, forKey: .noKMOnInput) ?? true
        enableScrollWheel = try container.decodeIfPresent(Bool.self, forKey: .enableScrollWheel) ?? true
        hideTitleBar = try container.decodeIfPresent(Bool.self, forKey: .hideTitleBar) ?? false
        floatingWindow = try container.decodeIfPresent(Bool.self, forKey: .floatingWindow) ?? false
        checkMicPermissionSync = try container.decodeIfPresent(Bool.self, forKey: .checkMicPermissionSync) ?? false
        limitMotionUpdateFrequency = try container.decodeIfPresent(Bool.self,
                                                                   forKey: .limitMotionUpdateFrequency) ?? false
        disableBuiltinMouse = try container.decodeIfPresent(Bool.self, forKey: .disableBuiltinMouse) ?? false
        checkedUnrealMouseDefault = try container.decodeIfPresent(Bool.self,
                                                                  forKey: .checkedUnrealMouseDefault) ?? false
        cursorPeekKey = try container.decodeIfPresent(String.self, forKey: .cursorPeekKey) ?? "command"
        resizableAspectRatioType = try container.decodeIfPresent(Int.self, forKey: .resizableAspectRatioType) ?? 0
        resizableAspectRatioWidth = try container.decodeIfPresent(Int.self, forKey: .resizableAspectRatioWidth) ?? 0
        resizableAspectRatioHeight = try container.decodeIfPresent(Int.self, forKey: .resizableAspectRatioHeight) ?? 0
        blockSleepSpamming = try container.decodeIfPresent(Bool.self, forKey: .blockSleepSpamming) ?? false
        ignoreUnityKeyboardInitializationError = try container.decodeIfPresent(
            Bool.self, forKey: .ignoreUnityKeyboardInitializationError) ?? false
        reportAvailableMemory = try container.decodeIfPresent(Bool.self, forKey: .reportAvailableMemory) ?? false
        raiseRenderThreadPriority = try container.decodeIfPresent(Bool.self,
                                                                  forKey: .raiseRenderThreadPriority) ?? false
        unrealRenderHeight = try container.decodeIfPresent(Int.self, forKey: .unrealRenderHeight) ?? 0
        unrealFrameRateLimit = try container.decodeIfPresent(Int.self, forKey: .unrealFrameRateLimit) ?? 0
    }

    /// Unreal render size: the chosen height at the game window's aspect ratio
    var unrealRenderSize: UnrealConfig.RenderSize? {
        guard unrealRenderHeight > 0 else { return nil }
        var aspectWidth = windowWidth
        var aspectHeight = windowHeight
        // Resizable windows keep their own aspect ratio, or follow the display when it is free
        if resolution == 6 {
            if resizableAspectRatioWidth > 0 && resizableAspectRatioHeight > 0 {
                aspectWidth = resizableAspectRatioWidth
                aspectHeight = resizableAspectRatioHeight
            } else {
                let screen = AppSettings.autoResolution()
                aspectWidth = screen.width
                aspectHeight = screen.height
            }
        }
        return UnrealConfig.renderSize(height: unrealRenderHeight, aspectWidth: aspectWidth,
                                       aspectHeight: aspectHeight)
    }
}

class AppSettings {
    static var appSettingsDir: URL {
        let settingsFolder =
            PlayTools.playCoverContainer.appendingPathComponent("App Settings")
        if !FileManager.default.fileExists(atPath: settingsFolder.path) {
            do {
                try FileManager.default.createDirectory(at: settingsFolder,
                                                        withIntermediateDirectories: true,
                                                        attributes: [:])
            } catch {
                Log.shared.error(error)
            }
        }
        return settingsFolder
    }

    let info: AppInfo
    let settingsUrl: URL
    var openWithLLDB: Bool = false
    var openLLDBWithTerminal: Bool = true
    private var suppressPersistence = false
    var settings: AppSettingsData {
        didSet {
            if !suppressPersistence { encode() }
        }
    }

    init(_ info: AppInfo) {
        self.info = info
        settingsUrl = AppSettings.appSettingsDir.appendingPathComponent(info.bundleIdentifier)
                                                .appendingPathExtension("plist")
        settings = AppSettings.defaults(for: info)
        if !decode() {
            preserveUnreadableSettingsIfPresent()
            encode()
        }

        if settings.bundleIdentifier != info.bundleIdentifier {
            settings.bundleIdentifier = info.bundleIdentifier
        }

        // Games installed before the Unreal Engine default existed get it once
        if !settings.checkedUnrealMouseDefault {
            var updated = settings
            if AppSettings.isUnrealEngine(info.url.deletingLastPathComponent()) {
                updated.disableBuiltinMouse = true
            }
            updated.checkedUnrealMouseDefault = true
            settings = updated
        }
    }

    public func sync() {
        var updatedSettings = settings
        updatedSettings.notch = NSScreen.hasNotch()
        if updatedSettings.resolution == 1 {
            let resolution = AppSettings.autoResolution()
            updatedSettings.windowWidth = resolution.width
            updatedSettings.windowHeight = resolution.height
        }
        settings = updatedSettings
    }

    /// Writes the Unreal render size and frame rate overrides into the game's data, or removes them.
    /// Call after the data volume is mounted.
    func applyUnrealConfig(container: URL) {
        let bundle = info.url.deletingLastPathComponent()
        guard AppSettings.isUnrealEngine(bundle) else { return }
        UnrealConfig.applyBeforeLaunch(bundle: bundle, identifier: info.bundleIdentifier, container: container,
                                       renderSize: settings.unrealRenderSize,
                                       frameRate: settings.unrealFrameRateLimit)
    }

    static func autoResolution() -> (width: Int, height: Int) {
        let width = Int(NSScreen.main?.frame.width ?? 1920)
        let height = Int(NSScreen.main?.frame.height ?? 1080)
        let wFloat = Float(width)
        let hFloat = Float(height)
        if NSScreen.hasNotch() && (hFloat/wFloat)*16.0 > 10.3 && (hFloat/wFloat)*16.0 < 10.4 {
            return (width, Int((wFloat / 16) * 10))
        } else {
            return (width, height)
        }
    }

    public func reset() {
        settings = AppSettings.defaults(for: info)
    }

    static func defaults(for info: AppInfo) -> AppSettingsData {
        var defaults = AppSettingsData()
        defaults.bundleIdentifier = info.bundleIdentifier
        // Unreal Engine games read the mouse themselves through GameController. With PlayCover's
        // touch emulation on too, every click arrives twice, so buttons need several clicks or
        // don't respond at all (PlayCover/PlayCover#2314).
        defaults.disableBuiltinMouse = isUnrealEngine(info.url.deletingLastPathComponent())
        defaults.checkedUnrealMouseDefault = true
        return defaults
    }

    /// Same check PlayTools uses: Unreal Engine apps ship a command line file in the bundle
    static func isUnrealEngine(_ appURL: URL) -> Bool {
        ["ue4commandline.txt", "uecommandline.txt"].contains { name in
            FileManager.default.fileExists(atPath: appURL.appendingPathComponent(name).path)
        }
    }

    @discardableResult
    public func decode() -> Bool {
        do {
            let data = try Data(contentsOf: settingsUrl)
            let decoded = try PropertyListDecoder().decode(AppSettingsData.self, from: data)
            suppressPersistence = true
            settings = decoded
            suppressPersistence = false
            return true
        } catch {
            suppressPersistence = false
            if FileManager.default.fileExists(atPath: settingsUrl.path) {
                Log.shared.log(
                    "App settings decode failed for \(info.bundleIdentifier): \(error.localizedDescription)",
                    isError: true
                )
            }
            return false
        }
    }

    @discardableResult
    public func encode() -> Bool {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml

        do {
            let data = try encoder.encode(settings)
            try data.write(to: settingsUrl, options: .atomic)
            return true
        } catch {
            Log.shared.log(
                "App settings write failed for \(info.bundleIdentifier): \(error.localizedDescription)",
                isError: true
            )
            return false
        }
    }

    private func preserveUnreadableSettingsIfPresent() {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: settingsUrl.path) else { return }
        let backupURL = settingsUrl.deletingPathExtension().appendingPathExtension("invalid.plist")
        do {
            try? fileManager.removeItem(at: backupURL)
            try fileManager.copyItem(at: settingsUrl, to: backupURL)
            Log.shared.log("Preserved unreadable app settings at \(backupURL.path)", isError: true)
        } catch {
            Log.shared.log(
                "Failed to preserve unreadable app settings for \(info.bundleIdentifier): " +
                    error.localizedDescription,
                isError: true
            )
        }
    }
}

extension NSScreen {
    public static func hasNotch() -> Bool {
        guard #available(macOS 12, *) else { return false }
        // check if any of the connected screens contains a notch
        return NSScreen.screens.contains { $0.safeAreaInsets.top != 0 }
    }

    private static func getMacModel() -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        var modelIdentifier: String?

        if let modelData = IORegistryEntryCreateCFProperty(service, "model" as CFString, kCFAllocatorDefault, 0)
            .takeRetainedValue() as? Data {
            if let modelIdentifierCString = String(data: modelData, encoding: .utf8)?.cString(using: .utf8) {
                modelIdentifier = String(cString: modelIdentifierCString)
            }
        }
        IOObjectRelease(service)
        return modelIdentifier
    }
}
