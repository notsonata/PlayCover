//
//  AppViewModel.swift
//  PlayCover
//

import AppKit
import Foundation

/// An app installed on a drive that isn't connected, or that was moved away from where it was installed
struct UnavailableApp: Identifiable {
    let record: InstallRecord
    let status: InstallLocationStatus

    var id: String { record.bundleIdentifier }
}

class AppsVM: ObservableObject {

    public static let appDirectory = PlayTools.playCoverContainer.appendingPathComponent("Applications")

    static let shared = AppsVM()

    private init() {
        try? AppsVM.ensureBaseDirectoriesExist()
        PlayTools.installOnSystem()
        observeVolumes()
        fetchApps()
    }

    /// Refresh the library when a drive is connected or ejected, so apps on it appear or grey out
    private func observeVolumes() {
        let center = NSWorkspace.shared.notificationCenter
        let names = [NSWorkspace.didMountNotification,
                     NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification]
        for name in names {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.fetchApps()
            }
        }

        // macOS mounts a reconnected drive's data volumes under /Volumes. Move them back over the
        // apps' data folders.
        center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: nil) { _ in
            Task.detached(priority: .utility) {
                AppDataVolumes.shared.remountAll()
            }
        }
    }

    static func ensureBaseDirectoriesExist() throws {
        try FileManager.default.createDirectory(
            at: appDirectory,
            withIntermediateDirectories: true
        )
    }

    @Published var filteredApps: [PlayApp] = []
    @Published var apps: [PlayApp] = []
    @Published var unavailableApps: [UnavailableApp] = []
    @Published var filteredUnavailableApps: [UnavailableApp] = []
    @Published var searchText: String = ""
    @Published var updatingApps = true

    func fetchApps() {
        Task { @MainActor in
            updatingApps = true

            filteredApps.removeAll()
            apps.removeAll()
            unavailableApps.removeAll()
            filteredUnavailableApps.removeAll()

            do {
                let directoryContents = try FileManager.default
                    .contentsOfDirectory(at: AppsVM.appDirectory, includingPropertiesForKeys: nil, options: [])

                let subdirs = directoryContents.filter { $0.hasDirectoryPath }

                for sub in subdirs {
                    if sub.pathExtension.contains("app") &&
                        FileManager.default.fileExists(atPath: sub.appendingPathComponent("Info")
                                                                  .appendingPathExtension("plist")
                                                                  .path) {
                        let app = PlayApp(appUrl: sub)
                        print("Application installed under:", sub.path)

                        apps.append(app)
                        if searchText.isEmpty || app.searchText.contains(searchText.lowercased()) {
                            filteredApps.append(app)
                        }
                    }
                }
            } catch {
                print(error)
            }

            loadRelocatedApps()

            filteredApps.sort(by: { $0.name.lowercased() < $1.name.lowercased() })

            do {
                if !FileManager.default.fileExists(atPath: PlayApp.bundleIDCacheURL.path),
                   let firstBundleID = apps.first?.info.bundleIdentifier {
                    try "\(firstBundleID)\n"
                        .write(to: PlayApp.bundleIDCacheURL, atomically: false, encoding: .utf8)
                }

                for bundleId in apps.map({ $0.info.bundleIdentifier })
                    where !(try PlayApp.bundleIDCache).contains(bundleId) {
                    if let bundleID = "\(bundleId)\n".data(using: .utf8) {
                        let cacheFile = try FileHandle(forUpdating: PlayApp.bundleIDCacheURL)
                        try cacheFile.seekToEnd()
                        try cacheFile.write(contentsOf: bundleID)
                        try cacheFile.close()
                    }
                }
            } catch {
                Log.shared.error(error)
            }

            updatingApps = false
        }
    }

    /// Adds apps installed outside the default folder. Ones that can't be reached are listed as unavailable.
    @MainActor
    private func loadRelocatedApps() {
        let installed = Set(apps.map { $0.info.bundleIdentifier })
        let query = searchText.lowercased()

        for record in InstallLocations.shared.records where !installed.contains(record.bundleIdentifier) {
            let status = InstallLocations.shared.status(of: record)

            if case .available(let url) = status {
                let app = PlayApp(appUrl: url)
                print("Application installed under:", url.path)
                apps.append(app)
                if query.isEmpty || app.searchText.contains(query) {
                    filteredApps.append(app)
                }
                InstallLocations.shared.refresh(record, from: app)
            } else {
                let unavailable = UnavailableApp(record: record, status: status)
                unavailableApps.append(unavailable)
                if query.isEmpty || record.name.lowercased().contains(query) {
                    filteredUnavailableApps.append(unavailable)
                }
                PlayApp.removeAlias(named: record.name)
            }
        }

        filteredUnavailableApps.sort(by: { $0.record.name.lowercased() < $1.record.name.lowercased() })
    }
}
