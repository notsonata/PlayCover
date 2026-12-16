//
//  InstallLocationPicker.swift
//  PlayCover
//
//  Asks where a new app should be installed.
//

import AppKit
import Foundation

enum InstallLocationPicker {
    private enum Choice {
        case folder(URL)
        case chooseFolder
        case cancel
    }

    /// Returns the folder the app in `ipaURL` should be installed into, or nil if the user cancelled.
    /// Apps that are already installed keep their current folder, so updates don't ask again.
    static func chooseFolder(for ipaURL: URL) -> URL? {
        onMain { () -> URL? in
            let peek = peekInfo(ipaURL)

            if let bundleID = peek?.bundleIdentifier, let folder = currentFolder(of: bundleID) {
                return folder
            }

            guard InstallPreferences.shared.askInstallLocation else {
                return AppsVM.appDirectory
            }

            return prompt(appName: peek?.name)
        }
    }

    /// Where an installed copy of the app lives now, if one can be reached
    private static func currentFolder(of bundleID: String) -> URL? {
        if let record = InstallLocations.shared.record(for: bundleID),
           case .available(let appURL) = InstallLocations.shared.status(of: record) {
            return appURL.deletingLastPathComponent()
        }

        let internalCopy = AppsVM.appDirectory
            .appendingEscapedPathComponent(bundleID)
            .appendingPathExtension("app")
        if InstallLocations.shared.record(for: bundleID) == nil,
           FileManager.default.fileExists(atPath: internalCopy.path) {
            return AppsVM.appDirectory
        }

        return nil
    }

    private static func prompt(appName: String?) -> URL? {
        while true {
            let alert = NSAlert()
            alert.messageText = String(
                format: NSLocalizedString("installLocation.title",
                                          value: "Where do you want to install %@?",
                                          comment: ""),
                appName ?? NSLocalizedString("installLocation.thisApp", value: "this app", comment: ""))
            alert.informativeText = NSLocalizedString(
                "installLocation.message",
                value: "Apps on an external drive stay in your library while the drive is disconnected, "
                    + "but can't be opened until you connect it again. "
                    + "On APFS drives, game data is stored on the same drive after the first launch.",
                comment: "")
            alert.alertStyle = .informational
            let choices = addButtons(to: alert)

            let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard choices.indices.contains(index) else { return nil }

            switch choices[index] {
            case .folder(let folder):
                return folder
            case .cancel:
                return nil
            case .chooseFolder:
                guard let folder = runOpenPanel() else { continue }
                do {
                    try InstallLocations.validate(folder: folder)
                    if !InstallLocations.isDefault(folder) {
                        InstallLocations.lastUsedFolder = folder
                    }
                    return folder
                } catch {
                    showError(error)
                }
            }
        }
    }

    /// Adds a button per choice and returns the choices in button order
    private static func addButtons(to alert: NSAlert) -> [Choice] {
        var choices: [Choice] = []

        alert.addButton(withTitle: NSLocalizedString("installLocation.default",
                                                     value: "PlayCover Folder",
                                                     comment: ""))
        choices.append(.folder(AppsVM.appDirectory))

        if let last = InstallLocations.lastUsedFolder,
           !InstallLocations.isDefault(last),
           (try? InstallLocations.validate(folder: last)) != nil {
            alert.addButton(withTitle: label(for: last))
            choices.append(.folder(last))
        }

        alert.addButton(withTitle: NSLocalizedString("installLocation.choose",
                                                     value: "Choose Folder…",
                                                     comment: ""))
        choices.append(.chooseFolder)

        alert.addButton(withTitle: NSLocalizedString("button.Cancel", comment: ""))
        choices.append(.cancel)

        return choices
    }

    private static func label(for folder: URL) -> String {
        if let volume = InstallLocations.volumeName(of: folder) {
            return String(format: NSLocalizedString("installLocation.lastOnVolume",
                                                    value: "%@ on “%@”",
                                                    comment: ""),
                          folder.lastPathComponent, volume)
        }
        return folder.lastPathComponent
    }

    private static func runOpenPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.title = NSLocalizedString("installLocation.panelTitle",
                                        value: "Choose Install Location",
                                        comment: "")
        panel.prompt = NSLocalizedString("installLocation.panelPrompt", value: "Install Here", comment: "")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let last = InstallLocations.lastUsedFolder {
            panel.directoryURL = last
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("installLocation.error.title",
                                              value: "Can't install to this folder",
                                              comment: "")
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("button.OK", comment: ""))
        alert.runModal()
    }

    /// Reads the bundle ID and name from the IPA without unpacking all of it
    private static func peekInfo(_ ipaURL: URL) -> (bundleIdentifier: String, name: String)? {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        defer { FileManager.default.delete(at: workDir) }

        do {
            let listing = try Shell.run(print: false, "/usr/bin/zipinfo", "-1", ipaURL.path)
            // Only the top-level app's Info.plist, not ones of nested extensions or watch apps
            guard let entry = listing.split(whereSeparator: \.isNewline).map(String.init).first(where: {
                $0.range(of: #"^Payload/[^/]+\.app/Info\.plist$"#, options: .regularExpression) != nil
            }) else { return nil }

            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            // unzip treats these as wildcards, so escape them to match the entry literally
            let literal = entry.replacingOccurrences(of: #"([\[\]*?\\])"#,
                                                     with: #"\\$1"#,
                                                     options: .regularExpression)
            try Shell.run(print: false, "/usr/bin/unzip", "-oqj", ipaURL.path, literal, "-d", workDir.path)
        } catch {
            return nil
        }

        guard let info = NSDictionary(contentsOf: workDir.appendingPathComponent("Info.plist")),
              let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty else { return nil }

        let displayName = info["CFBundleDisplayName"] as? String ?? ""
        let bundleName = info["CFBundleName"] as? String ?? ""
        return (bundleID, displayName.isEmpty ? bundleName : displayName)
    }

    private static func onMain<T>(_ body: () -> T) -> T {
        Thread.isMainThread ? body() : DispatchQueue.main.sync(execute: body)
    }
}
