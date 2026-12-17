//
//  VersionFooter.swift
//  PlayCover
//
//  Which build this is, at the bottom of the sidebar: the version, the build number (the fork's
//  commit count, so it goes up with every change), and the commits of PlayCover and PlayTools.
//  Clicking copies it, for bug reports.
//

import SwiftUI

struct VersionFooter: View {
    @State private var copied = false

    private static let info = Bundle.main.infoDictionary ?? [:]

    private static func value(_ key: String) -> String? {
        guard let value = info[key] as? String, !value.isEmpty, !value.hasPrefix("$(") else { return nil }
        return value
    }

    static let version = value("CFBundleShortVersionString") ?? "?"
    static let build = value("CFBundleVersion") ?? "?"
    static let forkCommit = value("PCForkCommit")
    static let playToolsCommit = value("PCPlayToolsCommit")

    static var summary: String {
        var text = "PlayCover \(version) (\(build))"
        if let forkCommit = forkCommit {
            text += ", fork \(forkCommit)"
        }
        if let playToolsCommit = playToolsCommit {
            text += ", PlayTools \(playToolsCommit)"
        }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(copied
                 ? NSLocalizedString("version.copied", value: "Copied", comment: "")
                 : "PlayCover \(VersionFooter.version) · build \(VersionFooter.build)")
            if let forkCommit = VersionFooter.forkCommit {
                Text("fork \(forkCommit)" + (VersionFooter.playToolsCommit.map { " · PlayTools \($0)" } ?? ""))
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundColor(.secondary)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(VersionFooter.summary, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        }
        .help(NSLocalizedString("version.help", value: "Click to copy the version, for bug reports", comment: ""))
    }
}
