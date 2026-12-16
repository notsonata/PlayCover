//
//  InstallLocations.swift
//  PlayCover
//
//  Keeps track of apps installed outside PlayCover's default Applications folder,
//  so they stay in the library while their drive is disconnected.
//

import AppKit
import Foundation

/// An app that PlayCover installed outside its default Applications folder.
struct InstallRecord: Codable, Equatable {
    var bundleIdentifier: String
    var name: String
    var bundleVersion: String
    /// Absolute path of the .app the last time it was seen
    var appPath: String
    /// Identifies the drive, so the app is found again if the drive mounts under another path
    var volumeUUID: String?
    var volumeName: String?
    /// Path of the .app relative to the root of its volume
    var relativePath: String?

    var appURL: URL {
        URL(fileURLWithPath: appPath)
    }
}

enum InstallLocationStatus: Equatable {
    case available(URL)
    /// The drive the app was installed on is not mounted
    case driveDisconnected
    /// The drive is mounted, but the app is no longer where it was installed
    case missing
}

enum InstallLocationError: LocalizedError {
    case unsupportedFileSystem(String)
    case notWritable
    case reservedFolder

    var errorDescription: String? {
        switch self {
        case .unsupportedFileSystem(let type):
            return String(
                format: NSLocalizedString(
                    "installLocation.error.fileSystem",
                    value: "This drive uses %@. PlayCover can only install apps on APFS or Mac OS Extended drives, "
                        + "because signing apps needs features other formats don't have.",
                    comment: ""),
                type)
        case .notWritable:
            return NSLocalizedString("installLocation.error.notWritable",
                                     value: "PlayCover can't write to this folder.",
                                     comment: "")
        case .reservedFolder:
            return NSLocalizedString("installLocation.error.reserved",
                                     value: "PlayCover manages this folder itself. Choose a different folder.",
                                     comment: "")
        }
    }
}

final class InstallLocations {
    static let shared = InstallLocations()

    private static let storeURL = PlayTools.playCoverContainer
        .appendingPathComponent("InstallLocations")
        .appendingPathExtension("plist")
    private static let iconDirectory = PlayTools.playCoverContainer
        .appendingPathComponent("InstallLocationIcons")
    private static let lastFolderKey = "LastInstallLocation"
    private static let supportedFileSystems = ["apfs", "hfs"]

    private let lock = NSLock()
    private var storage: [String: InstallRecord]

    private init() {
        storage = InstallLocations.load()
    }

    // MARK: - Records

    var records: [InstallRecord] {
        synchronized { Array(storage.values) }
    }

    func record(for bundleID: String) -> InstallRecord? {
        synchronized { storage[bundleID] }
    }

    /// Remembers an app installed outside the default folder
    func register(appURL: URL, info: AppInfo) {
        let volume = InstallLocations.volumeInfo(for: appURL)
        let record = InstallRecord(bundleIdentifier: info.bundleIdentifier,
                                   name: info.displayName.isEmpty ? info.bundleName : info.displayName,
                                   bundleVersion: info.bundleVersion,
                                   appPath: appURL.standardizedFileURL.path,
                                   volumeUUID: volume.uuid,
                                   volumeName: volume.name,
                                   relativePath: volume.relativePath)
        synchronized { storage[record.bundleIdentifier] = record }
        save()
    }

    /// Points an existing record at a new copy of the app, used by "Locate App"
    func relocate(_ bundleID: String, to appURL: URL) {
        guard record(for: bundleID) != nil else { return }
        register(appURL: appURL, info: AppInfo(contentsOf: appURL.appendingPathComponent("Info.plist")))
    }

    /// Stops tracking an app. Nothing on disk is deleted except the cached icon.
    func forget(_ bundleID: String) {
        let removed = synchronized { storage.removeValue(forKey: bundleID) != nil }
        guard removed else { return }
        save()
        FileManager.default.delete(at: iconURL(for: bundleID))
    }

    /// Keeps the stored name, version and icon current while the app is reachable
    func refresh(_ record: InstallRecord, from app: PlayApp) {
        // Start from the stored record: status(of:) may have just updated its path
        guard let current = self.record(for: record.bundleIdentifier) else { return }
        var updated = current
        updated.name = app.name
        updated.bundleVersion = app.info.bundleVersion
        let versionChanged = updated.bundleVersion != current.bundleVersion
        if updated != current {
            synchronized { storage[record.bundleIdentifier] = updated }
            save()
        }

        let iconURL = iconURL(for: record.bundleIdentifier)
        guard versionChanged || !FileManager.default.fileExists(atPath: iconURL.path) else { return }

        let appURL = app.url
        let bundleID = app.info.bundleIdentifier
        let version = app.info.bundleVersion
        let iconName = app.info.primaryIconName
        Task.detached(priority: .background) {
            if let icon = Cacher.shared.resolveLocalIcon(at: appURL,
                                                          bundleIdentifier: bundleID,
                                                          bundleVersion: version,
                                                          primaryIconName: iconName) {
                InstallLocations.saveIcon(icon, to: iconURL)
            }
        }
    }

