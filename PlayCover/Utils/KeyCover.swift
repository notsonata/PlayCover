//
//  KeyCover.swift
//  PlayCover
//
//  Created by Venti on 31/01/2023.
//

// swiftlint:disable file_length
import Foundation
import CryptoKit
import SwiftUI
import Security

struct KeyCover {
    static let shared = KeyCover()
    static var playChainPath: URL {
        let playChainDir = PlayTools.playCoverContainer.appendingPathComponent("PlayChain")

        if !FileManager.default.fileExists(atPath: playChainDir.path) {
            do {
                try FileManager.default.createDirectory(at: playChainDir, withIntermediateDirectories: true)
            } catch {
                Log.shared.error(error)
            }
        }

        return playChainDir
    }

    // This is only exposed at runtime
    private static var storedPlainTextKey: String? = KeyCoverPreferences.shared.keyCoverEnabled
        == .selfGeneratedPassword ? KeyCoverPassword.shared.getKeyCoverPassword() : nil

    /// The in-memory master password. Every read and write takes `gate`, so it's never seen
    /// half-replaced, and a password change in progress is waited for rather than seen as no key.
    var keyCoverPlainTextKey: String? {
        get {
            KeyCover.gate.lock()
            defer { KeyCover.gate.unlock() }
            return KeyCover.storedPlainTextKey
        }
        nonmutating set {
            KeyCover.gate.lock()
            defer { KeyCover.gate.unlock() }
            KeyCover.storedPlainTextKey = newValue
        }
    }

    /// Sets the in-memory key only if `password` is the stored one, deciding under `gate`
    func unlockWithPassword(_ password: String) -> Bool {
        KeyCover.gate.lock()
        defer { KeyCover.gate.unlock() }
        guard KeyCoverPassword.shared.validatePassword(password) else { return false }
        keyCoverPlainTextKey = password
        return true
    }

    func isKeyCoverEnabled() -> Bool {
        return KeyCoverPreferences.shared.keyCoverEnabled != .disabled
    }

    /// Every lock, unlock and password change takes this first, so a password change never
    /// overlaps a lock or unlock and nothing is locked with a key that's being replaced.
    /// It's recursive so a password change can lock and unlock chains while holding it.
    static let gate = NSRecursiveLock()

    func listKeychains() -> [KeyCoverKey] {
        return (try? listKeychainsOrThrow()) ?? []
    }

    /// Like `listKeychains`, but a folder that can't be read is an error rather than no chains
    func listKeychainsOrThrow() throws -> [KeyCoverKey] {
        // Enumerate all the keychains
        let keychains = try FileManager.default
            .contentsOfDirectory(at: KeyCover.playChainPath,
                                 includingPropertiesForKeys: nil,
                                 options: .skipsHiddenFiles)
        var keychainList: [KeyCoverKey] = []
        for keychain in keychains {
            let keychainName = keychain.deletingPathExtension().lastPathComponent
            let keychain = KeyCoverKey(appBundleID: keychainName)
            keychainList.append(keychain)
        }
        return keychainList
    }

    func unlockedCount() -> Int {
        var count = 0
        for keychain in listKeychains() where !keychain.chainEncryptionStatus {
            count += 1
        }
        return count
    }

    /// Unlocks the chain, asking for the password first if no key is in memory. The gate is never
    /// held while the prompt is up. Returns false if there's still no key, so the chain stays locked.
    func unlockChain(_ keychain: KeyCoverKey) async throws -> Bool {
        if keyCoverPlainTextKey == nil {
            let task = Task {@MainActor in
                KeyCoverObservable.shared.isKeyCoverUnlockingPromptShown = true
            }
            await task.value
            while KeyCoverObservable.shared.isKeyCoverUnlockingPromptShown {
                sleep(1)
            }
        }
        return try unlockIfKeyKnown(keychain)
    }

    /// The key is checked again under the gate, since it may have changed while the prompt was up
    private func unlockIfKeyKnown(_ keychain: KeyCoverKey) throws -> Bool {
        KeyCover.gate.lock()
        defer { KeyCover.gate.unlock() }
        guard keyCoverPlainTextKey != nil else { return false }
        if keychain.chainEncryptionStatus {
            try keychain.decryptKeyDB()
        }
        return true
    }

