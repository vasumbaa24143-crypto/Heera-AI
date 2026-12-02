import Foundation

enum APIError: LocalizedError {
    case badURL
    case server(String)
    case status(Int)
    case transport(String)
    case decoding

    var errorDescription: String? {
        switch self {
        case .badURL: return "That server address doesn't look right."
        case .server(let message): return message
        case .status(401): return "The server didn't accept the token."
        case .status(let code): return "The server answered with an error (\(code))."
        case .transport(let message): return "Couldn't reach Heera: \(message)"
        case .decoding: return "The server sent something this app doesn't understand. Is the backend up to date?"
        }
    }
}

/// Talks to pluto/api.py. Every call carries the bearer token.
struct APIClient {
    let baseURL: URL
    let token: String

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 150   // a slow AI provider can take a while
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    private func send(_ path: String, method: String = "GET", query: [URLQueryItem] = [],
                      body: Data? = nil, contentType: String? = nil,
                      headers: [String: String] = [:]) async throws -> Data {
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw APIError.badURL
        }
        comps.path = (comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path) + path
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw APIError.badURL }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let data: Data
        let response: URLResponse
        do {
            if let body {
                (data, response) = try await Self.session.upload(for: req, from: body)
            } else {
                (data, response) = try await Self.session.data(for: req)
            }
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.status(0) }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode != 401, let e = try? Self.decoder.decode(ErrorDTO.self, from: data) {
                throw APIError.server(e.error)
            }
            throw APIError.status(http.statusCode)
        }
        return data
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try Self.decoder.decode(type, from: data) } catch { throw APIError.decoding }
    }

    private func json(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object)
    }

    // MARK: - Calls

    func health() async throws -> HealthDTO {
        try decode(HealthDTO.self, try await send("/api/health"))
    }

    func status() async throws -> StatusDTO {
        try decode(StatusDTO.self, try await send("/api/status"))
    }

    func messages(after: Int = 0, limit: Int = 200) async throws -> [MessageDTO] {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if after > 0 { q.append(URLQueryItem(name: "after", value: String(after))) }
        return try decode(MessagesResponse.self, try await send("/api/messages", query: q)).messages
    }

    func items() async throws -> ItemsResponse {
        try decode(ItemsResponse.self, try await send("/api/items"))
    }

    func chat(_ text: String, replyingTo: String? = nil) async throws -> ChatResponse {
        var body: [String: Any] = ["text": text]
        if let replyingTo { body["replying_to"] = replyingTo }
        let data = try await send("/api/chat", method: "POST", body: json(body),
                                  contentType: "application/json")
        return try decode(ChatResponse.self, data)
    }

    func voice(_ audio: Data, mime: String = "audio/wav", replyingTo: String? = nil) async throws -> ChatResponse {
        var headers: [String: String] = [:]
        if let replyingTo { headers["X-Replying-To-B64"] = Data(replyingTo.utf8).base64EncodedString() }
        let data = try await send("/api/voice", method: "POST", body: audio, contentType: mime,
                                  headers: headers)
        return try decode(ChatResponse.self, data)
    }

    func press(_ buttonData: String) async throws -> ChatResponse {
        let data = try await send("/api/button", method: "POST", body: json(["data": buttonData]),
                                  contentType: "application/json")
        return try decode(ChatResponse.self, data)
    }

    func command(_ name: String, _ arg: String? = nil) async throws -> ReplyDTO {
        var body: [String: Any] = ["name": name]
        if let arg { body["arg"] = arg }
        let data = try await send("/api/command", method: "POST", body: json(body),
                                  contentType: "application/json")
        let replies = try decode(ChatResponse.self, data).replies
        return replies.first ?? ReplyDTO(text: "", buttons: [])
    }

    func export() async throws -> Data {
        try await send("/api/export")
    }
}
