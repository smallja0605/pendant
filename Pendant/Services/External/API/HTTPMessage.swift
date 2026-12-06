import Foundation

/// One request of the local interface: method, path (query stripped, percent-decoded), lower-cased headers and the body.
struct APIRequest: Sendable {
    var method: String
    var path: String
    var headers: [String: String]
    var body: Data
    var query: [String: String] = [:]

    func header(_ name: String) -> String? { headers[name.lowercased()] }
}

struct APIResponse: Sendable {
    var status: Int
    var body: Data
    var contentType = "application/json; charset=utf-8"
    var extraHeaders: [String: String] = [:]
    /// Set for a Server-Sent Events answer: the connection stays open and later events of this app are written to it.
    var stream: Stream?

    struct Stream: Sendable {
        var appID: String
        /// Events the app missed, sent right after the head.
        var backlog: Data
    }

    static func json(_ object: [String: Any], status: Int = 200) -> APIResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return APIResponse(status: status, body: data)
    }

    static func ok() -> APIResponse { .json(["ok": true]) }

    static func error(_ status: Int, _ code: String, _ message: String) -> APIResponse {
        .json(["error": ["code": code, "message": message]], status: status)
    }

    static let reasons = [
        200: "OK", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
        405: "Method Not Allowed",
        408: "Request Timeout", 409: "Conflict", 413: "Payload Too Large", 415: "Unsupported Media Type", 422: "Unprocessable Content",
        429: "Too Many Requests", 431: "Request Header Fields Too Large", 501: "Not Implemented",
    ]

    private var streamHead: Data {
        var head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nConnection: keep-alive\r\n"
        head += "X-Content-Type-Options: nosniff\r\n"
        for (name, value) in extraHeaders.sorted(by: { $0.key < $1.key }) { head += "\(name): \(value)\r\n" }
        return Data((head + "\r\n").utf8)
    }

    /// The bytes sent back (the connection is closed after them, except for an event stream).
    var serialized: Data {
        if let stream { return streamHead + Data(": connected\n\n".utf8) + stream.backlog }
        var head = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Status")\r\n"
        head += "Content-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        head += "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
        for (name, value) in extraHeaders.sorted(by: { $0.key < $1.key }) { head += "\(name): \(value)\r\n" }
        head += "\r\n"
        return Data(head.utf8) + body
    }
}

/// A response doubles as the error of an internal step that turns a request away.
extension APIResponse: Error {}

/// Reads one request from the bytes received so far. Pure, so it is testable without a socket.
enum HTTPParser {
    static let maxHeaderBytes = 16 * 1024
    static let maxBodyBytes = 512 * 1024

    enum Result {
        case incomplete
        case request(APIRequest)
        case failure(APIResponse)
    }

    private static func parseHeaders(_ lines: [String]) -> [String: String]? {
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty else { return nil }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return headers
    }

    private static func contentLength(_ headers: [String: String]) -> Swift.Result<Int, APIResponse> {
        guard let raw = headers["content-length"] else { return .success(0) }
        guard let value = Int(raw), value >= 0 else { return .failure(.error(400, "bad_request", "Content-Length is not a number.")) }
        guard value <= maxBodyBytes else { return .failure(.error(413, "body_too_large", "The body is too large.")) }
        return .success(value)
    }

    private static func parseQuery(_ target: String) -> [String: String] {
        guard let mark = target.firstIndex(of: "?") else { return [:] }
        var result: [String: String] = [:]
        for pair in target[target.index(after: mark)...].split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = parts.first?.removingPercentEncoding else { continue }
            result[key] = parts.count > 1 ? parts[1].removingPercentEncoding ?? "" : ""
        }
        return result
    }

    static func parse(_ data: Data) -> Result {
        let separator = Data("\r\n\r\n".utf8)
        guard let end = data.range(of: separator) else {
            return data.count > maxHeaderBytes
                ? .failure(.error(431, "header_too_large", "Headers are too large.")) : .incomplete
        }
        guard end.lowerBound <= maxHeaderBytes else { return .failure(.error(431, "header_too_large", "Headers are too large.")) }
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else {
            return .failure(.error(400, "bad_request", "The request is not valid text."))
        }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else {
            return .failure(.error(400, "bad_request", "The request line is malformed."))
        }
        guard let headers = parseHeaders(lines) else { return .failure(.error(400, "bad_request", "A header is malformed.")) }
        if headers["transfer-encoding"] != nil {
            return .failure(.error(501, "not_implemented", "Chunked bodies are not supported; send Content-Length."))
        }
        let length: Int
        switch contentLength(headers) {
        case let .success(value): length = value
        case let .failure(response): return .failure(response)
        }
        let bodyStart = end.upperBound
        guard data.count - bodyStart >= length else { return .incomplete }
        let body = Data(data[bodyStart..<(bodyStart + length)])
        let target = String(requestLine[1])
        let rawPath = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
        guard rawPath.hasPrefix("/"), let path = rawPath.removingPercentEncoding else {
            return .failure(.error(400, "bad_request", "The path is malformed."))
        }
        return .request(APIRequest(method: String(requestLine[0]).uppercased(), path: path, headers: headers, body: body,
                                   query: parseQuery(target)))
    }
}
