//
//  AppDataVolumes.swift
//  PlayCover
//
//  Keeps a game's data on the same drive as the game. macOS always puts a sandboxed app's
//  files in ~/Library/Containers/<bundle id>/Data, so PlayCover creates an APFS volume on the
//  game's drive and mounts it over that folder. The game sees the same path, and the drive's
//  free space.
//

// swiftlint:disable file_length
import AppKit
import Foundation

enum AppDataVolumeError: LocalizedError {
    case driveNotConnected(app: String, volume: String)
    case notAPFS
    case needsFullDiskAccess
    case command(String)

    var errorDescription: String? {
        switch self {
        case .driveNotConnected(let app, let volume):
            return String(format: NSLocalizedString(
                "dataVolume.error.missing",
                value: "The data for %@ is on the volume “%@”, which isn't connected. "
                    + "Connect the drive and try again.",
                comment: ""), app, volume)
        case .needsFullDiskAccess:
            return NSLocalizedString(
                "dataVolume.error.fullDiskAccess",
                value: "PlayCover needs Full Disk Access to move a game's data to its drive. "
                    + "Turn on PlayCover in System Settings > Privacy & Security > Full Disk Access, "
                    + "then quit and reopen PlayCover.",
                comment: "")
        case .notAPFS:
            return NSLocalizedString(
                "dataVolume.error.notAPFS",
                value: "Game data can only be stored on APFS drives.",
                comment: "")
        case .command(let output):
            return String(format: NSLocalizedString(
                "dataVolume.error.command",
                value: "Couldn't set up the game's data volume: %@",
                comment: ""), output)
        }
    }
}

final class AppDataVolumes {
    struct Entry: Codable, Equatable {
        var bundleIdentifier: String
        var volumeUUID: String
        var volumeName: String
    }

    enum PrepareResult {
        /// The data volume is mounted over the container's Data folder
        case ready
        /// The app keeps its data on this Mac
        case notManaged
        /// The app hasn't been launched yet, so macOS hasn't created its container
        case containerNotCreated
    }

    static let shared = AppDataVolumes()

    private static let storeURL = PlayTools.playCoverContainer
        .appendingPathComponent("DataVolumes")
        .appendingPathExtension("plist")
    private static let stagingDirectory = PlayTools.playCoverContainer
        .appendingPathComponent("DataVolumeStaging")

    private let lock = NSLock()
    private var storage: [String: Entry]

    private init() {
        storage = AppDataVolumes.load()
    }

    // MARK: - Public

    func entry(for bundleID: String) -> Entry? {
        synchronized { storage[bundleID] }
    }

    /// Makes the app's data available before it launches. Creates the volume on first use.
    /// Throws if the data is on a drive that isn't connected, so the app can't start with an
    /// empty data folder on this Mac.
    func prepare(_ app: PlayApp) throws -> PrepareResult {
        let bundleID = app.info.bundleIdentifier
        let container = app.container.containerUrl

        if let entry = entry(for: bundleID) {
            do {
                try mount(entry, appName: app.name, container: container)
            } catch where AppDataVolumes.isPermissionError(error) {
                AppDataVolumes.showFullDiskAccessAlert()
                throw AppDataVolumeError.needsFullDiskAccess
            }
            return .ready
        }

        guard InstallPreferences.shared.storeDataWithApp,
              InstallLocations.shared.record(for: bundleID) != nil else {
            return .notManaged
        }

        guard FileManager.default.fileExists(atPath: container.appendingPathComponent("Data").path) else {
            return .containerNotCreated
        }

        // If the volume can't be created, the app still runs, with its data on this Mac
        do {
            try create(for: app, container: container)
            return .ready
        } catch AppDataVolumeError.notAPFS {
            Log.shared.log("\(bundleID) is on a drive that isn't APFS, so its data stays on this Mac")
            return .notManaged
        } catch where AppDataVolumes.isPermissionError(error) {
            AppDataVolumes.showFullDiskAccessAlert()
            return .notManaged
        } catch {
            Log.shared.error(error)
            return .notManaged
        }
    }

    /// Called when a drive mounts. macOS mounts data volumes under /Volumes, where they'd show up
    /// in Finder and could be written to: take them down again. They're mounted in place when the
    /// game launches, which may ask for a password, so plugging in a drive never does.
    func remountAll() {
        for entry in synchronized({ Array(storage.values) }) {
            let container = AppContainer(bundleId: entry.bundleIdentifier).containerUrl
            guard let info = volumeInfo(entry.volumeUUID) else { continue }
            let mountPoint = info["MountPoint"] as? String ?? ""
            let dataPath = container.appendingPathComponent("Data").path
            guard !mountPoint.isEmpty, !samePath(mountPoint, dataPath) else { continue }
            do {
                try run("/usr/sbin/diskutil", ["unmount", entry.volumeUUID])
            } catch {
                Log.shared.log("Couldn't unmount data volume for \(entry.bundleIdentifier): \(error)")
            }
        }
    }