    func lockChain(_ keychain: KeyCoverKey) throws {
        KeyCover.gate.lock()
        defer { KeyCover.gate.unlock() }
        if keyCoverPlainTextKey == nil {
            return
        }
        if !keychain.chainEncryptionStatus {
            try keychain.encryptKeyDB()
        }
    }

    func lockAllChainsAsync() {
        Task {
            for keychain in KeyCover.shared.listKeychains() where !keychain.chainEncryptionStatus {
                try? keychain.encryptKeyDB()
            }
        }
    }
}

class KeyCoverObservable: ObservableObject {
    static var shared = KeyCoverObservable()

    @Published var keyCoverEnabled = KeyCover.shared.isKeyCoverEnabled()
    @Published var unlockedCount = KeyCover.shared.unlockedCount()
    @Published var keychains = KeyCover.shared.listKeychains()

    @Published var isKeyCoverUnlockingPromptShown = KeyCoverPreferences.shared.keyCoverEnabled == .selfGeneratedPassword
    ? false : KeyCoverPreferences.shared.keyCoverEnabled == .disabled
    ? false : KeyCoverPreferences.shared.promptForKeyCoverPasswordAtLaunch

    func update() {
        keyCoverEnabled = KeyCover.shared.isKeyCoverEnabled()
        unlockedCount = KeyCover.shared.unlockedCount()
        keychains = KeyCover.shared.listKeychains()
    }
}

enum KeyCoverError: LocalizedError {
    case openSSLFailed(appBundleID: String, status: Int32, message: String)
    case unlockFailed(appBundleIDs: [String])
    case keychainFailed(status: OSStatus)
    case lockFailed(appBundleIDs: [String])
    case keyUnverified

    var errorDescription: String? {
        switch self {
        case .openSSLFailed(let appBundleID, let status, let message):
            return String(format: NSLocalizedString(
                "keyCover.error.openSSL",
                value: "Couldn't lock or unlock the keychain of %@ (openssl exited with %d). "
                    + "The keychain was left unchanged. %@",
                comment: ""), appBundleID, status, message)
        case .unlockFailed(let appBundleIDs):
            return String(format: NSLocalizedString(
                "keyCover.error.unlockFailed",
                value: "The KeyCover password wasn't changed or removed, because the keychains of %@ "
                    + "couldn't be unlocked with the current password. They are still locked with it.",
                comment: ""), appBundleIDs.joined(separator: ", "))
        case .keychainFailed(let status):
            return String(format: NSLocalizedString(
                "keyCover.error.keychainFailed",
                value: "The KeyCover password wasn't changed or removed, because macOS Keychain refused "
                    + "to store or remove it (error %d). Your game keychains keep their current password.",
                comment: ""), status)
        case .lockFailed(let appBundleIDs):
            return String(format: NSLocalizedString(
                "keyCover.error.lockFailed",
                value: "The KeyCover password was saved, but the keychains of %@ couldn't be locked "
                    + "with it. They stay unlocked until they're locked again.",
                comment: ""), appBundleIDs.joined(separator: ", "))
        case .keyUnverified:
            return NSLocalizedString(
                "keyCover.error.keyUnverified",
                value: "macOS Keychain couldn't be read back, so it's unknown which KeyCover password it "
                    + "holds. Your game keychains were left unlocked so they can't be lost. "
                    + "Restart PlayCover, then set the password again.",
                comment: "")
        }
    }
}

struct KeyCoverKey {
    static let encryptedKeyExtension = "keyCover"

    var appBundleID: String

    var decryptedKeyDB: URL {
        KeyCover.playChainPath
            .appendingPathComponent(appBundleID)
            .appendingPathExtension("db")
    }
    var encryptedKeyDB: URL {
        KeyCover.playChainPath
            .appendingPathComponent(appBundleID)
            .appendingPathExtension(KeyCoverKey.encryptedKeyExtension)
    }

    var chainEncryptionStatus: Bool {
        return FileManager.default.fileExists(atPath: encryptedKeyDB.path)
    }

    func encryptKeyDB() throws {
        try withTransitionLock {
            // The key is read under the gate, so a password change in progress is waited for
            guard let plainTextKey = KeyCover.shared.keyCoverPlainTextKey else { return }
            // Another lock or unlock of this chain may have run while this one waited
            guard FileManager.default.fileExists(atPath: decryptedKeyDB.path) else { return }
            // encrypt the db file, then delete it only once the encrypted copy is in place
            try runOpenSSL(["enc", "-aes-256-cbc", "-A"], input: decryptedKeyDB, output: encryptedKeyDB,
                           password: plainTextKey)
            try deleteKeyDB()
        }

        Task { @MainActor in
            KeyCoverObservable.shared.update()
        }
    }

