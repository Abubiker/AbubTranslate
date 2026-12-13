import Foundation
@testable import AbubTranslate

struct RecordedHTTPRequest: Sendable {
    let url: URL?
    let method: String
    let headers: [String: String]
    let body: Data?

    var json: [String: Any]? {
        guard let body else { return nil }
        return try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    }
}

struct StubHTTPResponse: Sendable {
    var status: Int = 200
    var body: Data = Data()
    var headers: [String: String] = ["Content-Type": "application/json"]

    static func json(_ string: String, status: Int = 200) -> StubHTTPResponse {
        StubHTTPResponse(status: status, body: Data(string.utf8))
    }
}

final class HTTPStubServer: @unchecked Sendable {
    static let shared = HTTPStubServer()

    private let lock = NSLock()
    private var handler: (@Sendable (RecordedHTTPRequest) -> StubHTTPResponse)?
    private var recorded: [RecordedHTTPRequest] = []

    static func start(_ handler: @escaping @Sendable (RecordedHTTPRequest) -> StubHTTPResponse) {
        shared.lock.lock()
        shared.handler = handler
        shared.recorded = []
        shared.lock.unlock()
        TranslationHTTP.session = TranslationHTTP.makeEphemeralSession(protocolClasses: [TestStubURLProtocol.self])
    }

    static func stop() {
        shared.lock.lock()
        shared.handler = nil
        shared.recorded = []
        shared.lock.unlock()
        TranslationHTTP.session = TranslationHTTP.makeEphemeralSession()
    }

    static var requests: [RecordedHTTPRequest] {
        shared.lock.lock(); defer { shared.lock.unlock() }
        return shared.recorded
    }

    static var lastRequest: RecordedHTTPRequest? { requests.last }

    static func handle(_ request: RecordedHTTPRequest) -> StubHTTPResponse {
        shared.lock.lock()
        let fn = shared.handler
        shared.recorded.append(request)
        shared.lock.unlock()
        return fn?(request) ?? StubHTTPResponse(status: 500, body: Data("NO_STUB".utf8))
    }
}

final class TestStubURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let recorded = RecordedHTTPRequest(
            url: request.url,
            method: request.httpMethod ?? "GET",
            headers: request.allHTTPHeaderFields ?? [:],
            body: Self.readBody(of: request)
        )
        let stub = HTTPStubServer.handle(recorded)
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://stub.invalid")!,
            statusCode: stub.status,
            httpVersion: "HTTP/1.1",
            headerFields: stub.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !stub.body.isEmpty {
            client?.urlProtocol(self, didLoad: stub.body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readBody(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data.isEmpty ? nil : data
    }
}
