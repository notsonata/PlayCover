//
//  PermissionsSetupView.swift
//  PlayCover
//
//  One place that asks for every permission PlayCover uses, instead of prompts and alerts
//  showing up on their own while it starts or launches a game.
//

// swiftlint:disable file_length

import AppKit
import Combine
import SwiftUI
import UserNotifications

final class PermissionsSetup: ObservableObject {
    static let shared = PermissionsSetup()

    @Published var isShown = false
    /// Filled in once the first check, which runs off the main thread, is done
    @Published private(set) var hasFullDiskAccess = PermissionState.unknown
    @Published private(set) var hasScreenRecording = CGPreflightScreenCaptureAccess()
    @Published private(set) var hasNotifications = false
    @Published private(set) var notificationsAsked = false
    /// Screen Recording only takes effect once PlayCover is reopened
    @Published private(set) var screenRecordingRequested = false
    /// A game PlayCover may be waiting on is running: quitting now would skip what runs after it quits
    @Published private(set) var gamesRunning = false
    /// What just happened that sent the user here, shown at the top of the sheet
    @Published private(set) var context: String?

    /// Published (not @AppStorage) so the checkbox redraws; saved on every change
    @Published var dontAskAtLaunch = UserDefaults.standard.bool(forKey: "PermissionsSetupDontAsk") {
        didSet { UserDefaults.standard.set(dontAskAtLaunch, forKey: "PermissionsSetupDontAsk") }
    }

    static let fullDiskAccessURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    static let screenRecordingURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    static let notificationsURL = "x-apple.systempreferences:com.apple.preference.notifications"

    private var probingFullDiskAccess = false
    /// Waiting on the Full Disk Access check in flight, run once it has published its answer
    private var probeCompletions: [() -> Void] = []

    /// Full Disk Access is only needed to keep game data on the game's drive
    var needsFullDiskAccess: Bool {
        InstallPreferences.shared.storeDataWithApp || AppDataVolumes.shared.hasEntries
    }

    /// An unknown Full Disk Access doesn't hold the user up, and Screen Recording only counts where
    /// PlayCover can capture games with it
    var requiredGranted: Bool {
        (hasFullDiskAccess != .missing || !needsFullDiskAccess)
            && (hasScreenRecording || !GameScreenCapture.isSupported)
    }

    private init() {}

    /// At launch, only when something required is missing and the user didn't turn this off
    func showAtLaunchIfNeeded() {
        refresh {
            if !self.dontAskAtLaunch && !self.requiredGranted {
                self.isShown = true
            }
        }
    }

    /// `context`: what just happened, e.g. a game that didn't start for lack of a permission.
    /// Without one, an open sheet keeps the context it already shows.
    func show(context: String? = nil) {
        DispatchQueue.main.async {
            if context != nil || !self.isShown { self.context = context }
            self.refresh()
            NSApp.activate(ignoringOtherApps: true)
            self.isShown = true
        }
    }

    func dismiss() {
        isShown = false
        context = nil
    }