    func decryptKeyDB() throws {
        try withTransitionLock {
            guard let plainTextKey = KeyCover.shared.keyCoverPlainTextKey else { return }
            guard FileManager.default.fileExists(atPath: encryptedKeyDB.path) else { return }
            // decrypt the db file, then delete the encrypted file only once the database is in place
            try runOpenSSL(["enc", "-aes-256-cbc", "-A", "-d"], input: encryptedKeyDB, output: decryptedKeyDB,
                           password: plainTextKey)
            try FileManager.default.removeItem(at: encryptedKeyDB)
        }

        Task { @MainActor in
            KeyCoverObservable.shared.update()
        }
    }

    private static let locksGuard = NSLock()
    private static var transitionLocks: [String: NSLock] = [:]

    /// Locking and unlocking one chain never overlap. Leftover temporary files from an earlier run,
    /// which may hold a decrypted database, are removed first.
    private func withTransitionLock(_ body: () throws -> Void) throws {
        // Always the KeyCover-wide gate first, then this chain's lock, so the order never inverts
        KeyCover.gate.lock()
        defer { KeyCover.gate.unlock() }
        KeyCoverKey.locksGuard.lock()
        let lock = KeyCoverKey.transitionLocks[appBundleID] ?? NSLock()
        KeyCoverKey.transitionLocks[appBundleID] = lock
        KeyCoverKey.locksGuard.unlock()

        lock.lock()
        defer { lock.unlock() }
        removeStalePartials()
        try body()
    }

    private func removeStalePartials() {
        let fileManager = FileManager.default
        let folder = KeyCover.playChainPath
        let names = [decryptedKeyDB, encryptedKeyDB].map { "." + $0.lastPathComponent }
        for name in (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        where names.contains(where: { KeyCoverKey.isPartial(name, of: $0) }) {
            try? fileManager.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// True for this chain's own temporary files only: the old `.<name>.partial`, or
    /// `.<name>.<UUID>.partial`. Another chain whose ID starts with this one's never matches.
    private static func isPartial(_ name: String, of base: String) -> Bool {
        if name == base + ".partial" { return true }
        let prefix = base + "."
        let suffix = ".partial"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix),
              name.count == prefix.count + 36 + suffix.count else { return false }
        let middle = name.dropFirst(prefix.count).dropLast(suffix.count)
        return UUID(uuidString: String(middle)) != nil
    }

    /// Runs openssl into a hidden temporary file and renames it to `output` only if openssl succeeded,
    /// so a failure never replaces or loses a database. The password goes through stdin, not the
    /// command line, so other processes can't read it.
    private func runOpenSSL(_ arguments: [String], input: URL, output: URL, password: String) throws {
        let fileManager = FileManager.default
        let partial = output.deletingLastPathComponent()
            .appendingPathComponent("." + output.lastPathComponent + "." + UUID().uuidString + ".partial")

        let task = Process()
        let passwordPipe = Pipe()
        let errorPipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        task.currentDirectoryURL = KeyCover.playChainPath
        task.arguments = arguments + ["-in", input.path, "-out", partial.path, "-pass", "stdin"]
        task.standardInput = passwordPipe
        task.standardOutput = errorPipe
        task.standardError = errorPipe
        try task.run()
        passwordPipe.fileHandleForWriting.write(Data((password + "\n").utf8))
        try? passwordPipe.fileHandleForWriting.close()
        let errorData = (try? errorPipe.fileHandleForReading.readToEnd()) ?? Data()
        task.waitUntilExit()

        guard task.terminationStatus == 0, fileManager.fileExists(atPath: partial.path) else {
            try? fileManager.removeItem(at: partial)
            let message = String(bytes: errorData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw KeyCoverError.openSSLFailed(appBundleID: appBundleID, status: task.terminationStatus,
                                              message: message)
        }

        // rename(2) replaces the destination atomically: it's either the old file or the new one
        guard rename(partial.path, output.path) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            try? fileManager.removeItem(at: partial)
            throw POSIXError(code)
        }
    }

    func deleteKeyDB() throws {
        try FileManager.default.removeItem(at: decryptedKeyDB)
    }

    func deleteEncryptedKeyDB() throws {
        try FileManager.default.removeItem(at: encryptedKeyDB)
    }
}

class KeyCoverPassword {
    static let shared = KeyCoverPassword()

    let tag = "io.playcover.masterkey"

    private var keyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: tag,
         kSecAttrAccount as String: tag]
    }

