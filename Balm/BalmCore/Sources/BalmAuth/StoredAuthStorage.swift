import Foundation

/// Where `TokenStore` keeps the signed-in session. The app uses the Keychain;
/// tests use an in-memory store so they never touch the developer's or the CI
/// runner's Keychain.
public protocol StoredAuthStorage: Sendable {
    func loadStoredAuth() throws -> StoredAuth?
    func saveStoredAuth(_ auth: StoredAuth) throws
    func deleteStoredAuth() throws
}

extension KeychainStore: StoredAuthStorage {
    public func loadStoredAuth() throws -> StoredAuth? {
        try load(StoredAuth.self)
    }

    public func saveStoredAuth(_ auth: StoredAuth) throws {
        try save(auth)
    }

    public func deleteStoredAuth() throws {
        try delete()
    }
}
