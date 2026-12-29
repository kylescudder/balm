import Foundation
import Synchronization
import BalmAuth

/// Stands in for the Keychain. Encodes to JSON like `KeychainStore`, so a
/// second `TokenStore` built on the same storage behaves like a relaunch.
public final class InMemoryAuthStorage: StoredAuthStorage {
    public enum Failure: Error { case damaged }

    private let data = Mutex<Data?>(nil)
    private let damaged = Mutex(false)

    public init(_ auth: StoredAuth? = nil) {
        if let auth { try? saveStoredAuth(auth) }
    }

    /// Makes every later load fail, like an unreadable Keychain entry.
    public func damage() {
        damaged.withLock { $0 = true }
    }

    public var stored: StoredAuth? {
        data.withLock { $0 }.flatMap { try? JSONDecoder().decode(StoredAuth.self, from: $0) }
    }

    public func loadStoredAuth() throws -> StoredAuth? {
        if damaged.withLock({ $0 }) { throw Failure.damaged }
        guard let bytes = data.withLock({ $0 }) else { return nil }
        return try JSONDecoder().decode(StoredAuth.self, from: bytes)
    }

    public func saveStoredAuth(_ auth: StoredAuth) throws {
        let bytes = try JSONEncoder().encode(auth)
        data.withLock { $0 = bytes }
    }

    public func deleteStoredAuth() throws {
        data.withLock { $0 = nil }
    }
}

public enum Fixtures {
    public static let cloudId = "cloud-test-1"
    public static let bffBaseURL = URL(string: "https://bff.balm.test")!

    public static func storedAuth(
        accessToken: String = "access-1",
        refreshToken: String = "refresh-1",
        expiresIn: TimeInterval = 3600
    ) -> StoredAuth {
        StoredAuth(
            accessToken: accessToken,
            refreshToken: refreshToken,
            accessTokenExpiresAt: Date().addingTimeInterval(expiresIn),
            cloudId: cloudId,
            siteName: "Test Site",
            siteURL: URL(string: "https://test-site.atlassian.net")!,
            scopes: ["read:issue:jira"]
        )
    }

    public static var oauthConfig: OAuthConfig {
        OAuthConfig.atlassian(clientID: "test-client", bffBaseURL: bffBaseURL)
    }

    /// Path of a Jira REST v3 resource on the gateway, as `JiraClient` calls it.
    public static func jira(_ path: String) -> String {
        "/ex/jira/\(cloudId)/rest/api/3\(path)"
    }

    public static let refreshPath = "/api/auth/native/refresh"
    public static let exchangePath = "/api/auth/native/exchange"

    public static func tokenJSON(access: String, refresh: String?, expiresIn: Int = 3600) -> String {
        let refreshValue = refresh.map { "\"\($0)\"" } ?? "null"
        return """
        {"access_token":"\(access)","refresh_token":\(refreshValue),"expires_in":\(expiresIn),"scope":"read:issue:jira","token_type":"Bearer"}
        """
    }

    public static let myselfJSON = """
    {"accountId":"user-1","displayName":"Test User","active":true}
    """
}