    /// Password changes that shouldn't hold up the caller, such as the first launch's, run here in order
    static let queue = DispatchQueue(label: "io.playcover.keycover.password")

    /// Sets or changes the master password and locks every chain with it. On failure nothing is
    /// lost: the error is shown, and the chains and Keychain keep the old password.
    @discardableResult
    func setKeyCoverPassword(_ key: String) -> Bool {
        // No chain is locked or unlocked by anything else until the change is finished
        KeyCover.gate.lock()
        defer {
            KeyCover.gate.unlock()
            Task { @MainActor in
                KeyCoverObservable.shared.update()
            }
        }
        do {
            try changeKeyCoverPassword(to: key)
        } catch {
            Log.shared.log("Couldn't set the KeyCover password: \(error)", isError: true)
            Log.shared.error(error)
            return false
        }

        // The password is saved: a chain that can't be locked now stays unlocked, which loses nothing
        var failed: [String] = []
        do {
            for keychain in try KeyCover.shared.listKeychainsOrThrow() where !keychain.chainEncryptionStatus {
                do {
                    try keychain.encryptKeyDB()
                } catch {
                    Log.shared.log("Couldn't lock \(keychain.appBundleID): \(error)", isError: true)
                    failed.append(keychain.appBundleID)
                }
            }
        } catch {
            Log.shared.log("Couldn't list the keychains to lock them: \(error)", isError: true)
            Log.shared.error(error)
        }
        if !failed.isEmpty {
            Log.shared.error(KeyCoverError.lockFailed(appBundleIDs: failed))
        }
        return true
    }

    /// The first launch's generated password. It's skipped if a password mode was chosen in Settings
    /// meanwhile; the check and the change happen under `KeyCover.gate`, so they can't interleave.
    func setInitialKeyCoverPassword(_ key: String) -> Bool {
        KeyCover.gate.lock()
        defer { KeyCover.gate.unlock() }
        guard KeyCoverPreferences.shared.keyCoverEnabled == .disabled else { return false }
        return setKeyCoverPassword(key)
    }

    /// Unlocks every chain with the old password, then stores the new one in Keychain and reads it
    /// back. Whatever Keychain then holds is the key used from now on; if that can't be read, no key
    /// is kept and the chains stay unlocked. Called with `KeyCover.gate` held.
    private func changeKeyCoverPassword(to key: String) throws {
        let inMemory = KeyCover.shared.keyCoverPlainTextKey
        let unlocked = try unlockAllChains(with: getKeyCoverPassword() ?? inMemory)
        // Nothing is locked with a guess while Keychain changes
        KeyCover.shared.keyCoverPlainTextKey = nil

        let status = storeKey(key)
        let stored = readBackKey()
        KeyCover.shared.keyCoverPlainTextKey = stored
        guard let stored = stored else {
            // Unknown what Keychain holds now, so the chains stay unlocked rather than risk a lost password
            throw KeyCoverError.keyUnverified
        }
        guard stored == key else {
            // Keychain still holds another password: lock the chains with that one again
            relock(unlocked, with: stored)
            throw KeyCoverError.keychainFailed(status: status == errSecSuccess ? errSecItemNotFound : status)
        }
    }

    /// Reads the stored password, trying once more if the first read fails
    private func readBackKey() -> String? {
        return getKeyCoverPassword() ?? getKeyCoverPassword()
    }