    func status(of record: InstallRecord) -> InstallLocationStatus {
        if InstallLocations.isApp(at: record.appURL, bundleID: record.bundleIdentifier) {
            return .available(record.appURL)
        }

        if let uuid = record.volumeUUID, let relativePath = record.relativePath {
            guard let volume = InstallLocations.mountedVolume(withUUID: uuid) else {
                return .driveDisconnected
            }
            // The drive came back under a different mount point, e.g. "/Volumes/SSD 1"
            let candidate = volume.appendingPathComponent(relativePath)
            if InstallLocations.isApp(at: candidate, bundleID: record.bundleIdentifier) {
                var moved = record
                moved.appPath = candidate.standardizedFileURL.path
                synchronized { storage[record.bundleIdentifier] = moved }
                save()
                return .available(candidate)
            }
            return .missing
        }

        // No volume UUID was recorded: judge by whether the containing folder is still there
        let folder = record.appURL.deletingLastPathComponent()
        return FileManager.default.fileExists(atPath: folder.path) ? .missing : .driveDisconnected
    }

    // MARK: - Icons

    func icon(for bundleID: String) -> NSImage? {
        NSImage(contentsOf: iconURL(for: bundleID))
    }

    private func iconURL(for bundleID: String) -> URL {
        InstallLocations.iconDirectory
            .appendingEscapedPathComponent(bundleID)
            .appendingPathExtension("png")
    }

    private static func saveIcon(_ image: NSImage, to url: URL) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        do {
            try FileManager.default.createDirectory(at: iconDirectory, withIntermediateDirectories: true)
            try png.write(to: url, options: .atomic)
        } catch {
            Log.shared.log("Failed to cache icon: \(error.localizedDescription)")
        }
    }

    // MARK: - Folders

    static func isDefault(_ folder: URL) -> Bool {
        folder.resolvingSymlinksInPath().standardizedFileURL.path
            == AppsVM.appDirectory.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// The last folder outside the default one that the user installed into
    static var lastUsedFolder: URL? {
        get {
            guard let path = UserDefaults.standard.string(forKey: lastFolderKey) else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        set {
            UserDefaults.standard.set(newValue?.path, forKey: lastFolderKey)
        }
    }

    /// Throws if apps can't be installed into the folder
    static func validate(folder: URL) throws {
        let path = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let aliasPath = PlayApp.aliasDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let containerPath = PlayTools.playCoverContainer.resolvingSymlinksInPath().standardizedFileURL.path
        if path == aliasPath || path.hasPrefix(aliasPath + "/") || path.hasPrefix(containerPath + "/") {
            if !isDefault(folder) {
                throw InstallLocationError.reservedFolder
            }
        }

        let type = fileSystemType(of: folder) ?? "an unknown format"
        guard supportedFileSystems.contains(type) else {
            throw InstallLocationError.unsupportedFileSystem(type)
        }

        guard FileManager.default.isWritableFile(atPath: folder.path) else {
            throw InstallLocationError.notWritable
        }
    }

    static func volumeName(of url: URL) -> String? {
        try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName
    }

    // MARK: - Private helpers

    private static func fileSystemType(of url: URL) -> String? {
        var stats = statfs()
        guard statfs(url.path, &stats) == 0 else { return nil }
        return withUnsafeBytes(of: &stats.f_fstypename) { raw in
            String(bytes: raw.prefix { $0 != 0 }, encoding: .utf8)
        }
    }

    private static func isApp(at url: URL, bundleID: String) -> Bool {
        let plist = url.appendingPathComponent("Info.plist")
        guard let info = NSDictionary(contentsOf: plist) else { return false }
        return info["CFBundleIdentifier"] as? String == bundleID
    }

    private static func mountedVolume(withUUID uuid: String) -> URL? {
        let keys: [URLResourceKey] = [.volumeUUIDStringKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: []) ?? []
        return volumes.first { volume in
            (try? volume.resourceValues(forKeys: Set(keys)).volumeUUIDString) == uuid
        }
    }

    private struct VolumeInfo {
        var uuid: String?
        var name: String?
        var relativePath: String?
    }

    private static func volumeInfo(for url: URL) -> VolumeInfo {
        let keys: Set<URLResourceKey> = [.volumeURLKey, .volumeUUIDStringKey, .volumeLocalizedNameKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return VolumeInfo() }

        var relativePath: String?
        if let volumePath = values.volume?.standardizedFileURL.path {
            let appPath = url.standardizedFileURL.path
            let prefix = volumePath.hasSuffix("/") ? volumePath : volumePath + "/"
            if appPath.hasPrefix(prefix) {
                relativePath = String(appPath.dropFirst(prefix.count))
            }
        }

        return VolumeInfo(uuid: values.volumeUUIDString,
                          name: values.volumeLocalizedName,
                          relativePath: relativePath)
    }

    private func synchronized<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private static func load() -> [String: InstallRecord] {
        guard let data = try? Data(contentsOf: storeURL) else { return [:] }
        do {
            return try PropertyListDecoder().decode([String: InstallRecord].self, from: data)
        } catch {
            Log.shared.error(error)
            return [:]
        }
    }

    private func save() {
        let snapshot = synchronized { storage }
        do {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .xml
            try encoder.encode(snapshot).write(to: InstallLocations.storeURL, options: .atomic)
        } catch {
            Log.shared.error(error)
        }
    }
}