    /// Unmounts and deletes the app's data volume. Used when the app's data is cleared.
    func removeVolume(for bundleID: String) throws {
        guard let entry = entry(for: bundleID) else { return }

        if volumeInfo(entry.volumeUUID) != nil {
            _ = try? diskutil(["unmount", "force", entry.volumeUUID])
            try diskutil(["apfs", "deleteVolume", entry.volumeUUID])
        }

        synchronized { _ = storage.removeValue(forKey: bundleID) }
        save()
    }

    // MARK: - Mounting

    private func mount(_ entry: Entry, appName: String, container: URL) throws {
        let dataURL = container.appendingPathComponent("Data")

        guard let info = volumeInfo(entry.volumeUUID) else {
            throw AppDataVolumeError.driveNotConnected(app: appName, volume: entry.volumeName)
        }

        let mountPoint = info["MountPoint"] as? String ?? ""
        if !mountPoint.isEmpty, samePath(mountPoint, dataURL.path) {
            return
        }
        if !mountPoint.isEmpty {
            try diskutil(["unmount", entry.volumeUUID])
        }

        try prepareMountPoint(dataURL)
        do {
            try run("/usr/sbin/diskutil",
                    ["mount", "-mountOptions", "nobrowse", "-mountPoint", dataURL.path, entry.volumeUUID])
        } catch {
            // macOS's disk service may refuse to mount inside another app's container, which macOS
            // protects. Mounting the volume directly works, but needs an administrator password.
            guard let device = info["DeviceIdentifier"] as? String, !device.isEmpty else { throw error }
            Log.shared.log("diskutil couldn't mount \(entry.volumeName): \(error). Mounting it directly.")
            try runAsAdmin("/sbin/mount_apfs", ["-o", "nobrowse", "/dev/\(device)", dataURL.path])
        }
        try ensureWritable(dataURL)
    }

    /// The Data folder must exist and be empty, or mounting hides what's in it
    private func prepareMountPoint(_ dataURL: URL) throws {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: dataURL.path) {
            try fileManager.createDirectory(at: dataURL, withIntermediateDirectories: true)
            return
        }

        let contents = (try? fileManager.contentsOfDirectory(atPath: dataURL.path)) ?? []
        guard contents.contains(where: { $0 != ".DS_Store" }) else { return }

        // Something wrote to this Mac while the volume wasn't mounted. Keep it, out of the way.
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let aside = dataURL.deletingLastPathComponent()
            .appendingPathComponent("Data-unmounted-\(formatter.string(from: Date()))")
        try fileManager.moveItem(at: dataURL, to: aside)
        try fileManager.createDirectory(at: dataURL, withIntermediateDirectories: true)
        Log.shared.log("Moved data written while the drive was disconnected to \(aside.path)")
    }

    // MARK: - Creating

    // swiftlint:disable:next function_body_length
    private func create(for app: PlayApp, container: URL) throws {
        let bundleID = app.info.bundleIdentifier
        let apfsContainer = try apfsContainer(of: app.url)
        let volumeName = "PlayCover Data \(app.name)"
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")

        let output = try diskutil(["apfs", "addVolume", apfsContainer, "APFS", volumeName, "-nomount"])
        guard let range = output.range(of: #"disk\d+s\d+"#, options: [.regularExpression, .backwards]),
              let uuid = volumeInfo(String(output[range]))?["VolumeUUID"] as? String else {
            throw AppDataVolumeError.command(output)
        }
        let entry = Entry(bundleIdentifier: bundleID, volumeUUID: uuid, volumeName: volumeName)

        do {
            // Where the data is now. If the container was replaced by a link to another drive,
            // copy from the link's target.
            let linkTarget = symlinkTarget(of: container)
            let sourceData = (linkTarget ?? container).appendingPathComponent("Data")

            let staging = AppDataVolumes.stagingDirectory.appendingEscapedPathComponent(bundleID)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            try diskutil(["mount", "-mountOptions", "nobrowse", "-mountPoint", staging.path, uuid])
            try ensureWritable(staging)
            do {
                try run("/usr/bin/ditto", [sourceData.path, staging.path])
            } catch {
                _ = try? diskutil(["unmount", uuid])
                throw error
            }
            try diskutil(["unmount", uuid])
            FileManager.default.delete(at: staging)

            if linkTarget != nil {
                try restoreLinkedContainer(container, from: linkTarget)
            }

            let dataURL = container.appendingPathComponent("Data")
            let oldData = container.appendingPathComponent("Data-playcover-old")
            try FileManager.default.moveItem(at: dataURL, to: oldData)
            synchronized { storage[bundleID] = entry }
            save()

            do {
                try mount(entry, appName: app.name, container: container)
            } catch {
                FileManager.default.delete(at: dataURL)
                try? FileManager.default.moveItem(at: oldData, to: dataURL)
                synchronized { _ = storage.removeValue(forKey: bundleID) }
                save()
                throw error
            }

            // The data is on the drive now, so free the space on this Mac
            FileManager.default.delete(at: oldData)
            Log.shared.log("Moved data for \(bundleID) to volume \(volumeName)")
        } catch {
            if self.entry(for: bundleID) == nil {
                _ = try? diskutil(["apfs", "deleteVolume", uuid])
            }
            throw error
        }
    }

    /// Replaces a container that was turned into a symlink with a real folder again,
    /// using the backup next to it if there is one
    private func restoreLinkedContainer(_ container: URL, from target: URL?) throws {
        let fileManager = FileManager.default
        try fileManager.removeItem(at: container)

        let backup = URL(fileURLWithPath: container.path + ".bak")
        if fileManager.fileExists(atPath: backup.path) {
            try fileManager.moveItem(at: backup, to: container)
            return
        }

        // No backup: copy everything except Data from the link's target
        try fileManager.createDirectory(at: container, withIntermediateDirectories: true)
        guard let target = target else { return }
        for item in try fileManager.contentsOfDirectory(atPath: target.path) where item != "Data" {
            try run("/usr/bin/ditto",
                    [target.appendingPathComponent(item).path, container.appendingPathComponent(item).path])
        }
        try fileManager.createDirectory(at: container.appendingPathComponent("Data"),
                                        withIntermediateDirectories: true)
    }

    private func symlinkTarget(of url: URL) -> URL? {
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) else {
            return nil
        }
        return URL(fileURLWithPath: destination, relativeTo: url.deletingLastPathComponent()).standardizedFileURL
    }

    // MARK: - Storage

    private func synchronized<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private static func load() -> [String: Entry] {
        guard let data = try? Data(contentsOf: storeURL) else { return [:] }
        return (try? PropertyListDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }

    private func save() {
        let snapshot = synchronized { storage }
        do {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .xml
            try encoder.encode(snapshot).write(to: AppDataVolumes.storeURL, options: .atomic)
        } catch {
            Log.shared.error(error)
        }
    }
}

