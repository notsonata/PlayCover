//
//  GameScreenCapture.swift
//  PlayCover
//
//  Captures game windows for PlayTools: keymap auto-switching and keymap editor snapshots.
//  macOS grants Screen Recording per app, so PlayCover holds the permission and captures for
//  every game, instead of each game asking on its own. Games ask over distributed notifications;
//  the picture goes into PlayCover's folder, which games are allowed to read.
//

import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

final class GameScreenCapture {
    static let shared = GameScreenCapture()

    // Must match PlayTools' AKScreenCapture
    private static let pingName = Notification.Name("io.playcover.PlayTools.capture.ping")
    private static let pongName = Notification.Name("io.playcover.PlayTools.capture.pong")
    private static let requestName = Notification.Name("io.playcover.PlayTools.capture.request")
    private static let doneName = Notification.Name("io.playcover.PlayTools.capture.done")
    private static let requestAccessName = Notification.Name("io.playcover.PlayTools.capture.requestAccess")

    private let center = DistributedNotificationCenter.default()
    private var observers: [NSObjectProtocol] = []
    private var windows: [CGWindowID: AnyObject] = [:]

    /// Capturing games needs ScreenCaptureKit's macOS 14 API: before that, Screen Recording can't help
    static var isSupported: Bool {
        if #available(macOS 14.0, *) { return true }
        return false
    }

    private var folder: URL {
        PlayTools.playCoverContainer.appendingPathComponent("Capture", isDirectory: true)
    }

    /// Starts answering games. Screen Recording is only asked for from the permissions setup screen.
    func start() {
        guard observers.isEmpty else { return }
        // Pictures left from a previous run
        try? FileManager.default.removeItem(at: folder)

        observers.append(center.addObserver(forName: Self.pingName, object: nil, queue: .main) { [weak self] note in
            guard let ping = note.object as? String, Self.isPing(ping) else { return }
            self?.post(Self.pongName, "\(ping):\(Self.status)")
        })
        observers.append(center.addObserver(forName: Self.requestAccessName, object: nil,
                                            queue: .main) { _ in
            // The setup screen asks, rather than a prompt and System Settings opening on their own
            PermissionsSetup.shared.show()
        })
        observers.append(center.addObserver(forName: Self.requestName, object: nil, queue: .main) { [weak self] note in
            guard let text = note.object as? String else { return }
            self?.handleRequest(text)
        })
    }

    /// "pid:ping" from PlayTools that numbers its pings, echoed back so it can tell which ping an
    /// answer is for, or "pid" from older PlayTools, answered as before
    private static func isPing(_ text: String) -> Bool {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard let pid = parts.first, Int32(pid) != nil else { return false }
        return parts.count == 1 || (parts.count == 2 && Int(parts[1]) != nil)
    }

    /// What games are told: "unavailable" where PlayCover can't capture games at all
    private static var status: String {
        guard isSupported else { return "unavailable" }
        return CGPreflightScreenCaptureAccess() ? "allowed" : "denied"
    }

    /// Shows the system prompt, if macOS still shows one. Called from the permissions setup screen.
    func requestAccess() {
        guard Self.isSupported, !CGPreflightScreenCaptureAccess() else { return }
        CGRequestScreenCaptureAccess()
        // Newer macOS versions show the prompt when ScreenCaptureKit is first used
        if #available(macOS 14.0, *) {
            Task {
                _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            }
        }
    }

    /// "pid:windowID:width:height:request"
    private func handleRequest(_ text: String) {
        let parts = text.split(separator: ":").map(String.init)
        guard parts.count == 5, let pid = Int32(parts[0]), let windowID = CGWindowID(parts[1]),
              let width = Int(parts[2]), let height = Int(parts[3]), let request = Int(parts[4]),
              (1...8192).contains(width), (1...8192).contains(height) else { return }
        let file = folder.appendingPathComponent("\(pid)-\(request).png")

        guard #available(macOS 14.0, *), CGPreflightScreenCaptureAccess() else {
            post(Self.doneName, "\(pid):\(request):fail")
            return
        }
        Task {
            let succeeded = await capture(windowID: windowID, of: pid, width: width, height: height, to: file)
            DispatchQueue.main.async {
                self.post(Self.doneName, "\(pid):\(request):\(succeeded ? "ok" : "fail")")
            }
        }
    }

    @available(macOS 14.0, *)
    @MainActor
    private func capture(windowID: CGWindowID, of pid: Int32, width: Int, height: Int, to file: URL) async -> Bool {
        guard let window = await findWindow(windowID),
              // A game may only capture its own windows
              window.owningApplication?.processID == pid else { return false }
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.showsCursor = false
        config.scalesToFit = true
        let filter = SCContentFilter(desktopIndependentWindow: window)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter,
                                                                     configuration: config) else {
            windows[windowID] = nil
            return false
        }
        return write(image, to: file)
    }

    @available(macOS 14.0, *)
    @MainActor
    private func findWindow(_ windowID: CGWindowID) async -> SCWindow? {
        if let window = windows[windowID] as? SCWindow {
            return window
        }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true) else { return nil }
        let window = content.windows.first { $0.windowID == windowID }
        windows[windowID] = window
        return window
    }

    private func write(_ image: CGImage, to file: URL) -> Bool {
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = file.appendingPathExtension("tmp")
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL,
                                                                UTType.png.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return false }
        try? manager.removeItem(at: file)
        return (try? manager.moveItem(at: temporary, to: file)) != nil
    }

    private func post(_ name: Notification.Name, _ object: String) {
        center.postNotificationName(name, object: object, userInfo: nil, deliverImmediately: true)
    }
}
