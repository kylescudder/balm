import XCTest
import BalmAPI
import BalmAuth
import BalmModels
import BalmTestSupport
@testable import BalmFeatures

/// Launch, session restore and sign-out through the real composition root,
/// with the Keychain replaced by memory and only the network faked.
@MainActor
final class AppEnvironmentTests: XCTestCase {
    private var server: FakeHTTPServer!
    private var storage: InMemoryAuthStorage!
    private var env: AppEnvironment!

    override func setUp() async throws {
        try await super.setUp()
        server = FakeHTTPServer()
        storage = InMemoryAuthStorage()
    }

    override func tearDown() async throws {
        await env?.signOut()
        env = nil
        storage = nil
        server = nil
        try await super.tearDown()
    }

    private func launch() async -> AppEnvironment {
        let session = server.makeSession()
        let config = Fixtures.oauthConfig
        let oauth = AtlassianOAuth(config: config, urlSession: session)
        let tokens = TokenStore(storage: storage, refresher: oauth)
        let api = JiraClient(tokens: tokens, session: session)
        let environment = AppEnvironment(
            oauth: oauth,
            tokenStore: tokens,
            api: api,
            oauthConfig: config,
            // A test process has no app bundle, so there is no notification centre.
            inboxStore: InboxStore(api: api, notificationCenter: { nil })
        )
        env = environment
        await environment.bootstrap()
        return environment
    }

    private var signedInUser: JiraUser?? {
        guard case .signedIn(_, _, let user) = env.authState else { return nil }
        return .some(user)
    }

    func testFirstLaunchShowsSignIn() async {
        let env = await launch()
        XCTAssertEqual(env.authState, .signedOut)
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testStoredSessionIsRestoredWithTheCurrentUser() async throws {
        try storage.saveStoredAuth(Fixtures.storedAuth())
        server.on("GET", Fixtures.jira("/myself"), respond: .json(Fixtures.myselfJSON))

        let env = await launch()

        guard case .signedIn(let siteName, _, let user) = env.authState else {
            return XCTFail("expected a restored session, got \(env.authState)")
        }
        XCTAssertEqual(siteName, "Test Site")
        XCTAssertEqual(user?.accountId, "user-1")
    }

    func testUnreadableStoredSessionFallsBackToSignIn() async {
        storage.damage()
        let env = await launch()
        XCTAssertEqual(env.authState, .signedOut, "a damaged Keychain entry must not crash or strand the user")
        XCTAssertNotNil(env.lastError)
    }

    func testTransientFailureAtLaunchKeepsTheSessionAndRecovers() async throws {
        try storage.saveStoredAuth(Fixtures.storedAuth())
        server.on("GET", Fixtures.jira("/myself"), sequence: [.status(503), .json(Fixtures.myselfJSON)])

        let env = await launch()
        XCTAssertEqual(signedInUser, .some(nil), "an outage must not sign the user out")

        await env.fetchCurrentUserIfNeeded()
        XCTAssertEqual(signedInUser??.accountId, "user-1")
    }

    func testSignOutForgetsTheSessionAndTheActiveProject() async throws {
        try storage.saveStoredAuth(Fixtures.storedAuth())
        server.on("GET", Fixtures.jira("/myself"), respond: .json(Fixtures.myselfJSON))
        let env = await launch()
        env.activeProjectStore.set(JiraProject(id: "1", key: "ABC", name: "Alpha"))

        await env.signOut()

        XCTAssertEqual(env.authState, .signedOut)
        XCTAssertNil(storage.stored)
        XCTAssertNil(env.activeProjectStore.project)
        XCTAssertNil(ActiveProjectStore().project, "the next account must not inherit the project after a relaunch")
        XCTAssertTrue(env.inboxStore.items.isEmpty)
    }
}