    /// Main thread only. `completion` runs on main once Full Disk Access has been checked again.
    func refresh(completion: (() -> Void)? = nil) {
        let screenRecording = CGPreflightScreenCaptureAccess()
        if screenRecording != hasScreenRecording { hasScreenRecording = screenRecording }
        let running = Self.anyGameRunning()
        if running != gamesRunning { gamesRunning = running }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let granted = [.authorized, .provisional].contains(settings.authorizationStatus)
            let asked = settings.authorizationStatus != .notDetermined
            DispatchQueue.main.async {
                if granted != self.hasNotifications { self.hasNotifications = granted }
                if asked != self.notificationsAsked { self.notificationsAsked = asked }
            }
        }
        // The file check can be slow on a busy disk: keep it off the main thread, one at a time.
        // A completion asked for while one runs waits for that one's answer.
        if let completion { probeCompletions.append(completion) }
        guard !probingFullDiskAccess else { return }
        probingFullDiskAccess = true
        DispatchQueue.global(qos: .utility).async {
            let fullDiskAccess = Self.checkFullDiskAccess()
            DispatchQueue.main.async {
                self.probingFullDiskAccess = false
                if fullDiskAccess != self.hasFullDiskAccess { self.hasFullDiskAccess = fullDiskAccess }
                let completions = self.probeCompletions
                self.probeCompletions.removeAll()
                completions.forEach { $0() }
            }
        }
    }

    /// PlayCover is starting a game or hasn't finished what runs after one quits (tracked apart from
    /// the library, which a refresh replaces), or a copy PlayCover installed is running: by path, not
    /// bundle id, so a native or App Store app with a game's id doesn't count.
    private static func anyGameRunning() -> Bool {
        if !ActiveLaunches.isEmpty { return true }
        let standard = { (url: URL) in url.resolvingSymlinksInPath().standardizedFileURL.path }
        // Path and bundle id together, so another app now at a game's old path doesn't count. The library
        // may be mid-refresh and empty: games in other folders are kept on disk too.
        let libraryCopies = AppsVM.shared.apps.flatMap { app in
            [app.url, app.aliasURL].map { "\(standard($0))|\(app.info.bundleIdentifier)" }
        }
        let recordCopies = InstallLocations.shared.records.map { "\(standard($0.appURL))|\($0.bundleIdentifier)" }
        let copies = Set(libraryCopies + recordCopies)
        let folders = [AppsVM.appDirectory, PlayApp.aliasDirectory].map { standard($0) + "/" }
        return NSWorkspace.shared.runningApplications.contains { running in
            guard !running.isTerminated, let path = running.bundleURL.map(standard) else { return false }
            let copy = "\(path)|\(running.bundleIdentifier ?? "")"
            return copies.contains(copy) || folders.contains { path.hasPrefix($0) }
        }
    }

    /// macOS protects its permission database, so it can only be opened with Full Disk Access.
    /// The system-wide database exists on every supported macOS; the user's is a fallback.
    static func checkFullDiskAccess() -> PermissionState {
        let paths = ["/Library/Application Support/com.apple.TCC/TCC.db",
                     NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"]
        for path in paths {
            let descriptor = Darwin.open(path, O_RDONLY)
            if descriptor >= 0 {
                close(descriptor)
                return .granted
            }
            if errno == EPERM || errno == EACCES {
                return .missing
            }
        }
        // Neither file could be opened, for some other reason: there's nothing to tell from
        return .unknown
    }

    func allowFullDiskAccess() {
        Self.openLink(Self.fullDiskAccessURL)
    }

    func allowScreenRecording() {
        guard GameScreenCapture.isSupported else { return }
        screenRecordingRequested = true
        GameScreenCapture.shared.requestAccess()
        Self.openLink(Self.screenRecordingURL)
    }

    func allowNotifications() {
        if notificationsAsked {
            let bundleID = Bundle.main.bundleIdentifier ?? ""
            Self.openLink(Self.notificationsURL + "?id=" + bundleID)
        } else {
            // The answer comes back on a background queue; published state changes on main only
            NotifyService.shared.allowNotify { DispatchQueue.main.async { self.refresh() } }
        }
    }

    /// Starts PlayCover again once this copy has quit. Not while a game runs: what PlayCover does
    /// after a game quits (locking its keychain, moving its data) would be skipped.
    func relaunch() {
        refresh()
        guard !gamesRunning else { return }
        let path = Bundle.main.bundlePath.replacingOccurrences(of: "'", with: "'\\''")
        let pid = ProcessInfo.processInfo.processIdentifier
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open '\(path)'"]
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            Log.shared.log("Couldn't reopen PlayCover: \(error)", isError: true)
        }
    }

    private static func openLink(_ link: String) {
        if let url = URL(string: link) {
            NSWorkspace.shared.open(url)
        }
    }
}

struct PermissionsSetupView: View {
    @ObservedObject var setup = PermissionsSetup.shared

    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var screenRecordingState: PermissionState {
        guard GameScreenCapture.isSupported else { return .unavailable }
        return setup.hasScreenRecording ? .granted : .missing
    }

