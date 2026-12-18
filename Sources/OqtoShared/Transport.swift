import Foundation

/// Sends one HTTP request. Tests replace it with a fake.
package protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

package struct LiveTransport: HTTPTransport {
    private let session: URLSession

    /// `timeout` per request: 30 s in the app; a Notification Service Extension has about 30 s in
    /// all, so it passes less.
    package init(timeout: TimeInterval = 30) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeout
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    package func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}
