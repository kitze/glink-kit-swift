import Foundation

/// Captured HTTP request snapshot for assertions.
struct RecordedRequest: Sendable {
    let url: URL
    let method: String
    let headers: [String: String]
    let body: Data?

    func header(_ name: String) -> String? {
        for (k, v) in headers where k.caseInsensitiveCompare(name) == .orderedSame {
            return v
        }
        return nil
    }

    func jsonObject() throws -> [String: Any] {
        guard let body, !body.isEmpty else { return [:] }
        let obj = try JSONSerialization.jsonObject(with: body, options: [])
        return (obj as? [String: Any]) ?? [:]
    }
}

/// Thread-safe per-host router for `MockURLProtocol` so tests are completely isolated.
final class MockHTTPStore: @unchecked Sendable {
    typealias Handler = @Sendable (RecordedRequest) throws -> (statusCode: Int, headers: [String: String], body: Data)

    static let shared = MockHTTPStore()

    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]
    private var recorded: [String: [RecordedRequest]] = [:]

    func register(hosts: [String], handler: @escaping Handler) {
        lock.lock()
        defer { lock.unlock() }
        for host in hosts {
            let key = host.lowercased()
            handlers[key] = handler
            recorded[key] = []
        }
    }

    func unregister(hosts: [String]) {
        lock.lock()
        defer { lock.unlock() }
        for host in hosts {
            let key = host.lowercased()
            handlers.removeValue(forKey: key)
            recorded.removeValue(forKey: key)
        }
    }

    func requests(forHost host: String) -> [RecordedRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded[host.lowercased()] ?? []
    }

    func handle(_ request: RecordedRequest) throws -> (statusCode: Int, headers: [String: String], body: Data) {
        let host = (request.url.host ?? "").lowercased()
        let handler: Handler?
        lock.lock()
        recorded[host, default: []].append(request)
        handler = handlers[host]
        lock.unlock()

        guard let handler else {
            return (
                404,
                ["Content-Type": "application/json"],
                Data(#"{"error":"No mock handler registered for host","code":"MOCK_NOT_FOUND"}"#.utf8)
            )
        }
        return try handler(request)
    }
}

/// Custom `URLProtocol` that intercepts requests and forwards them to `MockHTTPStore`.
final class MockURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        let bodyData = readBody(from: request)
        let recorded = RecordedRequest(
            url: url,
            method: request.httpMethod ?? "GET",
            headers: request.allHTTPHeaderFields ?? [:],
            body: bodyData
        )

        do {
            let result = try MockHTTPStore.shared.handle(recorded)
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: result.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: result.headers
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }

            // Simulate redirect handling through URLSessionTaskDelegate when returning 3xx with Location.
            if (300..<400).contains(result.statusCode),
               let location = result.headers.first(where: { $0.key.caseInsensitiveCompare("Location") == .orderedSame })?.value,
               let nextURL = URL(string: location, relativeTo: url)?.absoluteURL {
                var redirected = URLRequest(url: nextURL)
                redirected.httpMethod = request.httpMethod
                client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
                // Also deliver response if delegate declines redirection.
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if !result.body.isEmpty {
                    client?.urlProtocol(self, didLoad: result.body)
                }
                client?.urlProtocolDidFinishLoading(self)
                return
            }

            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !result.body.isEmpty {
                client?.urlProtocol(self, didLoad: result.body)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private func readBody(from request: URLRequest) -> Data? {
        if let httpBody = request.httpBody {
            return httpBody
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }

        var data = Data()
        let bufferSize = 16 * 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read < 0 { break }
            if read == 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

func makeMockURLSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockURLProtocol.self]
    return URLSession(configuration: config)
}

func jsonResponse(_ json: String, status: Int = 200, extraHeaders: [String: String] = [:]) -> (Int, [String: String], Data) {
    var headers = ["Content-Type": "application/json; charset=utf-8"]
    for (k, v) in extraHeaders {
        headers[k] = v
    }
    return (status, headers, Data(json.utf8))
}
