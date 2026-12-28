//
//  IPA.swift
//  PlayCover
//

import Foundation
import SwiftSoup

public class IPA {
    public let url: URL
    public private(set) var tmpDir: URL?

    public init(url: URL) {
        self.url = url
    }

    /// - Parameter folder: Create the directory on the same volume as this folder, so the
    ///   unpacked app can be moved into it without copying. Falls back to the user's temp folder.
    public func allocateTempDir(near folder: URL? = nil) throws {
        if let folder = folder,
           let nearby = try? FileManager.default.url(for: .itemReplacementDirectory,
                                                     in: .userDomainMask,
                                                     appropriateFor: folder,
                                                     create: true) {
            tmpDir = nearby
            return
        }

        tmpDir = try FileManager.default.url(for: .itemReplacementDirectory,
                                             in: .userDomainMask,
                                             appropriateFor: FileManager.default.temporaryDirectory,
                                             create: true)
    }

    public func releaseTempDir() {
        guard let workDir = tmpDir else {
            return
        }

        FileManager.default.delete(at: workDir)

        tmpDir = nil
    }

    public func removeQuarantine(_ execUrl: URL) throws {
        // -s acts on symbolic links themselves: following them fails on a dangling link and would
        // clear quarantine on files outside the app
        try Shell.run("/usr/bin/xattr", "-r", "-s", "-d", "com.apple.quarantine", execUrl.relativePath)
    }

    /// unzip's messages for entries it left out, e.g. "skipping: x  unsupported compression method 99"
    static func unzipSkippedEntries(_ output: String) -> Bool {
        let markers = ["skipping:", "not extracted", "unsupported compression", "need pk compat", "bad crc"]
        let text = output.lowercased()
        return markers.contains { text.contains($0) }
    }

    /// Unpacks the IPA. unzip's exit status decides: 0 is success and 1 means warnings, which are
    /// accepted unless unzip says it skipped entries.
    public func unzip() throws -> BaseApp {
        guard let workDir = tmpDir else {
            throw PlayCoverError.appCorrupted
        }

        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-oq", url.path, "-d", workDir.path]
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        // Invalid UTF-8, e.g. in a file name, is replaced rather than losing the whole message
        // swiftlint:disable:next optional_data_string_conversion
        let output = String(decoding: try pipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        process.waitUntilExit()

        // An IPA keeps its files' permissions: read-only files would make signing, quarantine
        // removal and cleanup fail. Also after a failed unzip, so the temporary folder can be removed.
        let madeWritable = Result(catching: {
            try Shell.run(print: false, "/bin/chmod", "-R", "u+rwX", workDir.path)
        })

        switch process.terminationStatus {
        case 0:
            break
        case 1 where IPA.unzipSkippedEntries(output):
            // Status 1 also covers entries unzip skipped, which would install an incomplete app
            Log.shared.log("unzip skipped files: \(output)", isError: true)
            throw PlayCoverError.appCorrupted
        case 1:
            Log.shared.log("IPA unpacked with warnings: \(output)")
        default:
            Log.shared.log("unzip failed with status \(process.terminationStatus): \(output)", isError: true)
            // Installer.returnErrorString turns "(disk full?)" into its own alert
            if output.contains("(disk full?)") {
                throw output
            }
            throw PlayCoverError.appCorrupted
        }

        _ = try madeWritable.get()

        return try Installer.fromIPA(detectingAppNameInFolder: workDir.appendingPathComponent("Payload"))
    }

    func packIPABack(app: URL) throws -> URL {
        let payload = app.deletingPathExtension().deletingLastPathComponent()
        let name = app.deletingPathExtension().lastPathComponent

        let newIpa = getDocumentsDirectory()
            .appendingEscapedPathComponent(name)
            .appendingPathExtension("ipa")

        // ditto keeps "Payload/" at the archive root (zip -r stored the full temporary path) and
        // replaces an older export instead of adding to it
        try Shell.run("/usr/bin/ditto", "-c", "-k", "--norsrc", "--noextattr", "--keepParent",
                      payload.path, newIpa.path)

        return newIpa
    }

    private func getDocumentsDirectory() -> URL {
        let paths = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
        let documentsDirectory = paths[0]
        return documentsDirectory
    }

    enum Application {
        case base(BaseApp)
        case store(SourceAppsData)
    }

    private func checkMacOSCompatibility(appID: Int) async -> Bool {
        let urlString = "https://apps.apple.com/us/app/id\(appID)"
        guard let url = URL(string: urlString) else {
            return false
        }

        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                return false
            }

            guard let htmlString = String(data: data, encoding: .utf8) else {
                return false
            }
            let document = try SwiftSoup.parse(htmlString)
            let elements = try document.getElementsByClass("information-list__item__definition__item__definition")
            for element in elements {
                let text = try element.text()
                if text.contains("macOS") {
                    return true
                }
            }
        } catch {
            return false
        }

        return false
    }

    @MainActor
    func checkOfficialMacOS(app: Application) async -> Bool {
        let bundleID: String
        let appID: Int
        switch app {
        case .base(let base):
            bundleID = base.info.bundleIdentifier
            let urlString = "https://itunes.apple.com/lookup?bundleId=\(bundleID)"
            let itunes: ITunesResponse? = await getITunesData(urlString)
            appID = itunes?.results.first?.trackId ?? 0
        case .store(let store):
            bundleID = store.bundleID
            let appLookup = store.itunesLookup
            let stringArray = appLookup.components(separatedBy: CharacterSet.decimalDigits.inverted)
            appID = Int(stringArray.last ?? "0") ?? 0
        }
        let supportMacOS: Bool = await checkMacOSCompatibility(appID: appID)
        let showAlert = InstallPreferences.shared.showAppStorePopup
        if showAlert && supportMacOS {
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("alert.appstore", comment: "")
            alert.informativeText = String(
                format: NSLocalizedString("macos.version", comment: "")
            )
            alert.icon = nil
            alert.showsSuppressionButton = true
            alert.suppressionButton?.toolTip = NSLocalizedString("alert.supression", comment: "String")
            alert.alertStyle = .informational
            alert.addButton(withTitle: NSLocalizedString("alert.install.anyway", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("alert.open.appstore", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("button.Cancel", comment: ""))
            let result = alert.runModal()
            switch result {
            case .alertFirstButtonReturn:
                if let suppressionButton = alert.suppressionButton,
                   suppressionButton.state == .on {
                    InstallPreferences.shared.showAppStorePopup = false
                }
                return false
            case .alertSecondButtonReturn:
                if appID != 0 {
                    guard let urlApp = URL(string:
                                            "itms-apps://apps.apple.com/app/id\(appID)")
                    else {return true}
                    NSWorkspace.shared.open(urlApp)
                }
                return true
            default:
                return true
            }
        }
        return false
    }
}