extension AppDataVolumes {
    // MARK: - Disk helpers

    /// The APFS container (e.g. disk5) of the volume holding `url`
    private func apfsContainer(of url: URL) throws -> String {
        let volume = (try? url.resourceValues(forKeys: [.volumeURLKey]).volume) ?? url
        guard let info = volumeInfo(volume.path),
              info["FilesystemType"] as? String == "apfs",
              let container = info["APFSContainerReference"] as? String else {
            throw AppDataVolumeError.notAPFS
        }
        return container
    }

    /// `diskutil info` for a volume UUID, device or mount point, or nil if there's no such volume
    private func volumeInfo(_ identifier: String) -> [String: Any]? {
        guard let output = try? runData("/usr/sbin/diskutil", ["info", "-plist", identifier]) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: output, format: nil)) as? [String: Any]
    }

    /// A volume mounted with ownership ignored, or created as root, may not be writable
    private func ensureWritable(_ url: URL) throws {
        guard !FileManager.default.isWritableFile(atPath: url.path) else { return }
        try runAsAdmin("/usr/sbin/chown", ["\(NSUserName()):staff", url.path])
    }

    private func samePath(_ lhs: String, _ rhs: String) -> Bool {
        URL(fileURLWithPath: lhs).resolvingSymlinksInPath().path
            == URL(fileURLWithPath: rhs).resolvingSymlinksInPath().path
    }

    /// Runs diskutil, asking for an administrator password only if it fails without one
    @discardableResult
    private func diskutil(_ args: [String]) throws -> String {
        do {
            return try run("/usr/sbin/diskutil", args)
        } catch {
            return try runAsAdmin("/usr/sbin/diskutil", args)
        }
    }

    @discardableResult
    private func run(_ executable: String, _ args: [String]) throws -> String {
        let data = try runData(executable, args)
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    private func runData(_ executable: String, _ args: [String]) throws -> Data {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw AppDataVolumeError.command(String(bytes: output, encoding: .utf8) ?? executable)
        }
        return output
    }

    @discardableResult
    private func runAsAdmin(_ executable: String, _ args: [String]) throws -> String {
        let command = ([executable] + args)
            .map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            .joined(separator: " ")
        let script = "do shell script \""
            + command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            + "\" with administrator privileges"
        return try run("/usr/bin/osascript", ["-e", script])
    }

    // MARK: - Permissions

    /// macOS protects other apps' containers; changing them needs Full Disk Access
    static func isPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(nsError.code) {
            return true
        }
        let posix = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError) ?? nsError
        return posix.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(posix.code)
    }

    static func showFullDiskAccessAlert() {
        Task { @MainActor in
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = NSLocalizedString("dataVolume.fullDiskAccess.title",
                                                  value: "Allow Full Disk Access",
                                                  comment: "")
            alert.informativeText = AppDataVolumeError.needsFullDiskAccess.localizedDescription
            alert.addButton(withTitle: NSLocalizedString("dataVolume.fullDiskAccess.open",
                                                         value: "Open System Settings",
                                                         comment: ""))
            alert.addButton(withTitle: NSLocalizedString("button.Cancel", comment: ""))
            if alert.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
