//
//  VersionFooter.swift
//  PlayCover
//
//  Which build this is, at the bottom of the sidebar: the version and the build number (the fork's
//  commit count, so it goes up with every change). Hovering shows the commits, clicking copies them.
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
        Text(copied
             ? NSLocalizedString("version.copied", value: "Copied", comment: "")
             : "v\(VersionFooter.version) (\(VersionFooter.build))")
            .font(.caption2.monospacedDigit())
            .foregroundColor(.secondary)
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
            // The commits are there when needed, without cluttering the sidebar
            .help(VersionFooter.summary)
    }
}