    /// Unlocks every locked chain with `key`. If any fails, the chains it unlocked are locked again
    /// and it throws, so the caller doesn't go on to replace the password. If the chain folder can't
    /// be read it throws before anything changes.
    private func unlockAllChains(with key: String?) throws -> [KeyCoverKey] {
        let locked = try KeyCover.shared.listKeychainsOrThrow().filter { $0.chainEncryptionStatus }
        guard !locked.isEmpty else { return [] }
        guard let key = key else {
            throw KeyCoverError.unlockFailed(appBundleIDs: locked.map { $0.appBundleID })
        }

        let inMemory = KeyCover.shared.keyCoverPlainTextKey
        KeyCover.shared.keyCoverPlainTextKey = key
        var unlocked: [KeyCoverKey] = []
        var failed: [String] = []
        for keychain in locked {
            do {
                try keychain.decryptKeyDB()
                unlocked.append(keychain)
            } catch {
                Log.shared.log("Couldn't unlock \(keychain.appBundleID): \(error)", isError: true)
                failed.append(keychain.appBundleID)
            }
        }
        guard failed.isEmpty else {
            relock(unlocked, with: key)
            KeyCover.shared.keyCoverPlainTextKey = inMemory
            throw KeyCoverError.unlockFailed(appBundleIDs: failed)
        }
        return unlocked
    }

    private func relock(_ chains: [KeyCoverKey], with key: String?) {
        guard let key = key, !chains.isEmpty else { return }
        let inMemory = KeyCover.shared.keyCoverPlainTextKey
        KeyCover.shared.keyCoverPlainTextKey = key
        for chain in chains {
            do {
                try chain.encryptKeyDB()
            } catch {
                Log.shared.log("Couldn't lock \(chain.appBundleID) again: \(error)", isError: true)
            }
        }
        KeyCover.shared.keyCoverPlainTextKey = inMemory
    }

    /// Adds the password to Keychain, or replaces the stored one in a single update
    private func storeKey(_ key: String) -> OSStatus {
        let data = Data(key.utf8)
        var item = keyQuery
        item[kSecValueData as String] = data
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecDuplicateItem else { return status }
        return SecItemUpdate(keyQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    }

    func getKeyCoverPassword() -> String? {
        // Get the master key from macOS keychain
        var query = keyQuery
        query[kSecReturnData as String] = kCFBooleanTrue as Any
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var dataTypeRef: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &dataTypeRef)
        if status == errSecSuccess {
            if let data = dataTypeRef as? Data {
                return String(data: data, encoding: .utf8)
            }
        }
        return nil
    }

    /// Unlocks every chain, then removes the master password. If a chain can't be unlocked, the
    /// password stays and the error is shown.
    @discardableResult
    func removeKeyCoverPassword() -> Bool {
        KeyCover.gate.lock()
        defer {
            KeyCover.gate.unlock()
            Task { @MainActor in
                KeyCoverObservable.shared.update()
            }
        }
        let inMemory = KeyCover.shared.keyCoverPlainTextKey
        let key = inMemory ?? getKeyCoverPassword()
        do {
            let unlocked = try unlockAllChains(with: key)
            let status = SecItemDelete(keyQuery as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                // Lock again only with what Keychain really holds; if that's unknown, they stay unlocked
                let stored = readBackKey()
                KeyCover.shared.keyCoverPlainTextKey = stored
                relock(unlocked, with: stored)
                throw stored == nil ? KeyCoverError.keyUnverified : KeyCoverError.keychainFailed(status: status)
            }
        } catch {
            Log.shared.log("Couldn't remove the KeyCover password: \(error)", isError: true)
            Log.shared.error(error)
            return false
        }

        KeyCoverPreferences.shared.keyCoverEnabled = .disabled
        KeyCover.shared.keyCoverPlainTextKey = nil
        return true
    }

    func forceResetKeyCoverPassword() {
        KeyCover.gate.lock()
        defer { KeyCover.gate.unlock() }
        // If a key is in memory, don't do anything (prevent accidental deletion)
        if KeyCover.shared.keyCoverPlainTextKey != nil {
            return
        }
        // Remove the master key from macOS keychain
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: tag,
                                    kSecAttrAccount as String: tag]

        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess {
            print("Error removing master key from keychain: \(status)")
        }

        KeyCoverPreferences.shared.keyCoverEnabled = .disabled
        KeyCover.shared.keyCoverPlainTextKey = nil

        // Being a force reset, we have to nuke everything (because it's useless otherwise)
        for chain in KeyCover.shared.listKeychains() {
            try? chain.deleteEncryptedKeyDB()
        }

        Task { @MainActor in
            KeyCoverObservable.shared.update()
        }
    }

    func validatePassword(_ key: String) -> Bool {
        return key == getKeyCoverPassword()
    }

    func generateVerySecurePassword() -> String {
        // oh my god
        let length = 32
        let letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!@#$%^&*()_+"
        return String((0..<length).map { _ in letters.randomElement() ?? "." })
    }
}
