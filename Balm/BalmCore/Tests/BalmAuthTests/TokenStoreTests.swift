import XCTest
import BalmTestSupport
@testable import BalmAuth

/// The session lifecycle through the real `TokenStore` and `AtlassianOAuth`,
/// with only the Balm BFF replaced at the network boundary.
final class TokenStoreTests: XCTestCase {
    private var server: FakeHTTPServer!
    private var storage: InMemoryAuthStorage!

    override func setUp() {
        super.setUp()
        server = FakeHTTPServer()
        storage = InMemoryAuthStorage()
    }

    override func tearDown() {
        server = nil
        storage = nil
        super.tearDown()
    }

    private func makeStore() -> TokenStore {
        let oauth = AtlassianOAuth(config: Fixtures.oauthConfig, urlSession: server.makeSession())
        return TokenStore(storage: storage, refresher: oauth)
    }

    func testValidAccessTokenIsUsedWithoutRefreshing() async throws {
        try storage.saveStoredAuth(Fixtures.storedAuth(accessToken: "still-good"))
        let snapshot = try await makeStore().snapshot()

        XCTAssertEqual(snapshot.accessToken, "still-good")
        XCTAssertEqual(snapshot.cloudId, Fixtures.cloudId)
        XCTAssertTrue(server.requests.isEmpty, "a valid token must not be refreshed")
    }

    func testExpiredTokenIsRefreshedOnceForConcurrentCallers() async throws {
        try storage.saveStoredAuth(Fixtures.storedAuth(accessToken: "old", refreshToken: "refresh-old", expiresIn: -60))
        server.on("POST", Fixtures.refreshPath, respond: .json(
            Fixtures.tokenJSON(access: "new", refresh: "refresh-rotated")
        ))
        let store = makeStore()

        let tokens = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<5 { group.addTask { try await store.snapshot().accessToken } }
            return try await group.reduce(into: [String]()) { $0.append($1) }
        }

        XCTAssertEqual(tokens, Array(repeating: "new", count: 5))
        let refreshes = server.requests("POST", Fixtures.refreshPath)
        XCTAssertEqual(refreshes.count, 1, "concurrent callers must share one refresh")
        XCTAssertEqual(refreshes.first?.jsonObject?["refresh_token"] as? String, "refresh-old")
        XCTAssertEqual(storage.stored?.refreshToken, "refresh-rotated", "the rotated token must be persisted")
    }

    func testRefreshedSessionSurvivesARelaunch() async throws {
        try storage.saveStoredAuth(Fixtures.storedAuth(accessToken: "old", expiresIn: -60))
        server.on("POST", Fixtures.refreshPath, respond: .json(
            Fixtures.tokenJSON(access: "new", refresh: "refresh-rotated")
        ))
        _ = try await makeStore().snapshot()

        // A fresh TokenStore on the same storage is what the next launch sees.
        let relaunched = makeStore()
        let loaded = try await relaunched.loadCurrent()
        let snapshot = try await relaunched.snapshot()

        XCTAssertEqual(loaded?.refreshToken, "refresh-rotated")
        XCTAssertEqual(snapshot.accessToken, "new")
        XCTAssertEqual(server.requests("POST", Fixtures.refreshPath).count, 1, "the relaunch must reuse the stored token")
    }

    func testRefreshKeepsTheOldRefreshTokenWhenNoneIsReturned() async throws {
        try storage.saveStoredAuth(Fixtures.storedAuth(refreshToken: "keep-me", expiresIn: -60))
        server.on("POST", Fixtures.refreshPath, respond: .json(Fixtures.tokenJSON(access: "new", refresh: nil)))

        _ = try await makeStore().snapshot()

        XCTAssertEqual(storage.stored?.refreshToken, "keep-me")
        XCTAssertEqual(storage.stored?.accessToken, "new")
    }

    func testRejectedRefreshExpiresTheSessionAndAnnouncesItOnce() async throws {
        for status in [400, 401, 403] {
            storage = InMemoryAuthStorage(Fixtures.storedAuth(expiresIn: -60))
            server.on("POST", Fixtures.refreshPath, respond: .json(#"{"error":"invalid_grant"}"#, status: status))
            let store = makeStore()
            let announced = expectation(forNotification: .balmSessionExpired, object: nil)

            await assertThrows(AuthError.sessionExpired, "status \(status)") { _ = try await store.snapshot() }
            await assertThrows(AuthError.sessionExpired, "status \(status), second call") { _ = try await store.snapshot() }

            await fulfillment(of: [announced], timeout: 2)
            // Let any second announcement reach the main actor; one would over-fulfil.
            await Task { @MainActor in }.value
            await Task { @MainActor in }.value
        }
    }

    func testTransientRefreshFailureKeepsTheSessionAndRecovers() async throws {
        try storage.saveStoredAuth(Fixtures.storedAuth(accessToken: "old", expiresIn: -60))
        server.on("POST", Fixtures.refreshPath, sequence: [
            .json(#"{"error":"upstream unavailable"}"#, status: 503),
            .json(Fixtures.tokenJSON(access: "recovered", refresh: "refresh-2"))
        ])
        let store = makeStore()
        let announced = expectation(forNotification: .balmSessionExpired, object: nil)
        announced.isInverted = true

        do {
            _ = try await store.snapshot()
            XCTFail("a 503 refresh must fail")
        } catch AuthError.http(let status, _) {
            XCTAssertEqual(status, 503)
        }
        // The failed refresh must not block the next one.
        let snapshot = try await store.snapshot()

        XCTAssertEqual(snapshot.accessToken, "recovered")
        XCTAssertNotNil(storage.stored, "a transient failure must not sign the user out")
        await fulfillment(of: [announced], timeout: 0.5)
    }

    func testSignOutForgetsTheSession() async throws {
        try storage.saveStoredAuth(Fixtures.storedAuth())
        let store = makeStore()
        _ = try await store.snapshot()

        try await store.signOut()

        XCTAssertNil(storage.stored)
        let loaded = try await store.loadCurrent()
        XCTAssertNil(loaded)
        await assertThrows(AuthError.refreshFailed(reason: "not signed in")) { _ = try await store.snapshot() }
    }

    func testUnreadableStorageSurfacesAnError() async {
        storage.damage()
        do {
            _ = try await makeStore().loadCurrent()
            XCTFail("a damaged entry must not load as a session")
        } catch {
            XCTAssertTrue(error is InMemoryAuthStorage.Failure)
        }
    }

    private func assertThrows(
        _ expected: AuthError,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("expected \(expected) \(message)", file: file, line: line)
        } catch let error as AuthError {
            XCTAssertEqual(error, expected, message, file: file, line: line)
        } catch {
            XCTFail("expected \(expected), got \(error) \(message)", file: file, line: line)
        }
    }
}
