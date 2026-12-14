import Foundation
import Network
import Security

/// The API key other devices must send to use the model server. Kept in the login Keychain.
enum ApiKeyStore {
    private static let service = "local.commandcenter.api-key"
    private static let account = "model-server"

    static func load() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service, kSecAttrAccount as String: account,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrLabel as String] = "Command Center model server API key"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return "cc-" + bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// The saved key, creating one the first time.
    static func ensure() -> String {
        if let k = load() { return k }
        let k = generate()
        save(k)
        return k
    }
}

/// Listens on the public port and forwards to the model server on a private loopback port.
/// Requests from this Mac pass straight through; requests from other devices need the API key
/// (`Authorization: Bearer <key>` or `x-api-key: <key>`).
final class ApiGateway {
    private let queue = DispatchQueue(label: "local.commandcenter.gateway")
    private var listener: NWListener?
    private let backendPort: UInt16
    private var key: String

    init(backendPort: UInt16, key: String) {
        self.backendPort = backendPort
        self.key = key
    }

    func start(port: UInt16) throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: queue)
        listener = l
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    func setKey(_ k: String) { queue.async { self.key = k } }

    // MARK: Connections

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        readHeader(c, Data())
    }

    private func readHeader(_ c: NWConnection, _ buf: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self else { c.cancel(); return }
            var b = buf
            if let data { b.append(data) }
            if let r = b.range(of: Data("\r\n\r\n".utf8)) {
                self.route(c, b, header: String(decoding: b[..<r.lowerBound], as: UTF8.self))
            } else if done || err != nil || b.count > 65536 {
                c.cancel()
            } else {
                self.readHeader(c, b)
            }
        }
    }

    private func route(_ c: NWConnection, _ initial: Data, header: String) {
        guard Self.isFromThisMac(c.endpoint) || authorized(header) else {
            let body = #"{"error":{"message":"Missing or wrong API key. Send it as 'Authorization: Bearer <key>'.","type":"invalid_api_key"}}"#
            let resp = "HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nWWW-Authenticate: Bearer\r\n"
                + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
            c.send(content: Data(resp.utf8), completion: .contentProcessed { _ in c.cancel() })
            return
        }
        let up = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: backendPort)!, using: .tcp)
        up.stateUpdateHandler = { [weak self] st in
            switch st {
            case .ready:
                up.send(content: initial, completion: .contentProcessed { _ in })
                self?.pipe(c, up)
                self?.pipe(up, c)
            case .failed, .waiting:
                up.cancel(); c.cancel()
            default: break
            }
        }
        up.start(queue: queue)
    }

    private func pipe(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            let finished = done || err != nil
            if let data, !data.isEmpty {
                to.send(content: data, completion: .contentProcessed { e in
                    if finished || e != nil { from.cancel(); to.cancel() } else { self?.pipe(from, to) }
                })
            } else if finished {
                from.cancel(); to.cancel()
            } else {
                self?.pipe(from, to)
            }
        }
    }

    // MARK: Checks

    private func authorized(_ header: String) -> Bool {
        for line in header.split(separator: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "authorization" {
                guard value.lowercased().hasPrefix("bearer ") else { continue }
                value = String(value.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            } else if name != "x-api-key" { continue }
            if Self.constantTimeEqual(value, key) { return true }
        }
        return false
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count, !y.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    /// True for loopback and for any address that belongs to this Mac (e.g. its own LAN IP).
    static func isFromThisMac(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let a) where a.isLoopback: return true
        case .ipv6(let a) where a.isLoopback: return true
        default: break
        }
        var s = "\(host)"
        if let pct = s.firstIndex(of: "%") { s = String(s[..<pct]) }
        if s.hasPrefix("::ffff:") { s = String(s.dropFirst(7)) }
        return ownAddresses().contains(s)
    }

    private static func ownAddresses() -> Set<String> {
        var out: Set<String> = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0 else { return out }
        defer { freeifaddrs(ifaddr) }
        var ptr = ifaddr
        while let p = ptr {
            if let a = p.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET) || a.pointee.sa_family == UInt8(AF_INET6) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    var s = String(cString: host)
                    if let pct = s.firstIndex(of: "%") { s = String(s[..<pct]) }
                    out.insert(s)
                }
            }
            ptr = p.pointee.ifa_next
        }
        return out
    }
}
