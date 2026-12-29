import XCTest
import BalmAuth
import BalmModels
import BalmTestSupport
@testable import BalmAPI

/// The shared Jira transport: real `JiraClient`, `TokenStore` and
/// `AtlassianOAuth`, with only the BFF and the Jira gateway replaced.
final class JiraClientTests: XCTestCase {
    private var server: FakeHTTPServer!
    private var storage: InMemoryAuthStorage!
    private var client: JiraClient!

    override func setUp() {
        super.setUp()
        server = FakeHTTPServer()
        storage = InMemoryAuthStorage(Fixtures.storedAuth(accessToken: "access-1", refreshToken: "refresh-1"))
        let session = server.makeSession()
        let oauth = AtlassianOAuth(config: Fixtures.oauthConfig, urlSession: session)
        client = JiraClient(tokens: TokenStore(storage: storage, refresher: oauth), session: session)
    }

    override func tearDown() {
        client = nil
        storage = nil
        server = nil
        super.tearDown()
    }

    func testRequestsCarryTheBearerTokenToTheSiteGateway() async throws {
        server.on("GET", Fixtures.jira("/myself"), respond: .json(Fixtures.myselfJSON))

        let user = try await client.send(UserEndpoints.Myself())

        XCTAssertEqual(user.accountId, "user-1")
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.url.host, "api.atlassian.com")
        XCTAssertEqual(request.path, "/ex/jira/\(Fixtures.cloudId)/rest/api/3/myself")
        XCTAssertEqual(request.header("Authorization"), "Bearer access-1")
    }

    func testUnauthorizedResponseRefreshesAndRetriesOnce() async throws {
        server.on("GET", Fixtures.jira("/myself"), sequence: [.status(401), .json(Fixtures.myselfJSON)])
        server.on("POST", Fixtures.refreshPath, respond: .json(Fixtures.tokenJSON(access: "access-2", refresh: "refresh-2")))

        let user = try await client.send(UserEndpoints.Myself())

        XCTAssertEqual(user.displayName, "Test User")
        let calls = server.requests("GET", Fixtures.jira("/myself"))
        XCTAssertEqual(calls.map { $0.header("Authorization") }, ["Bearer access-1", "Bearer access-2"])
        XCTAssertEqual(server.requests("POST", Fixtures.refreshPath).count, 1)
        XCTAssertEqual(storage.stored?.refreshToken, "refresh-2")
    }

    func testSecondUnauthorizedResponseIsReturnedNotRetriedForever() async {
        server.on("GET", Fixtures.jira("/myself"), respond: .status(401, "nope"))
        server.on("POST", Fixtures.refreshPath, respond: .json(Fixtures.tokenJSON(access: "access-2", refresh: "refresh-2")))

        await assertJiraError(.http(status: 401, body: "nope")) { _ = try await self.client.send(UserEndpoints.Myself()) }
        XCTAssertEqual(server.requests("GET", Fixtures.jira("/myself")).count, 2)
    }

    func testExpiredSessionDuringARequestFailsWithSessionExpired() async {
        server.on("GET", Fixtures.jira("/myself"), respond: .status(401))
        server.on("POST", Fixtures.refreshPath, respond: .json(#"{"error":"invalid_grant"}"#, status: 400))

        do {
            _ = try await client.send(UserEndpoints.Myself())
            XCTFail("a dead refresh token must fail the request")
        } catch {
            XCTAssertEqual(error as? AuthError, .sessionExpired)
        }
    }

    func testServerErrorsKeepTheirStatusAndBody() async {
        server.on("GET", Fixtures.jira("/myself"), respond: .status(503, "maintenance"))
        await assertJiraError(.http(status: 503, body: "maintenance")) { _ = try await self.client.send(UserEndpoints.Myself()) }
        XCTAssertTrue(server.requests("POST", Fixtures.refreshPath).isEmpty, "only a 401 refreshes")
    }

    func testMalformedJSONIsADecodingError() async {
        server.on("GET", Fixtures.jira("/myself"), respond: .json(#"{"displayName":"no account id"}"#))
        do {
            _ = try await client.send(UserEndpoints.Myself())
            XCTFail("an invalid body must not decode")
        } catch JiraError.decoding {
            // expected
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    private func assertJiraError(
        _ expected: JiraError,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? JiraError, expected, file: file, line: line)
        }
    }
}
