import Foundation
import Synchronization

/// An in-process stand-in for the HTTP services Balm talks to (the Balm BFF and
/// the Atlassian/Jira gateway). It replaces only the network: every request
/// still goes through the real `URLSession`, `JiraClient`, `TokenStore` and
/// `AtlassianOAuth` code. Each server hands out its own `URLSession`, so tests
/// stay isolated even when several servers exist at once.
public final class FakeHTTPServer: Sendable {
    public struct Request: Sendable {
        public let method: String
        public let url: URL
        public let headers: [String: String]
        public let body: Data

        public var path: String { url.path }

        public func query(_ name: String) -> String? {
            URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == name }?.value
        }

        public func header(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

        /// The body decoded as a JSON object, or nil when it is not one.
        public var jsonObject: [String: Any]? {
            (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        }
    }

    public struct Response: Sendable {
        public var status: Int
        public var headers: [String: String]
        public var body: Data

        public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
            self.status = status
            self.headers = headers
            self.body = body
        }

        public static func json(_ text: String, status: Int = 200) -> Response {
            Response(status: status, headers: ["Content-Type": "application/json"], body: Data(text.utf8))
        }

        public static func status(_ status: Int, _ text: String = "") -> Response {
            Response(status: status, body: Data(text.utf8))
        }
    }

    public typealias Handler = @Sendable (Request) -> Response

    private struct Route {
        let method: String
        let path: String
        let handler: Handler
    }

    private struct State {
        var routes: [Route] = []
        var requests: [Request] = []
    }

    static let serverHeader = "X-Balm-Fake-Server"

    public let id = UUID().uuidString
    private let state = Mutex(State())

    public init() {
        FakeHTTPRegistry.shared.register(self)
    }

    deinit {
        FakeHTTPRegistry.shared.unregister(id)
    }

    /// A session whose requests are answered by this server only.
    public func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeHTTPProtocol.self]
        configuration.httpAdditionalHeaders = [Self.serverHeader: id]
        return URLSession(configuration: configuration)
    }

    /// Answers `method path` with `handler`. A later registration for the same
    /// method and path replaces the earlier one.
    public func on(_ method: String, _ path: String, _ handler: @escaping Handler) {
        state.withLock { state in
            state.routes.removeAll { $0.method == method && $0.path == path }
            state.routes.append(Route(method: method, path: path, handler: handler))
        }
    }

    /// Answers `method path` with each response in turn, repeating the last.
    public func on(_ method: String, _ path: String, sequence responses: [Response]) {
        let index = Mutex(0)
        on(method, path) { _ in
            index.withLock { current in
                defer { current += 1 }
                return responses[min(current, responses.count - 1)]
            }
        }
    }

    public func on(_ method: String, _ path: String, respond response: Response) {
        on(method, path) { _ in response }
    }

    /// Every request received, oldest first.
    public var requests: [Request] {
        state.withLock { $0.requests }
    }

    public func requests(_ method: String, _ path: String) -> [Request] {
        requests.filter { $0.method == method && $0.path == path }
    }

    func handle(_ request: Request) -> Response {
        let handler = state.withLock { state -> Handler? in
            state.requests.append(request)
            return state.routes.last { $0.method == request.method && $0.path == request.path }?.handler
        }
        guard let handler else {
            return .status(404, "No fake route for \(request.method) \(request.path)")
        }
        return handler(request)
    }
}

/// Lets the `URLProtocol` find the server a request belongs to.
final class FakeHTTPRegistry: Sendable {
    static let shared = FakeHTTPRegistry()

    private let servers = Mutex([String: FakeHTTPServerReference]())

    func register(_ server: FakeHTTPServer) {
        servers.withLock { $0[server.id] = FakeHTTPServerReference(server: server) }
    }

    func unregister(_ id: String) {
        _ = servers.withLock { $0.removeValue(forKey: id) }
    }

    func server(id: String) -> FakeHTTPServer? {
        servers.withLock { $0[id]?.server }
    }
}

struct FakeHTTPServerReference: Sendable {
    weak var server: FakeHTTPServer?
}

final class FakeHTTPProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        guard let id = request.value(forHTTPHeaderField: FakeHTTPServer.serverHeader),
              let server = FakeHTTPRegistry.shared.server(id: id) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }

        var headers = request.allHTTPHeaderFields ?? [:]
        headers.removeValue(forKey: FakeHTTPServer.serverHeader)
        let incoming = FakeHTTPServer.Request(
            method: request.httpMethod ?? "GET",
            url: url,
            headers: headers,
            body: Self.body(of: request)
        )
        let response = server.handle(incoming)

        var responseHeaders = response.headers
        responseHeaders["Content-Length"] = String(response.body.count)
        guard let http = HTTPURLResponse(
            url: url,
            statusCode: response.status,
            httpVersion: "HTTP/1.1",
            headerFields: responseHeaders
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// `URLSession` moves the body into a stream before a protocol sees it.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
