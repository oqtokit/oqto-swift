import Foundation
import OqtoShared

struct APIClient: Sendable {
    let baseURL: URL
    let apiKey: String
    let transport: any HTTPTransport

    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    func post<Body: Encodable, Response: Decodable>(_ path: String, body: Body) async throws -> Response {
        let (data, http) = try await send(path, json: try Self.encoder.encode(body))
        guard (200..<300).contains(http.statusCode) else {
            let apiError = try? Self.decoder.decode(APIErrorResponse.self, from: data)
            throw OqtoError.server(status: http.statusCode,
                                   code: apiError?.error.code,
                                   message: apiError?.error.message)
        }
        return try Self.decoder.decode(Response.self, from: data)
    }

    /// Posts an already encoded JSON body and returns the raw response, for callers that
    /// decide per status code (the event pipeline).
    func send(_ path: String, json: Data) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("oqto-swift/\(Oqto.version)", forHTTPHeaderField: "User-Agent")
        request.httpBody = json
        return try await transport.send(request)
    }
}
