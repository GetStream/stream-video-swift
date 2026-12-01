//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

/// Answers every request with the status and body a test sets, or never
/// answers. The state is shared, so a test calls ``reset()`` in `setUp`.
final class StubHLSPlaylistProtocol: URLProtocol, @unchecked Sendable {

    private static let lock = NSLock()
    private nonisolated(unsafe) static var _statusCode = 200
    private nonisolated(unsafe) static var _body = Data()
    private nonisolated(unsafe) static var _hangs = false
    private nonisolated(unsafe) static var _requests: [URL] = []
    private nonisolated(unsafe) static var _stopCount = 0

    static var statusCode: Int {
        get { lock.withLock { _statusCode } }
        set { lock.withLock { _statusCode = newValue } }
    }

    static var body: Data {
        get { lock.withLock { _body } }
        set { lock.withLock { _body = newValue } }
    }

    /// Whether the request never gets an answer.
    static var hangs: Bool {
        get { lock.withLock { _hangs } }
        set { lock.withLock { _hangs = newValue } }
    }

    /// The URLs that were requested.
    static var requests: [URL] { lock.withLock { _requests } }

    /// How many requests were cancelled.
    static var stopCount: Int { lock.withLock { _stopCount } }

    static func reset() {
        lock.withLock {
            _statusCode = 200
            _body = Data()
            _hangs = false
            _requests = []
            _stopCount = 0
        }
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubHLSPlaylistProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock { Self._requests.append(request.url!) }
        guard !Self.hangs else { return }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: Self.statusCode,
            httpVersion: nil,
            headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        Self.lock.withLock { Self._stopCount += 1 }
    }
}