    var body: some View {
        VStack(spacing: 12) {
            if let context = setup.context {
                ContextBanner(text: context)
            }
            Text("permissions.header")
                .font(.largeTitle)
                .foregroundColor(.gray)
            Text("permissions.subtext")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    PermissionRow(title: "permissions.fullDiskAccess.title",
                                  reason: "permissions.fullDiskAccess.reason",
                                  hint: "permissions.readdHint",
                                  state: setup.hasFullDiskAccess,
                                  action: setup.allowFullDiskAccess)
                    Divider()
                    PermissionRow(title: "permissions.screenRecording.title",
                                  reason: "permissions.screenRecording.reason",
                                  hint: "permissions.readdHint",
                                  state: screenRecordingState,
                                  action: setup.allowScreenRecording)
                    // Also for a switch turned on straight in System Settings, without Allow here
                    if screenRecordingState == .missing {
                        reopenRow
                    }
                    Divider()
                    PermissionRow(title: "permissions.notifications.title",
                                  reason: "permissions.notifications.reason",
                                  hint: nil,
                                  state: setup.hasNotifications ? .granted : .missing,
                                  action: setup.allowNotifications,
                                  // Before macOS has asked, the button shows its prompt, not Settings
                                  actionTitle: setup.notificationsAsked
                                    ? "permissions.action.allow" : "permissions.action.ask")
                }
                .padding(5)
            }

            Toggle("permissions.dontAsk", isOn: $setup.dontAskAtLaunch)
                .frame(maxWidth: .infinity, alignment: .leading)

            Divider()
            HStack {
                Spacer()
                Button("permissions.action.notNow", role: .cancel, action: setup.dismiss)
                Button("permissions.action.done", action: setup.dismiss)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!setup.requiredGranted)
            }
        }
        .padding()
        .frame(width: 560)
        .onAppear { setup.refresh() }
        .onDisappear {
            // Closed some other way than the buttons: the next opening starts without old context
            if setup.context != nil { setup.dismiss() }
        }
        .onReceive(timer) { _ in
            setup.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            setup.refresh()
        }
    }

    private var reopenRow: some View {
        HStack {
            // Quitting while a game runs would skip what PlayCover does once the game quits
            Text(setup.gamesRunning ? "permissions.reopen.gamesRunning" : "permissions.screenRecording.reopenHint")
                .font(.caption)
                .foregroundColor(setup.gamesRunning ? .orange : .secondary)
            Spacer()
            Button("permissions.action.reopen", action: setup.relaunch)
                .disabled(setup.gamesRunning)
        }
    }
}

private struct ContextBanner: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.15))
        .cornerRadius(8)
    }
}

/// Whether PlayCover has a permission
enum PermissionState {
    case granted
    case missing
    /// Couldn't be checked, e.g. Full Disk Access with nothing to tell it from: the button stays
    case unknown
    /// Can't be used on this macOS version
    case unavailable
}

private struct PermissionRow: View {
    let title: LocalizedStringKey
    let reason: LocalizedStringKey
    let hint: LocalizedStringKey?
    let state: PermissionState
    let action: () -> Void
    var actionTitle: LocalizedStringKey = "permissions.action.allow"

    private var stateText: LocalizedStringKey {
        switch state {
        case .granted: return "permissions.state.granted"
        case .missing: return "permissions.state.notYet"
        case .unknown: return "permissions.state.unknown"
        case .unavailable: return "permissions.state.needsMacOS14"
        }
    }

    private var stateColor: Color {
        switch state {
        case .granted: return .green
        case .missing: return .orange
        case .unknown, .unavailable: return .secondary
        }
    }

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(reason)
                    .font(.subheadline)
                if let hint, state == .missing || state == .unknown {
                    Text(hint)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Text(stateText)
                    .foregroundColor(stateColor)
                    .font(.headline)
                switch state {
                case .missing:
                    Button(actionTitle, action: action)
                case .unknown:
                    // Can't tell from here: System Settings shows it
                    Button("permissions.action.allow", action: action)
                case .granted, .unavailable:
                    EmptyView()
                }
            }
        }
    }
}

/// The Settings tab that opens the setup screen
struct PermissionsSettings: View {
    var body: some View {
        VStack(spacing: 16) {
            Text("permissions.settings.description")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("permissions.settings.open") {
                // The setup screen opens over the main window. Settings closes only if that window is
                // open: closing the last window would quit PlayCover.
                let settings = NSApp.keyWindow
                if let main = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible && $0 != settings }) {
                    settings?.performClose(nil)
                    main.makeKeyAndOrderFront(nil)
                }
                PermissionsSetup.shared.show()
            }
        }
        .padding(20)
        .frame(width: 600, height: 160)
    }
}

struct PermissionsSetupView_Previews: PreviewProvider {
    static var previews: some View {
        PermissionsSetupView()
    }
}
