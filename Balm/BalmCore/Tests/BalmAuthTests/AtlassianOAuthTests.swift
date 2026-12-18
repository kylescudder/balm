import XCTest
import BalmTestSupport
@testable import BalmAuth

/// Sign-in callback handling, code exchange and refresh through the real
/// `AtlassianOAuth`, against the BFF's response contract in
/// `Server/tests/fixtures` (the BFF's own tests assert it produces those files).
final class AtlassianOAuthTests: XCTestCase {
    private var server: FakeHTTPServer!
    private var oauth: AtlassianOAuth!

    override func setUp() {
        super.setUp()
        server = FakeHTTPServer()
        oauth = AtlassianOAuth(config: Fixtures.oauthConfig, urlSession: server.makeSession())
    }

    override func tearDown() {
        oauth = nil
        server = nil
        super.tearDown()
    }

    private static func fixture(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // BalmAuthTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // BalmCore
            .deletingLastPathComponent() // Balm
            .deletingLastPathComponent() // repository root
        return try String(
            contentsOf: root.appending(path: "Server/tests/fixtures/\(name)"),
            encoding: .utf8
        )
    }

    private func callback(_ query: String) -> URL {
        URL(string: "balm://auth/callback?\(query)")!
    }

    // MARK: - Callback

    func testCallbackWithMatchingStateYieldsTheCode() throws {
        XCTAssertEqual(try oauth.extractCode(from: callback("code=abc&state=s1"), expectedState: "s1"), "abc")
    }

    func testCallbackWithAnotherStateIsRejectedBeforeAnythingElse() {
        XCTAssertThrowsError(try oauth.extractCode(from: callback("code=abc&state=forged"), expectedState: "s1")) {
            XCTAssertEqual($0 as? AuthError, .stateMismatch)
        }
        XCTAssertThrowsError(try oauth.extractCode(from: callback("error=access_denied"), expectedState: "s1")) {
            XCTAssertEqual($0 as? AuthError, .stateMismatch, "a callback without our state must never be trusted")
        }
    }

    func testDeniedConsentIsReported() {
        XCTAssertThrowsError(try oauth.extractCode(from: callback("error=access_denied&state=s1"), expectedState: "s1")) {
            XCTAssertEqual($0 as? AuthError, .refreshFailed(reason: "access_denied"))
        }
    }

    func testCallbackWithoutACodeIsRejected() {
        for query in ["state=s1", "code=&state=s1"] {
            XCTAssertThrowsError(try oauth.extractCode(from: callback(query), expectedState: "s1")) {
                XCTAssertEqual($0 as? AuthError, .missingCode, query)
            }
        }
    }

    // MARK: - Exchange

    func testExchangeSendsTheVerifierAndStoresTheResolvedSite() async throws {
        server.on("POST", Fixtures.exchangePath, respond: .json(try Self.fixture("exchange-response.json")))

        let before = Date()
        let auth = try await oauth.exchangeCode("the-code", verifier: "the-verifier")

        let sent = try XCTUnwrap(server.requests("POST", Fixtures.exchangePath).first?.jsonObject)
        XCTAssertEqual(sent["code"] as? String, "the-code")
        XCTAssertEqual(sent["code_verifier"] as? String, "the-verifier")
        XCTAssertEqual(sent["redirect_uri"] as? String, "balm://auth/callback")
        XCTAssertNil(sent["client_secret"], "the app must never hold the client secret")

        XCTAssertEqual(auth.accessToken, "fixture-access")
        XCTAssertEqual(auth.refreshToken, "fixture-refresh")
        XCTAssertEqual(auth.cloudId, "fixture-cloud")
        XCTAssertEqual(auth.siteName, "Fixture Site")
        XCTAssertEqual(auth.siteURL, URL(string: "https://fixture.atlassian.net"))
        XCTAssertEqual(auth.scopes, ["read:issue:jira", "read:user:jira"])
        XCTAssertEqual(auth.accessTokenExpiresAt.timeIntervalSince(before), 3600, accuracy: 5)
    }

    func testRejectedExchangeSurfacesTheBFFError() async {
        server.on("POST", Fixtures.exchangePath, respond: .json(
            #"{"error":"Token exchange failed","details":"invalid_grant"}"#, status: 400
        ))
        do {
            _ = try await oauth.exchangeCode("stale-code", verifier: "v")
            XCTFail("a rejected code must not produce a session")
        } catch AuthError.http(let status, let body) {
            XCTAssertEqual(status, 400)
            XCTAssertTrue(body?.contains("invalid_grant") == true)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testExchangeWithoutAnAccessTokenIsRejected() async throws {
        let body = try Self.fixture("exchange-response.json")
            .replacingOccurrences(of: #""access_token": "fixture-access""#, with: #""access_token": """#)
        server.on("POST", Fixtures.exchangePath, respond: .json(body))
        do {
            _ = try await oauth.exchangeCode("c", verifier: "v")
            XCTFail("an empty token must not produce a session")
        } catch {
            XCTAssertEqual(error as? AuthError, .missingTokenInResponse)
        }
    }

    // MARK: - Refresh

    func testRefreshDecodesTheBFFResponse() async throws {
        server.on("POST", Fixtures.refreshPath, respond: .json(try Self.fixture("refresh-response.json")))

        let response = try await oauth.refresh(refreshToken: "r1")

        XCTAssertEqual(server.requests("POST", Fixtures.refreshPath).first?.jsonObject?["refresh_token"] as? String, "r1")
        XCTAssertEqual(response.accessToken, "fixture-access-2")
        XCTAssertEqual(response.refreshToken, "fixture-refresh-2")
        XCTAssertEqual(response.expiresIn, 3600)
    }

    func testOnlyClientErrorsOnRefreshMeanTheSessionHasExpired() async {
        for status in [400, 401, 403] {
            server.on("POST", Fixtures.refreshPath, respond: .json(#"{"error":"invalid_grant"}"#, status: status))
            do {
                _ = try await oauth.refresh(refreshToken: "r")
                XCTFail("status \(status) must fail")
            } catch {
                XCTAssertEqual(error as? AuthError, .sessionExpired, "status \(status)")
            }
        }
        for status in [429, 500, 502, 503] {
            server.on("POST", Fixtures.refreshPath, respond: .status(status))
            do {
                _ = try await oauth.refresh(refreshToken: "r")
                XCTFail("status \(status) must fail")
            } catch AuthError.http(let received, _) {
                XCTAssertEqual(received, status, "a server-side failure is transient, not an expired session")
            } catch {
                XCTFail("status \(status): unexpected \(error)")
            }
        }
    }
}
