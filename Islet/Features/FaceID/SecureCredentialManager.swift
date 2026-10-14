import Foundation
import CryptoKit
import LocalAuthentication

extension Notification.Name {
    /// Fires whenever the cached session key changes, so anything encrypted under it (e.g. the face
    /// enrollment store) can reload itself instead of running on stale pre-unlock data.
    static let secureCredentialSessionDidChange = Notification.Name("uz.xazratbek.Islet.secureSessionDidChange")
}

/// Stores the login password for face-unlock. A 256-bit AES session key wraps the AES-GCM-encrypted
/// password; both live in the Keychain (this-device-only, available while the login keychain is
/// unlocked — which it is on the lock screen). Setting up requires Touch ID / the Mac password once
/// (via `LAContext`), proving the owner authorized it; after that the key loads without a prompt so
/// it's available on the lock screen with no UI. Adapted from jonnyoo/glance (MIT).
enum SecureCredentialError: LocalizedError {
    case emptyPassword, sessionLocked, authFailed(String), encryptionFailed, decryptionFailed, sessionKeyUnavailable

    var errorDescription: String? {
        switch self {
        case .emptyPassword: "Password can't be empty."
        case .sessionLocked: "Authenticate with Touch ID or your Mac password first."
        case .authFailed(let m): m
        case .encryptionFailed: "Encryption failed."
        case .decryptionFailed: "Decryption failed — the stored credential may be corrupted."
        case .sessionKeyUnavailable: "The session key is missing but encrypted data still exists. Remove the stored password in Face ID settings to start fresh."
        }
    }
}

enum SecureCredentialManager {
    private static let sessionKeyAccount = "sessionKey"
    private static let passwordBlobAccount = "encryptedPassword"

    private static let sessionLock = NSLock()
    nonisolated(unsafe) private static var _cachedKey: SymmetricKey?

    static var isSessionUnlocked: Bool {
        sessionLock.lock(); defer { sessionLock.unlock() }
        return _cachedKey != nil
    }

    private static func cachedKey() -> SymmetricKey? {
        sessionLock.lock(); defer { sessionLock.unlock() }
        return _cachedKey
    }

    private static func setCachedKey(_ key: SymmetricKey?) {
        sessionLock.lock()
        let changed = (key != nil) != (_cachedKey != nil)
        _cachedKey = key
        sessionLock.unlock()
        if changed { NotificationCenter.default.post(name: .secureCredentialSessionDidChange, object: nil) }
    }

    // MARK: - Session loading

    /// Loads the session key into memory if it already exists — no prompt. Call at launch so the
    /// password can be read on the lock screen.
    static func ensureSessionLoaded() {
        if cachedKey() != nil { return }
        guard KeychainStore.exists(account: sessionKeyAccount),
              let data = try? KeychainStore.read(account: sessionKeyAccount) else { return }
        setCachedKey(SymmetricKey(data: data))
        IsletLog.write("faceid", "session key loaded at launch")
    }

    /// Authorizes the owner (Touch ID or Mac password) and loads/creates the session key. Call this
    /// before storing a password or enrolling a face.
    static func unlockSession(reason: String) async throws {
        if cachedKey() != nil { return }

        if KeychainStore.exists(account: sessionKeyAccount) {
            // Already set up on this Mac — just load it, no prompt needed.
            let data = try KeychainStore.read(account: sessionKeyAccount)
            setCachedKey(SymmetricKey(data: data))
            IsletLog.write("faceid", "session key loaded (existing)")
            return
        }

        guard !hasSessionEncryptedData else { throw SecureCredentialError.sessionKeyUnavailable }

        // First-time setup: prove the owner is present (Touch ID, with Mac-password fallback).
        try await authenticate(reason: reason)
        let key = SymmetricKey(size: .bits256)
        try KeychainStore.save(account: sessionKeyAccount, data: key.withUnsafeBytes { Data($0) })
        setCachedKey(key)
        IsletLog.write("faceid", "session key created after authentication")
    }

    private static func authenticate(reason: String) async throws {
        let context = LAContext()
        context.localizedReason = reason
        var policyError: NSError?
        // deviceOwnerAuthentication = Touch ID, falling back to the Mac password — more reliable than
        // biometrics-only, and gives a clear system prompt even for a menu-bar app.
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            let msg = policyError?.localizedDescription ?? "Authentication is unavailable on this Mac."
            IsletLog.write("faceid", "canEvaluatePolicy failed: \(msg)")
            throw SecureCredentialError.authFailed(msg)
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            guard ok else { throw SecureCredentialError.sessionLocked }
        } catch {
            IsletLog.write("faceid", "evaluatePolicy failed: \(error.localizedDescription)")
            throw SecureCredentialError.authFailed(error.localizedDescription)
        }
    }

    static func lockSession() { setCachedKey(nil) }

    // MARK: - Crypto

    static func encrypt(_ plaintext: Data) throws -> Data {
        guard let key = cachedKey() else { throw SecureCredentialError.sessionLocked }
        guard let combined = try? AES.GCM.seal(plaintext, using: key).combined else { throw SecureCredentialError.encryptionFailed }
        return combined
    }

    static func decrypt(_ ciphertext: Data) throws -> Data {
        guard let key = cachedKey() else { throw SecureCredentialError.sessionLocked }
        do { return try AES.GCM.open(try AES.GCM.SealedBox(combined: ciphertext), using: key) }
        catch { throw SecureCredentialError.decryptionFailed }
    }

    // MARK: - Password

    static func hasStoredPassword() -> Bool { KeychainStore.exists(account: passwordBlobAccount) }
    static var hasSessionEncryptedData: Bool { hasStoredPassword() }

    static func savePassword(_ passwordBytes: Data) throws {
        guard !passwordBytes.isEmpty else { throw SecureCredentialError.emptyPassword }
        try KeychainStore.save(account: passwordBlobAccount, data: try encrypt(passwordBytes))
        IsletLog.write("faceid", "password stored")
    }

    /// Caller MUST zero the returned bytes with `.resetBytes(in:)` after use.
    static func readPassword() throws -> Data {
        guard cachedKey() != nil else { throw SecureCredentialError.sessionLocked }
        return try decrypt(try KeychainStore.read(account: passwordBlobAccount))
    }

    static func deletePassword() throws {
        try KeychainStore.delete(account: passwordBlobAccount)
        try KeychainStore.delete(account: sessionKeyAccount)
        setCachedKey(nil)
    }
}
