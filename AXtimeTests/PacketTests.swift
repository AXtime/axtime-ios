// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

struct EnginePacketTests {
    @Test func decodesOpen() {
        let frame = #"0{"sid":"abc","upgrades":[],"pingInterval":25000,"pingTimeout":20000,"maxPayload":1000000}"#
        #expect(EnginePacket.decode(frame) == .open(EngineOpen(sid: "abc", pingInterval: 25000, pingTimeout: 20000)))
    }

    @Test func decodesControlPackets() {
        #expect(EnginePacket.decode("1") == .close)
        #expect(EnginePacket.decode("2") == .ping(""))
        #expect(EnginePacket.decode("3probe") == .pong("probe"))
        #expect(EnginePacket.decode("40") == .message("0"))
        #expect(EnginePacket.decode("6") == .noop)
    }

    @Test func refusesGarbage() {
        #expect(EnginePacket.decode("") == nil)
        #expect(EnginePacket.decode("x") == nil)
        #expect(EnginePacket.decode("9") == nil)
        #expect(EnginePacket.decode("0{not json") == nil)
    }

    @Test func encodesPong() {
        #expect(EnginePacket.pong("").encoded == "3")
        #expect(EnginePacket.message("0").encoded == "40")
    }
}

struct SocketPacketTests {
    @Test func decodesConnect() {
        #expect(SocketPacket.decode(#"0{"sid":"xyz"}"#) == .connect(namespace: "/", data: .object(["sid": .string("xyz")])))
        #expect(SocketPacket.decode("0") == .connect(namespace: "/", data: nil))
        #expect(SocketPacket.decode("0/admin,") == .connect(namespace: "/admin", data: nil))
    }

    @Test func decodesEvent() {
        let packet = SocketPacket.decode(#"2["runs:upsert",{"eventId":8,"seq":12,"items":[]}]"#)
        #expect(packet == .event(
            namespace: "/", name: "runs:upsert",
            args: [.object(["eventId": .number(8), "seq": .number(12), "items": .array([])])],
            ackId: nil))
    }

    @Test func decodesEventWithNamespaceAndAck() {
        let packet = SocketPacket.decode(#"2/admin,7["hello"]"#)
        #expect(packet == .event(namespace: "/admin", name: "hello", args: [], ackId: 7))
    }

    @Test func decodesAck() {
        let packet = SocketPacket.decode(#"312[{"ok":true,"seq":40,"upToDate":false}]"#)
        #expect(packet == .ack(
            namespace: "/",
            args: [.object(["ok": .bool(true), "seq": .number(40), "upToDate": .bool(false)])],
            ackId: 12))
    }

    @Test func decodesConnectError() {
        #expect(SocketPacket.decode(#"4{"message":"Not authorized"}"#)
            == .connectError(namespace: "/", data: .object(["message": .string("Not authorized")])))
    }

    @Test func refusesMalformed() {
        #expect(SocketPacket.decode("") == nil)
        #expect(SocketPacket.decode("2") == nil)            // an event needs a name
        #expect(SocketPacket.decode("2[42]") == nil)        // the name must be a string
        #expect(SocketPacket.decode("3[1]") == nil)         // an ack needs an id
        #expect(SocketPacket.decode("2[\"x\"") == nil)      // cut-off JSON
        #expect(SocketPacket.decode("51-[\"x\"]") == nil)   // binary events aren't supported
    }

    @Test func encodesJoinRequest() {
        let packet = SocketPacket.event(
            namespace: "/", name: "stream:join",
            args: [.object(["eventId": .number(8), "stream": .string("runs"), "seq": .number(1796962958054)])],
            ackId: 3)
        #expect(packet.encoded == #"23["stream:join",{"eventId":8,"seq":1796962958054,"stream":"runs"}]"#)
        #expect(EnginePacket.message(packet.encoded).encoded.hasPrefix("423["))
    }

    @Test func encodesConnectAndAck() {
        #expect(SocketPacket.connect(namespace: "/", data: nil).encoded == "0")
        #expect(SocketPacket.ack(namespace: "/", args: [.bool(true)], ackId: 5).encoded == "35[true]")
    }

    @Test func roundTrips() {
        let packets: [SocketPacket] = [
            .connect(namespace: "/", data: .object(["token": .string("t")])),
            .disconnect(namespace: "/"),
            .event(namespace: "/", name: "a", args: [.string("b"), .null, .number(1.5)], ackId: nil),
            .event(namespace: "/x", name: "a", args: [], ackId: 99),
            .ack(namespace: "/", args: [], ackId: 0),
        ]
        for packet in packets {
            #expect(SocketPacket.decode(packet.encoded) == packet)
        }
    }
}
