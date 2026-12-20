import XCTest
import BalmAPI
import BalmAuth
import BalmModels
import BalmTestSupport
@testable import BalmFeatures

/// Issue detail journeys through the real view model and `JiraClient`, with
/// only the Jira gateway replaced: load, change status, edit a field and
/// comment, including what the user sees when Jira refuses a change.
@MainActor
final class IssueDetailViewModelTests: XCTestCase {
    private var server: FakeHTTPServer!
    private var toaster: Toaster!
    private var model: IssueDetailViewModel!

    private let issuePath = Fixtures.jira("/issue/ABC-1")
    private let transitionsPath = Fixtures.jira("/issue/ABC-1/transitions")
    private let commentPath = Fixtures.jira("/issue/ABC-1/comment")

    private static let issueJSON = """
    {
      "id": "10000",
      "key": "ABC-1",
      "fields": {
        "summary": "Checkout times out",
        "status": { "name": "To Do", "statusCategory": { "key": "new", "colorName": "blue-gray" } },
        "issuetype": { "name": "Bug" },
        "priority": { "name": "Medium" },
        "labels": [],
        "comment": { "comments": [] },
        "attachment": [],
        "issuelinks": []
      }
    }
    """

    private static func transitionsJSON(_ pairs: [(id: String, to: String, category: String)]) -> String {
        let items = pairs.map {
            #"{"id":"\#($0.id)","name":"\#($0.to)","to":{"name":"\#($0.to)","statusCategory":{"key":"\#($0.category)","colorName":"yellow"}}}"#
        }
        return #"{"transitions":[\#(items.joined(separator: ","))]}"#
    }

    override func setUp() async throws {
        try await super.setUp()
        server = FakeHTTPServer()
        server.on("GET", issuePath, respond: .json(Self.issueJSON))
        server.on("GET", transitionsPath, respond: .json(Self.transitionsJSON([
            ("21", "In Progress", "indeterminate"), ("31", "Done", "done")
        ])))
        server.on("GET", Fixtures.jira("/field"), respond: .json("[]"))

        let session = server.makeSession()
        let tokens = TokenStore(
            storage: InMemoryAuthStorage(Fixtures.storedAuth()),
            refresher: AtlassianOAuth(config: Fixtures.oauthConfig, urlSession: session)
        )
        toaster = Toaster()
        model = IssueDetailViewModel(
            issueKey: "ABC-1",
            api: JiraClient(tokens: tokens, session: session),
            toaster: toaster
        )
    }

    override func tearDown() async throws {
        model = nil
        toaster = nil
        server = nil
        try await super.tearDown()
    }

    /// Reloads and waits for the load to finish, whatever its outcome.
    private func reloadAndWait() async throws {
        await model.reload().value
    }

    private func loadIssue() async throws {
        try await reloadAndWait()
        XCTAssertEqual(model.loadState, .loaded)
    }

    private var lastToast: Toaster.Toast? { toaster.toasts.last }

    func testIssueAndItsTransitionsLoad() async throws {
        try await loadIssue()

        XCTAssertEqual(model.issue?.summary, "Checkout times out")
        XCTAssertEqual(model.issue?.status.name, "To Do")
        XCTAssertEqual(model.transitions.map(\.id), ["21", "31"])
    }

    func testFailedLoadIsShownAndRetryRecovers() async throws {
        server.on("GET", issuePath, sequence: [.status(500, "boom"), .json(Self.issueJSON)])

        try await reloadAndWait()
        XCTAssertTrue(model.loadState.isFailed, "a 500 must surface as a failed load")
        XCTAssertNil(model.issue)

        try await loadIssue()
        XCTAssertEqual(model.issue?.key, "ABC-1")
    }

    func testStatusChangeIsSentAndKept() async throws {
        try await loadIssue()
        server.on("POST", transitionsPath, respond: .status(204))
        let start = try XCTUnwrap(model.transitions.first { $0.id == "21" })

        await model.applyTransition(start)

        let sent = server.requests("POST", transitionsPath)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual((sent.first?.jsonObject?["transition"] as? [String: Any])?["id"] as? String, "21")
        XCTAssertEqual(model.issue?.status.name, "In Progress")
        XCTAssertEqual(lastToast?.kind, .success)
        XCTAssertEqual(server.requests("GET", transitionsPath).count, 2, "transitions are refetched for the new status")
    }

    func testRefusedStatusChangeRollsBackAndTellsTheUser() async throws {
        try await loadIssue()
        server.on("POST", transitionsPath, respond: .json(#"{"errorMessages":["Transition not allowed"]}"#, status: 400))
        let done = try XCTUnwrap(model.transitions.first { $0.id == "31" })

        await model.applyTransition(done)

        XCTAssertEqual(model.issue?.status.name, "To Do", "a refused change must not look applied")
        XCTAssertEqual(lastToast?.kind, .error)
        XCTAssertTrue(lastToast?.message.hasPrefix("Couldn't change status") == true, lastToast?.message ?? "no toast")
    }

    func testRefusedChangeDoesNotBlockTheNextOne() async throws {
        try await loadIssue()
        server.on("POST", transitionsPath, sequence: [.status(400), .status(204)])
        let start = try XCTUnwrap(model.transitions.first { $0.id == "21" })

        await model.applyTransition(start)
        await model.applyTransition(start)

        XCTAssertEqual(server.requests("POST", transitionsPath).count, 2)
        XCTAssertEqual(model.issue?.status.name, "In Progress")
    }

    func testFieldEditIsSentAndARefusedEditRollsBack() async throws {
        try await loadIssue()
        server.on("PUT", issuePath, sequence: [.status(204), .status(500)])

        await model.setPriority("High")
        XCTAssertEqual(model.issue?.priority.name, "High")
        let fields = server.requests("PUT", issuePath).first?.jsonObject?["fields"] as? [String: Any]
        XCTAssertEqual((fields?["priority"] as? [String: Any])?["name"] as? String, "High")

        await model.setPriority("Lowest")
        XCTAssertEqual(model.issue?.priority.name, "High", "a refused edit must restore the last saved value")
        XCTAssertEqual(lastToast?.kind, .error)
    }

    func testCommentIsPostedAndReplacesThePlaceholder() async throws {
        try await loadIssue()
        server.on("POST", commentPath, respond: .json("""
        {"id":"20001","author":{"displayName":"Test User"},"created":"2026-12-01T10:00:00.000+0000",
         "body":{"type":"doc","version":1,"content":[{"type":"paragraph","content":[{"type":"text","text":"Looking now"}]}]}}
        """, status: 201))

        await model.addComment(plainText: "  Looking now  ")

        let body = server.requests("POST", commentPath).first?.jsonObject?["body"] as? [String: Any]
        XCTAssertEqual(body?["type"] as? String, "doc", "comments are sent as ADF")
        XCTAssertEqual(model.details.comments.map(\.id), ["20001"])
        XCTAssertEqual(lastToast?.kind, .success)
    }

    func testRefusedCommentIsRemovedAndReported() async throws {
        try await loadIssue()
        server.on("POST", commentPath, respond: .status(500))

        await model.addComment(plainText: "Will this post?")

        XCTAssertTrue(model.details.comments.isEmpty, "a failed comment must not look posted")
        XCTAssertTrue(lastToast?.message.hasPrefix("Couldn't post comment") == true, lastToast?.message ?? "no toast")
    }

    func testBlankCommentIsNotSent() async throws {
        try await loadIssue()
        await model.addComment(plainText: "   \n ")
        XCTAssertTrue(server.requests("POST", commentPath).isEmpty)
    }
}

private extension IssueDetailViewModel.LoadState {
    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}
