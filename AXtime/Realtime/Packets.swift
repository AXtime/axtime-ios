// SPDX-License-Identifier: MPL-2.0
import Foundation

// The two layers of socket.io's wire format, as text frames over a WebSocket:
//
//   Engine.IO v4 (the transport): one digit for the packet type, then its data.
//     0 open {"sid","pingInterval","pingTimeout",…}   1 close   2 ping   3 pong   4 message
//   socket.io v5 protocol (inside an Engine.IO message): one digit for the packet type, then an
//   optional "/namespace,", an optional ack id, then a JSON payload.
//     0 connect   1 disconnect   2 event ["name", args…]   3 ack [args…]   4 connect error
//
// So an event looks like `42["runs:upsert",{…}]` and a request with ack id 7 like
// `427["stream:join",{…}]`, answered by `437[{…}]`. Binary packets (types 5 and 6) aren't used
// by RM and are ignored.

enum EnginePacket: Equatable, Sendable {
    case open(EngineOpen)
    case close
    case ping(String)
    case pong(String)
    case message(String)
    case upgrade
    case noop

    static func decode(_ frame: String) -> EnginePacket? {
        guard let first = frame.first, let type = first.wholeNumberValue else { return nil }
        let data = String(frame.dropFirst())
        switch type {
        case 0:
            guard let open = try? JSONValue.parse(data)?.decode(EngineOpen.self) else { return nil }
            return .open(open)
        case 1: return .close
        case 2: return .ping(data)
        case 3: return .pong(data)
        case 4: return .message(data)
        case 5: return .upgrade
        case 6: return .noop
        default: return nil
        }
    }

    var encoded: String {
        switch self {
        case .open(let o): "0" + ((try? JSONValue.from(o).text) ?? "{}")
        case .close: "1"
        case .ping(let d): "2" + d
        case .pong(let d): "3" + d
        case .message(let d): "4" + d
        case .upgrade: "5"
        case .noop: "6"
        }
    }
}

/// The handshake the server sends first. Times are milliseconds.
struct EngineOpen: Codable, Equatable, Sendable {
    let sid: String
    let pingInterval: Int
    let pingTimeout: Int
}

enum SocketPacket: Equatable, Sendable {
    case connect(namespace: String, data: JSONValue?)
    case disconnect(namespace: String)
    case event(namespace: String, name: String, args: [JSONValue], ackId: Int?)
    case ack(namespace: String, args: [JSONValue], ackId: Int)
    case connectError(namespace: String, data: JSONValue?)

    /// Reads the text inside an Engine.IO message; nil for anything malformed or binary.
    static func decode(_ text: String) -> SocketPacket? {
        var rest = Substring(text)
        guard let type = rest.first?.wholeNumberValue else { return nil }
        rest = rest.dropFirst()

        var namespace = "/"
        if rest.first == "/" {
            let end = rest.firstIndex(of: ",") ?? rest.endIndex
            namespace = String(rest[..<end])
            rest = end == rest.endIndex ? "" : rest[rest.index(after: end)...]
        }

        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        let ackId = digits.isEmpty ? nil : Int(digits)
        rest = rest.dropFirst(digits.count)

        let payload: JSONValue? = rest.isEmpty ? nil : JSONValue.parse(rest)
        if !rest.isEmpty, payload == nil { return nil }

        switch type {
        case 0: return .connect(namespace: namespace, data: payload)
        case 1: return .disconnect(namespace: namespace)
        case 2:
            guard case .array(let items) = payload, case .string(let name)? = items.first else {
                return nil
            }
            return .event(namespace: namespace, name: name, args: Array(items.dropFirst()), ackId: ackId)
        case 3:
            guard let ackId, case .array(let items) = payload else { return nil }
            return .ack(namespace: namespace, args: items, ackId: ackId)
        case 4: return .connectError(namespace: namespace, data: payload)
        default: return nil
        }
    }

    var encoded: String {
        func ns(_ n: String) -> String { n == "/" ? "" : n + "," }
        switch self {
        case .connect(let n, let data):
            return "0" + ns(n) + (data?.text ?? "")
        case .disconnect(let n):
            return "1" + ns(n)
        case .event(let n, let name, let args, let ackId):
            return "2" + ns(n) + (ackId.map(String.init) ?? "") + JSONValue.array([.string(name)] + args).text
        case .ack(let n, let args, let ackId):
            return "3" + ns(n) + String(ackId) + JSONValue.array(args).text
        case .connectError(let n, let data):
            return "4" + ns(n) + (data?.text ?? "")
        }
    }
}
