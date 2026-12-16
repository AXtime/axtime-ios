// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Where an AXti.me RM server is: what a volunteer types, scans or picks, made into a base URL.
struct ServerAddress: Hashable, Sendable, Codable {
    /// RM's default port.
    static let defaultPort = 5181

    var scheme: String
    var host: String
    var port: Int
    /// The event a scanned QR code pointed at (`/c/<club>/events/<id>`), if any.
    var eventId: Int?
    /// The club a pasted link pointed at (`/c/<club>`), if any.
    var clubShortName: String? = nil

    /// The same server without the club or event a link pointed at.
    var serverOnly: ServerAddress {
        ServerAddress(scheme: scheme, host: host, port: port)
    }

    /// `http://host:port`, without a trailing slash. IPv6 hosts get their brackets back.
    var baseURL: URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = host.contains(":") ? "[\(host)]" : host
        c.port = port
        // URLComponents always builds a URL from a scheme and a host.
        return c.url!
    }

    /// What to show people: `192.168.1.20` or `192.168.1.20:5200`.
    var display: String {
        let h = host.contains(":") ? "[\(host)]" : host
        let p = (port == Self.defaultPort && scheme == "http") ? "" : ":\(port)"
        return scheme == "https" ? "https://\(h)\(p)" : "\(h)\(p)"
    }

    enum ParseError: Error, Equatable, LocalizedError {
        case empty
        case badScheme(String)
        case badHost
        case badPort

        var errorDescription: String? {
            switch self {
            case .empty: "Enter the server’s address."
            case .badScheme(let s): "\(s):// addresses aren’t supported. Use http or https."
            case .badHost: "That doesn’t look like an address. Try something like 192.168.1.20."
            case .badPort: "The port must be a number from 1 to 65535."
            }
        }
    }

    /// Reads an address as a volunteer might type it: `192.168.1.20`, `axtime.local:5181`,
    /// `[fe80::1]:5181`, or a full URL such as the one in RM's event QR code.
    static func parse(_ input: String) throws(ParseError) -> ServerAddress {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw .empty }

        // A bare host gets a scheme so URLComponents can read it.
        if let range = text.range(of: "://") {
            let scheme = text[..<range.lowerBound].lowercased()
            guard scheme == "http" || scheme == "https" else { throw .badScheme(scheme) }
        } else {
            text = "http://" + text
        }

        guard let comps = URLComponents(string: text), let rawHost = comps.host, !rawHost.isEmpty
        else {
            // URLComponents refuses a bad port too (":99999" or ":abc"); say which it was.
            throw hasBadPort(text) ? .badPort : .badHost
        }
        let scheme = (comps.scheme ?? "http").lowercased()
        // Host names ignore case; lower-casing keeps one entry per server in Recent.
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        guard isValidHost(host) else { throw .badHost }

        let port: Int
        if let p = comps.port {
            guard (1...65535).contains(p) else { throw .badPort }
            port = p
        } else {
            port = scheme == "https" && input.contains("://") ? 443 : defaultPort
        }

        return ServerAddress(scheme: scheme, host: host, port: port, eventId: eventId(in: comps.path),
            clubShortName: clubShortName(in: comps.path))
    }

    /// `/c/demo/events/8` or `/c/demo/events/8/anything` → 8.
    static func eventId(in path: String) -> Int? {
        let parts = path.split(separator: "/")
        guard let i = parts.firstIndex(of: "events"), i + 1 < parts.count else { return nil }
        return Int(parts[i + 1])
    }

    /// `/c/demo`, `/c/demo/events/8` or `/c/demo/standings` → `demo`.
    static func clubShortName(in path: String) -> String? {
        let parts = path.split(separator: "/")
        guard parts.first == "c", parts.count > 1 else { return nil }
        return String(parts[1])
    }

    private static func isValidHost(_ host: String) -> Bool {
        if host.contains(":") {
            // IPv6: hex digits, colons, dots (embedded IPv4) and a zone id.
            return host.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." || $0 == "%" }
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-."))
        guard host.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        return !host.hasPrefix(".") && !host.hasPrefix("-") && !host.contains("..")
    }

    private static func hasBadPort(_ text: String) -> Bool {
        let afterScheme = text.components(separatedBy: "://").last ?? text
        let hostPort = afterScheme.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        guard let colon = hostPort.lastIndex(of: ":"), !hostPort.hasSuffix("]") else { return false }
        let port = hostPort[hostPort.index(after: colon)...]
        return Int(port).map { !(1...65535).contains($0) } ?? true
    }
}
