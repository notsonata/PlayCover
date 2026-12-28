//
//  PlayAppExtensions.swift
//  PlayCover
//
//  Created by TheMoonThatRises on 10/2/23.
//

import Foundation

extension PlayApp {
    /// Removes the Discord socket links PlayCover made in a game's Data/tmp: only its immediate
    /// children that are symbolic links named discord-ipc-<number>, never the game's own files
    static func removeDiscordLinks(inData data: URL) {
        // A Data or tmp that's itself a link leads to another folder: never clean that up. Opening
        // both without following links, tmp relative to Data, also keeps either from being swapped
        // for a link while this runs.
        let dataFolder = open(data.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dataFolder >= 0 else { return }
        defer { close(dataFolder) }
        let folder = openat(dataFolder, "tmp", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard folder >= 0 else { return }
        defer { close(folder) }
        // Only names are read by path; every check and removal goes through the descriptor
        let tmp = data.appendingPathComponent("tmp")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: tmp.path) else { return }
        for name in names where name.range(of: "^discord-ipc-[0-9]+$", options: .regularExpression) != nil {
            // The entry's own type, not what it points to
            var info = stat()
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFLNK else { continue }
            // unlink(2) never removes a folder, even one put in the link's place since the check
            if unlinkat(folder, name, 0) != 0 {
                print("failed to remove discord ipc: \(String(cString: strerror(errno)))")
            }
        }
    }

    /// True if `url` is a folder and not a link to one. lstat(2) doesn't follow a link.
    static func isRealFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// Links Discord's socket into the game's Data/tmp, when Discord activity is on. Called at launch
    /// only: the library never reads inside a game's container.
    func loadDiscordIPC() {
        guard self.container.doesExist() else { return }
        let enabled = self.settings.settings.discordActivity.enable
        let appData = self.container.containerUrl.appendingPathComponent("Data")
        let appTmp = appData.appendingPathComponent("tmp")

        // A linked Data or tmp leads somewhere else: make and remove nothing there
        guard PlayApp.isRealFolder(appData) else { return }
        if enabled {
            try? FileManager.default.createDirectory(at: appTmp, withIntermediateDirectories: false)
        }
        guard PlayApp.isRealFolder(appTmp) else { return }

        // Links from an earlier launch may lead to a socket Discord no longer uses
        PlayApp.removeDiscordLinks(inData: appData)

        guard enabled else { return }

        let userTmp = FileManager.default.temporaryDirectory.path

        for ipcPort in 0..<10 {
            let socketPath = userTmp + "/discord-ipc-\(ipcPort)"
            if FileManager.default.fileExists(atPath: socketPath) {
                do {
                    try FileManager.default.createSymbolicLink(atPath: appTmp
                        .appendingPathComponent("discord-ipc-\(ipcPort)").path,
                                                               withDestinationPath: socketPath)
                    print("Successfully linked discordipc for \(self.info.bundleIdentifier)")
                    return
                } catch {
                    print(error)
                    continue
                }
            }
        }

        print("Unable to link discordipc for \(self.info.bundleIdentifier)")
    }

    func createAlias() {
        do {
            try FileManager.default.createDirectory(atPath: aliasURL.path,
                                                    withIntermediateDirectories: true,
                                                    attributes: nil)
            url.enumerateContents(options: [.skipsSubdirectoryDescendants]) { ctxUrl, _ in
                let aliasItem = self.aliasURL.appendingPathComponent(ctxUrl.lastPathComponent)

                // LaunchServices on macOS 27 will not open the alias while Info.plist is a
                // symlink: it fails with -54 (permErr) and the user sees "does not have
                // permission to open (null)". A real copy is enough, and it stays current
                // because the alias is rebuilt on every PlayApp init and before every launch.
                if ctxUrl.lastPathComponent == "Info.plist" {
                    try FileManager.default.copyItem(at: ctxUrl, to: aliasItem)
                } else {
                    try FileManager.default.createSymbolicLink(at: aliasItem,
                                                               withDestinationURL: ctxUrl)
                }
            }
        } catch {
            Log.shared.log(error.localizedDescription)
        }
    }

    func removeAlias() {
        FileManager.default.delete(at: aliasURL)
    }

    /// Removes the Launchpad alias of an app that can't be reached, so it doesn't point at a missing drive
    static func removeAlias(named name: String) {
        FileManager.default.delete(at: aliasDirectory.appendingPathComponent(name).appendingPathExtension("app"))
    }

    /// Run after the app quits. Its first launch creates the container, so fixes that need it happen here.
    func runAfterExitTasks() {
        NestedDataPathFix.apply(container: container.containerUrl)
        moveDataToDriveIfNeeded()
    }

    /// The first launch creates the app's container. Move it to the app's drive once the app quits.
    func moveDataToDriveIfNeeded() {
        guard moveDataAfterExit else { return }
        moveDataAfterExit = false
        do {
            _ = try AppDataVolumes.shared.prepare(self)
        } catch {
            AppDataVolumes.report(error)
        }
    }
}
