// 화면(웹)과 엔진을 잇는 이 Mac 안의 작은 HTTP 서버.
// 127.0.0.1에만 열고, Host·Origin과 실행할 때마다 새로 만드는 열쇠(token)를 확인합니다.
import Foundation
import Network

struct HTTPRequest {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]   // 소문자 이름
    let body: Data
}

struct HTTPResponse {
    var status = 200
    var type = "application/json; charset=utf-8"
    var body = Data()
    var cache: String? = nil
    static func json(_ obj: Any, status: Int = 200) -> HTTPResponse {
        let d = (try? JSONSerialization.data(withJSONObject: obj, options: [])) ?? Data("{}".utf8)
        return HTTPResponse(status: status, body: d)
    }
    static func encodable<T: Encodable>(_ v: T) -> HTTPResponse {
        HTTPResponse(body: (try? JSONEncoder().encode(v)) ?? Data("{}".utf8))
    }
    static func error(_ message: String, status: Int = 400) -> HTTPResponse { .json(["error": message], status: status) }
}

final class LocalServer {
    let token: String
    private(set) var port: UInt16 = 0
    private let listener: NWListener
    private let queue = DispatchQueue(label: "ntb.server", attributes: .concurrent)
    private let handler: (HTTPRequest) -> HTTPResponse
    static let maxBody = 8 * 1024 * 1024

    init(handler: @escaping (HTTPRequest) -> HTTPResponse) throws {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        token = bytes.map { String(format: "%02x", $0) }.joined()
        self.handler = handler
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        params.acceptLocalOnly = true
        listener = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        var failure: Error?
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let e): failure = e; ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        if let f = failure { throw f }
        guard let p = listener.port?.rawValue, p > 0 else { throw Fail("화면 서버를 열지 못했습니다.") }
        port = p
    }

    var baseURL: String { "http://127.0.0.1:\(port)" }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        read(c, Data())
    }

    private func read(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            guard let self = self else { return }
            var buf = buffer
            if let d = data { buf.append(d) }
            if buf.count > LocalServer.maxBody + 65536 { self.send(c, .error("요청이 너무 큽니다.", status: 413)); return }
            switch self.parse(buf) {
            case .some(.some(let req)): self.send(c, self.guarded(req))
            case .some(.none): self.send(c, .error("잘못된 요청입니다."))
            case .none:
                if done || err != nil { c.cancel() } else { self.read(c, buf) }
            }
        }
    }

    /// nil = 더 받아야 함, .some(nil) = 잘못된 요청
    private func parse(_ buf: Data) -> HTTPRequest?? {
        guard let end = buf.range(of: Data("\r\n\r\n".utf8)) else { return buf.count > 65536 ? .some(nil) : nil }
        guard let head = String(data: buf[..<end.lowerBound], encoding: .utf8) else { return .some(nil) }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return .some(nil) }
        var headers: [String: String] = [:]
        for l in lines {
            guard let i = l.firstIndex(of: ":") else { continue }
            headers[l[..<i].lowercased().trimmingCharacters(in: .whitespaces)] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        guard length >= 0 && length <= LocalServer.maxBody else { return .some(nil) }
        let bodyStart = end.upperBound
        guard buf.count - bodyStart >= length else { return nil }
        let body = buf[bodyStart..<(bodyStart + length)]
        let target = String(first[1])
        let comps = URLComponents(string: target)
        var q: [String: String] = [:]
        for item in comps?.queryItems ?? [] { q[item.name] = item.value ?? "" }
        return .some(HTTPRequest(method: String(first[0]), path: comps?.path ?? target, query: q, headers: headers, body: Data(body)))
    }

    private func guarded(_ r: HTTPRequest) -> HTTPResponse {
        // 다른 사이트(DNS rebinding·CSRF)에서 오는 요청을 막습니다.
        let allowedHosts = ["127.0.0.1:\(port)", "localhost:\(port)"]
        guard let host = r.headers["host"], allowedHosts.contains(host) else { return .error("허용하지 않은 주소입니다.", status: 403) }
        if let origin = r.headers["origin"], !allowedHosts.map({ "http://" + $0 }).contains(origin) {
            return .error("허용하지 않은 곳에서 온 요청입니다.", status: 403)
        }
        let needsToken = r.path.hasPrefix("/api/") || r.path == "/thumb"
        if needsToken {
            let given = r.headers["x-ntb-token"] ?? r.query["t"] ?? ""
            guard given.count == token.count, given == token else { return .error("열쇠가 맞지 않습니다.", status: 401) }
            if r.path.hasPrefix("/api/") && r.method != "POST" { return .error("POST만 받습니다.", status: 405) }
        }
        return handler(r)
    }

    private func send(_ c: NWConnection, _ res: HTTPResponse) {
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 409: "Conflict", 413: "Payload Too Large", 500: "Internal Server Error"][res.status] ?? "OK"
        var head = "HTTP/1.1 \(res.status) \(reason)\r\nContent-Type: \(res.type)\r\nContent-Length: \(res.body.count)\r\nConnection: close\r\n"
        head += "Cache-Control: \(res.cache ?? "no-store")\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n"
        if res.type.hasPrefix("text/html") {
            head += "Content-Security-Policy: default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; font-src 'self'; connect-src 'self'; frame-ancestors 'none'\r\n"
        }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(res.body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }
}
