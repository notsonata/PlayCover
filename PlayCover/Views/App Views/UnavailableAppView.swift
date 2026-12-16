//
//  UnavailableAppView.swift
//  PlayCover
//
//  Library entry for an app whose drive is disconnected or whose bundle was moved.
//

import SwiftUI
import UniformTypeIdentifiers

struct UnavailableAppView: View {
    let app: UnavailableApp
    let isList: Bool

    @State private var icon: NSImage?

    var body: some View {
        Group {
            if isList {
                listBody
            } else {
                gridBody
            }
        }
        .help(statusText)
        .contentShape(Rectangle())
        .gesture(TapGesture(count: 2).onEnded {
            showUnavailableAlert()
        })
        .contextMenu {
            Button(NSLocalizedString("unavailableApp.locate", value: "Locate App…", comment: ""),
                   systemImage: "magnifyingglass") {
                locate()
            }
            Divider()
            Button(NSLocalizedString("unavailableApp.forget", value: "Remove from Library", comment: ""),
                   systemImage: "minus.circle") {
                forget()
            }
        }
        .task {
            icon = InstallLocations.shared.icon(for: app.record.bundleIdentifier)
        }
    }

    private var listBody: some View {
        HStack(alignment: .center, spacing: 0) {
            iconView
                .frame(width: 30, height: 30)
                .cornerRadius(7.5)
                .padding(.horizontal, 15)
                .padding(.vertical, 5)

            Text(app.record.name)
                .foregroundColor(.secondary)
            Image(systemName: "externaldrive.badge.xmark")
                .foregroundColor(.secondary)
                .padding(.leading, 10)
            Spacer()
            Text(statusText)
                .padding(.horizontal, 15)
                .foregroundColor(.secondary)
        }
    }

    private var gridBody: some View {
        VStack {
            iconView
                .cornerRadius(15)
                .frame(width: 60, height: 60)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "externaldrive.badge.xmark")
                        .padding(3)
                        .background(.regularMaterial, in: Circle())
                        .offset(x: 6, y: 6)
                }

            Text(app.record.name)
                .lineLimit(1)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .foregroundColor(.secondary)
                .frame(height: 20)
        }
        .frame(width: 130, height: 130)
    }

    private var iconView: some View {
        Group {
            if let icon = icon {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
            } else {
                Rectangle()
                    .fill(.regularMaterial)
            }
        }
        .saturation(0)
        .opacity(0.5)
    }

    private var driveName: String {
        app.record.volumeName
            ?? NSLocalizedString("unavailableApp.externalDrive", value: "external drive", comment: "")
    }

    private var statusText: String {
        switch app.status {
        case .missing:
            return NSLocalizedString("unavailableApp.missing",
                                     value: "Not found where it was installed",
                                     comment: "")
        default:
            return String(format: NSLocalizedString("unavailableApp.disconnected",
                                                    value: "“%@” is not connected",
                                                    comment: ""),
                          driveName)
        }
    }

    private func showUnavailableAlert() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        switch app.status {
        case .missing:
            alert.messageText = String(format: NSLocalizedString("unavailableApp.missing.title",
                                                                 value: "Can't find %@",
                                                                 comment: ""),
                                       app.record.name)
            alert.informativeText = String(
                format: NSLocalizedString("unavailableApp.missing.message",
                                          value: "It was installed at %@. If you moved it, use Locate App.",
                                          comment: ""),
                app.record.appPath)
        default:
            alert.messageText = String(format: NSLocalizedString("unavailableApp.disconnected.title",
                                                                 value: "%@ is on “%@”",
                                                                 comment: ""),
                                       app.record.name, driveName)
            alert.informativeText = NSLocalizedString("unavailableApp.disconnected.message",
                                                      value: "Connect the drive to play.",
                                                      comment: "")
        }
        alert.addButton(withTitle: NSLocalizedString("button.OK", comment: ""))
        alert.runModal()
    }

    private func locate() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = app.record.appURL.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let info = NSDictionary(contentsOf: url.appendingPathComponent("Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == app.record.bundleIdentifier else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(format: NSLocalizedString("unavailableApp.wrongApp",
                                                                 value: "That isn't %@",
                                                                 comment: ""),
                                       app.record.name)
            alert.informativeText = String(
                format: NSLocalizedString("unavailableApp.wrongApp.message",
                                          value: "Choose the app with the bundle ID %@.",
                                          comment: ""),
                app.record.bundleIdentifier)
            alert.addButton(withTitle: NSLocalizedString("button.OK", comment: ""))
            alert.runModal()
            return
        }

        InstallLocations.shared.relocate(app.record.bundleIdentifier, to: url)
        AppsVM.shared.fetchApps()
    }

    private func forget() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(format: NSLocalizedString("unavailableApp.forget.title",
                                                             value: "Remove %@ from your library?",
                                                             comment: ""),
                                   app.record.name)
        alert.informativeText = NSLocalizedString(
            "unavailableApp.forget.message",
            value: "The app stays on the drive. To add it back, install it again.",
            comment: "")
        let remove = alert.addButton(withTitle: NSLocalizedString("unavailableApp.forget.confirm",
                                                                  value: "Remove",
                                                                  comment: ""))
        remove.hasDestructiveAction = true
        alert.addButton(withTitle: NSLocalizedString("button.Cancel", comment: ""))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        InstallLocations.shared.forget(app.record.bundleIdentifier)
        AppsVM.shared.fetchApps()
    }
}
