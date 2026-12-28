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
    case passwordCancelled
    case restoreFailed(backup: String, reason: String)
    /// `primary` went wrong, then cleaning up after it failed too. Kept whole so it's still classified.
    case cleanupFailed(primary: Error, cleanup: String)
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
            // An entry that no longer matches PlayCover can still show as on, so it has to be added again
            return NSLocalizedString(
                "dataVolume.error.fullDiskAccessReadd",
                value: "PlayCover needs Full Disk Access to keep a game's data on its drive, and macOS "
                    + "refused it. Turn PlayCover on in System Settings > Privacy & Security > Full Disk "
                    + "Access. If PlayCover is already listed and on, select it and remove it with the "
                    + "minus (−) button, then add /Applications/PlayCover.app again with the plus (+) "
                    + "button. Then quit and reopen PlayCover.",
                comment: "")
        case .passwordCancelled:
            return NSLocalizedString(
                "dataVolume.error.passwordCancelled",
                value: "The game's data volume wasn't mounted because the administrator password prompt "
                    + "was cancelled. Launch the game again and enter your password to continue.",
                comment: "")
        case .restoreFailed(let backup, let reason):
            return String(format: NSLocalizedString(
                "dataVolume.error.restoreFailed",
                value: "Moving the game's data to its drive failed, and PlayCover couldn't put the data "
                    + "back. Nothing was deleted: the game's data is in “%@” and on the new volume. %@",
                comment: ""), backup, reason)
        case .notAPFS:
            return NSLocalizedString(
                "dataVolume.error.notAPFS",
                value: "Game data can only be stored on APFS drives.",
                comment: "")
        case .cleanupFailed(let primary, let cleanup):
            return primary.localizedDescription + "\n" + cleanup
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

    /// Whether any game keeps its data on a volume
    var hasEntries: Bool {
        synchronized { !storage.isEmpty }
    }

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
            } catch where AppDataVolumes.isPermissionError(error)
                        && PermissionsSetup.checkFullDiskAccess() != .granted {
                // With Full Disk Access granted the refusal has another cause: the error itself says which
                AppDataVolumes.showFullDiskAccessSetup(launchBlocked: app.name, error: error)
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
        } catch AppDataVolumeError.restoreFailed(let backup, let reason) {
            // The data wasn't put back, so the game must not start with an empty Data folder
            throw AppDataVolumeError.restoreFailed(backup: backup, reason: reason)
        } catch AppDataVolumeError.notAPFS {
            Log.shared.log("\(bundleID) is on a drive that isn't APFS, so its data stays on this Mac")
            return .notManaged
        } catch where AppDataVolumes.isPermissionError(error)
                    && PermissionsSetup.checkFullDiskAccess() != .granted {
            AppDataVolumes.showFullDiskAccessSetup(moveSkipped: app.name, error: error)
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
            // Mounted by an earlier launch that may have stopped before making it writable
            try ensureWritableOrUnmount(entry, dataURL)
            return
        }
        if !mountPoint.isEmpty {
            try diskutil(["unmount", entry.volumeUUID])
        }

        try prepareMountPoint(dataURL)
        do {
            try run("/usr/sbin/diskutil",
                    ["mount", "-mountOptions", "nobrowse", "-mountPoint", dataURL.path, entry.volumeUUID])
        } catch let diskutilError {
            // macOS's disk service may refuse to mount inside another app's container, which macOS
            // protects. Mounting the volume directly works, but needs an administrator password.
            guard let device = info["DeviceIdentifier"] as? String, !device.isEmpty else { throw diskutilError }
            Log.shared.log("diskutil couldn't mount \(entry.volumeName): \(diskutilError). Mounting it directly.")
            do {
                try runAsAdmin("/sbin/mount_apfs", ["-o", "nobrowse", "/dev/\(device)", dataURL.path])
            } catch {
                throw AppDataVolumes.mountError(diskutil: diskutilError, direct: error)
            }
        }
        try ensureWritableOrUnmount(entry, dataURL)
    }

    /// The Data folder must exist and be empty, or mounting hides what's in it
    private func prepareMountPoint(_ dataURL: URL) throws {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: dataURL.path) {
            try fileManager.createDirectory(at: dataURL, withIntermediateDirectories: true)
            return
        }

        removeDiscordLinks(in: dataURL)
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

    /// Older versions linked Discord's socket into Data/tmp whenever they loaded the app list, also
    /// while the volume wasn't mounted. Those links aren't game data: remove them, and the tmp folder
    /// if nothing else is in it, so it isn't moved aside on every launch. The launch links them again
    /// once the volume is mounted.
    private func removeDiscordLinks(in dataURL: URL) {
        let fileManager = FileManager.default
        let tmpURL = dataURL.appendingPathComponent("tmp")
        // A linked Data or tmp leads somewhere else: leave it and whatever it points to alone
        guard PlayApp.isRealFolder(dataURL), PlayApp.isRealFolder(tmpURL) else { return }
        PlayApp.removeDiscordLinks(inData: dataURL)
        guard let items = try? fileManager.contentsOfDirectory(atPath: tmpURL.path),
              items.allSatisfy({ $0 == ".DS_Store" }) else { return }
        do {
            try removeEmptyFolder(tmpURL)
        } catch {
            Log.shared.log("Couldn't remove the empty tmp folder in \(dataURL.path): \(error)")
        }
    }

    // MARK: - Creating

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

            try copyToVolume(entry, from: sourceData)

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
                // Keeps the record, and with it the volume, unless the data is back in place
                try rollBack(entry, dataURL: dataURL, oldData: oldData, cause: error)
                synchronized { _ = storage.removeValue(forKey: bundleID) }
                save()
                throw error
            }

            // The data is on the drive now, so free the space on this Mac
            FileManager.default.delete(at: oldData)
            Log.shared.log("Moved data for \(bundleID) to volume \(volumeName)")
        } catch {
            if self.entry(for: bundleID) == nil {
                do {
                    try diskutil(["apfs", "deleteVolume", uuid])
                } catch let deleteError {
                    throw AppDataVolumes.withCleanupFailure(error, deleteError)
                }
            }
            throw error
        }
    }

    /// Copies the data onto the new volume through a temporary mount point. The volume is unmounted
    /// again on any failure, so a failed delete afterwards can't leave it mounted.
    private func copyToVolume(_ entry: Entry, from sourceData: URL) throws {
        let staging = AppDataVolumes.stagingDirectory.appendingEscapedPathComponent(entry.bundleIdentifier)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try diskutil(["mount", "-mountOptions", "nobrowse", "-mountPoint", staging.path, entry.volumeUUID])
        try ensureWritableOrUnmount(entry, staging)
        do {
            try run("/usr/bin/ditto", [sourceData.path, staging.path])
        } catch {
            do {
                try unmount(entry, from: staging, knownMounted: true)
            } catch let unmountError {
                throw AppDataVolumes.withCleanupFailure(error, unmountError)
            }
            throw error
        }
        try diskutil(["unmount", entry.volumeUUID])
        FileManager.default.delete(at: staging)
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
    // MARK: - Unmounting and rolling back

    /// A game must not run on data it can't write: if the volume can't be made writable, unmount it
    private func ensureWritableOrUnmount(_ entry: Entry, _ dataURL: URL) throws {
        do {
            try ensureWritable(dataURL)
        } catch {
            do {
                // Only ever called right after the volume was mounted at dataURL, or found there
                try unmount(entry, from: dataURL, knownMounted: true)
            } catch let unmountError {
                Log.shared.log("Couldn't unmount \(entry.volumeName) after it stayed read-only: \(unmountError)")
                throw AppDataVolumes.withCleanupFailure(error, unmountError)
            }
            throw error
        }
    }

    /// `error`, with what then went wrong cleaning up after it added, so neither is hidden
    private static func withCleanupFailure(_ error: Error, _ cleanup: Error) -> Error {
        AppDataVolumeError.cleanupFailed(primary: error, cleanup: cleanup.localizedDescription)
    }

    /// Unmounts the volume and checks that nothing is mounted at the Data folder any more
    /// `knownMounted`: the volume was just mounted there, so try to unmount it even if diskutil's
    /// info about it can't be read
    private func unmount(_ entry: Entry, from dataURL: URL, knownMounted: Bool = false) throws {
        let mountPoint = volumeInfo(entry.volumeUUID)?["MountPoint"] as? String ?? ""
        if !mountPoint.isEmpty {
            try diskutil(["unmount", entry.volumeUUID])
        } else if knownMounted {
            // No password prompt here: whether it worked is checked below either way
            _ = try? run("/usr/sbin/diskutil", ["unmount", entry.volumeUUID])
        }
        let stillMounted = !(volumeInfo(entry.volumeUUID)?["MountPoint"] as? String ?? "").isEmpty
        let volume = try? dataURL.resourceValues(forKeys: [.volumeURLKey]).volume
        // Both probes can fail quietly, so also require proof that Data isn't a mount point
        if stillMounted || volume.map({ samePath($0.path, dataURL.path) }) == true
            || isMountPoint(dataURL) != false {
            throw AppDataVolumeError.command("\(entry.volumeName) is still mounted at \(dataURL.path)")
        }
    }

    /// False only when `url` is proven not to be a mount point: it doesn't exist, or it's on the
    /// same device as the folder holding it and its file system is mounted elsewhere.
    /// Nil if that can't be checked.
    private func isMountPoint(_ url: URL) -> Bool? {
        var own = stat()
        var parent = stat()
        guard lstat(url.path, &own) == 0 else { return errno == ENOENT ? false : nil }
        guard stat(url.deletingLastPathComponent().path, &parent) == 0 else { return nil }
        if own.st_dev != parent.st_dev { return true }
        // Volumes of one volume group share a device number, so also ask where it's mounted
        var fileSystem = statfs()
        guard statfs(url.path, &fileSystem) == 0 else { return nil }
        let mountedOn = withUnsafePointer(to: &fileSystem.f_mntonname) { name in
            name.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return samePath(mountedOn, url.path)
    }

    /// Removes a folder only if it's empty but for a .DS_Store. Both steps go through descriptors
    /// opened without following links, so a link put in place of the folder is refused and nothing
    /// it points to is touched. Removing the folder refuses one that isn't empty, so anything
    /// written to it meanwhile is kept.
    private func removeEmptyFolder(_ url: URL) throws {
        let posixError = { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { throw posixError() }
        defer { close(parent) }
        let folder = openat(parent, url.lastPathComponent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard folder >= 0 else { throw posixError() }
        var info = stat()
        if fstatat(folder, ".DS_Store", &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG {
            // Without AT_REMOVEDIR this never removes a folder, and a link is removed, not followed
            unlinkat(folder, ".DS_Store", 0)
        }
        close(folder)
        guard unlinkat(parent, url.lastPathComponent, AT_REMOVEDIR) == 0 else { throw posixError() }
    }

    /// The direct mount's error, unless the cancelled password prompt or a permission error in
    /// either attempt explains the failure better
    private static func mountError(diskutil: Error, direct: Error) -> Error {
        if case AppDataVolumeError.passwordCancelled = direct { return direct }
        if case AppDataVolumeError.command(let first) = diskutil,
           case AppDataVolumeError.command(let second) = direct {
            return AppDataVolumeError.command(first + "\n" + second)
        }
        return isPermissionError(diskutil) && !isPermissionError(direct) ? diskutil : direct
    }

    /// Puts the data from this Mac back after mounting the new volume failed. Never deletes more
    /// than an empty mount point: if a step fails, the backup and the volume both stay.
    private func rollBack(_ entry: Entry, dataURL: URL, oldData: URL, cause: Error) throws {
        let fileManager = FileManager.default
        do {
            // A linked Data leads somewhere else, which the checks below can't vouch for
            var info = stat()
            if lstat(dataURL.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
                throw AppDataVolumeError.command("\(dataURL.path) is a link")
            }
            try unmount(entry, from: dataURL)
            if fileManager.fileExists(atPath: dataURL.path) {
                let contents = try fileManager.contentsOfDirectory(atPath: dataURL.path)
                guard contents.allSatisfy({ $0 == ".DS_Store" }) else {
                    throw AppDataVolumeError.command("\(dataURL.path) isn't empty")
                }
                try removeEmptyFolder(dataURL)
            }
            try fileManager.moveItem(at: oldData, to: dataURL)
        } catch {
            Log.shared.log("Couldn't restore data for \(entry.bundleIdentifier) after \(cause): \(error)",
                           isError: true)
            let reason = cause.localizedDescription + " " + error.localizedDescription
            throw AppDataVolumeError.restoreFailed(backup: oldData.path, reason: reason)
        }
    }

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
        // Owning it isn't enough if its permissions or ACL still refuse writing
        guard access(url.path, W_OK) == 0 else {
            throw AppDataVolumeError.command("\(url.path) isn't writable")
        }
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
        do {
            return try run("/usr/bin/osascript", ["-e", script])
        } catch AppDataVolumeError.command(let output) where output.contains("(-128)") {
            // osascript reports "User canceled. (-128)" when the password prompt is dismissed
            throw AppDataVolumeError.passwordCancelled
        }
    }

    // MARK: - Permissions

    /// macOS protects other apps' containers; changing them needs Full Disk Access
    static func isPermissionError(_ error: Error) -> Bool {
        // What went wrong first decides, not the cleanup that failed after it
        if case AppDataVolumeError.cleanupFailed(let primary, _) = error {
            return isPermissionError(primary)
        }
        // diskutil and mount_apfs (also through osascript) report a refused mount in their output,
        // e.g. "mount_apfs: volume could not be mounted: Operation not permitted (77)"
        if case AppDataVolumeError.command(let output) = error {
            return output.localizedCaseInsensitiveContains("not permitted")
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(nsError.code) {
            return true
        }
        let posix = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError) ?? nsError
        return posix.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(posix.code)
    }

    /// The game didn't start, because its data volume couldn't be mounted
    static func showFullDiskAccessSetup(launchBlocked app: String, error: Error) {
        let format = NSLocalizedString(
            "permissions.context.launchBlocked",
            value: "%@ didn't start: its data is on the drive and PlayCover needs Full Disk Access to "
                + "mount it. Allow it, then launch again.",
            comment: "")
        showFullDiskAccessSetup(String(format: format, app), error: error)
    }

    /// The game's data wasn't moved to its drive, and stays on this Mac until the next try
    static func showFullDiskAccessSetup(moveSkipped app: String, error: Error) {
        let format = NSLocalizedString(
            "permissions.context.moveSkipped",
            value: "%@'s data stays on this Mac for now; it moves to the drive after you allow Full Disk Access.",
            comment: "")
        showFullDiskAccessSetup(String(format: format, app), error: error)
    }

    /// Opens the permissions setup screen instead of an alert of its own, saying at the top what
    /// happened. What went wrong cleaning up is added, so it isn't lost behind the missing
    /// permission; the whole error goes to the log.
    private static func showFullDiskAccessSetup(_ message: String, error: Error) {
        Log.shared.log(error.localizedDescription, isError: true)
        var context = message
        if case AppDataVolumeError.cleanupFailed(_, let cleanup) = error {
            context += "\n" + cleanup
        }
        PermissionsSetup.shared.show(context: context)
    }

    /// Shows an error, except a missing Full Disk Access: the permissions setup screen is already
    /// open for it, and an alert on top would only repeat it
    static func report(_ error: Error) {
        if case AppDataVolumeError.needsFullDiskAccess = error {
            Log.shared.log(error.localizedDescription, isError: true)
        } else {
            Log.shared.error(error)
        }
    }
}
