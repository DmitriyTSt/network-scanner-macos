import Darwin
import ScannerCore
import Testing
@testable import ScannerNet

/// Байты повторяют ответ macOS 26, адреса выдуманы.
struct ArpTableTests {
    /// `rt_msghdr` (92 байта) + `sockaddr_in` (16) + `sockaddr_dl` (20).
    private func message(_ ip: [UInt8], mac: [UInt8]?, index: UInt8 = 14, expire: UInt32) -> [UInt8] {
        var header = [UInt8](repeating: 0, count: 92)
        header[0] = 128
        header[2] = 5 // RTM_VERSION
        header[3] = 4 // RTM_GET
        header[4] = index
        header[8...11] = [0x05, 0x04, 0x02, 0x01]
        header[12] = 0x03 // RTA_DST | RTA_GATEWAY
        for byte in 0..<4 { header[48 + byte] = UInt8(truncatingIfNeeded: expire >> UInt32(8 * byte)) }
        let destination: [UInt8] = [16, 2, 0, 0] + ip + [UInt8](repeating: 0, count: 8)
        let link: [UInt8] = [20, 18, index, 0, 6, 0, mac == nil ? 0 : 6, 0] + (mac ?? [0, 0, 0, 0, 0, 0]) + [UInt8](repeating: 0, count: 6)
        return header + destination + link
    }

    private let mac: [UInt8] = [0x00, 0x11, 0x22, 0x33, 0x44, 0x55]

    @Test func layoutMatchesSystem() {
        #expect(MemoryLayout<rt_msghdr>.size == 92)
        #expect(MemoryLayout<rt_msghdr>.offset(of: \.rtm_rmx.rmx_expire) == 48)
    }

    @Test func parsesEntries() {
        let bytes = message([192, 168, 1, 1], mac: mac, expire: 1_700_001_200)
            + message([192, 168, 1, 2], mac: nil, expire: 1_700_000_000)
            + message([192, 168, 1, 3], mac: mac, expire: 0)
            + message([10, 0, 0, 1], mac: mac, index: 7, expire: 1_700_001_200)
        let entries = ArpTable.parse(bytes, interfaceIndex: 14, maxAge: 1200)
        #expect(entries == [
            ArpEntry(address: IPv4Address("192.168.1.1")!, mac: MacAddress(bytes: mac), confirmedAt: 1_700_000_000),
            ArpEntry(address: IPv4Address("192.168.1.2")!, mac: nil, confirmedAt: 1_699_998_800),
            ArpEntry(address: IPv4Address("192.168.1.3")!, mac: MacAddress(bytes: mac), confirmedAt: nil),
        ])
    }

    @Test func survivesTruncatedInput() {
        let bytes = message([192, 168, 1, 1], mac: mac, expire: 1_700_001_200)
            + message([192, 168, 1, 2], mac: mac, expire: 1_700_001_200)
        for length in 0..<bytes.count {
            #expect(ArpTable.parse(bytes[..<length], interfaceIndex: 14, maxAge: 1200).count == length / 128)
        }
        var broken = bytes
        broken[92 + 16 + 5] = 200 // длина имени выходит за пределы сообщения
        #expect(ArpTable.parse(broken, interfaceIndex: 14, maxAge: 1200).first?.mac == nil)
        broken[0] = 0
        #expect(ArpTable.parse(broken, interfaceIndex: 14, maxAge: 1200).isEmpty)
    }
}

struct IcmpPacketTests {
    private let ipHeader: [UInt8] = [0x45] + [UInt8](repeating: 0, count: 19)

    private func reply(identifier: UInt16 = 0x4E53, sequence: UInt16 = 258) -> [UInt8] {
        var packet = IcmpPacket.echoRequest(identifier: identifier, sequence: sequence)
        packet[0] = 0
        return ipHeader + packet
    }

    @Test func requestHasValidChecksum() {
        let packet = IcmpPacket.echoRequest(identifier: 0x4E53, sequence: 1)
        #expect(packet.count == 24 && packet[0] == 8)
        #expect(IcmpPacket.checksum(packet) == 0)
    }

    @Test func acceptsOnlyOwnReplies() {
        #expect(IcmpPacket.echoReplySequence(in: reply(), identifier: 0x4E53) == 258)
        #expect(IcmpPacket.echoReplySequence(in: reply(identifier: 1), identifier: 0x4E53) == nil)
        let request = ipHeader + IcmpPacket.echoRequest(identifier: 0x4E53, sequence: 1)
        #expect(IcmpPacket.echoReplySequence(in: request, identifier: 0x4E53) == nil)
    }

    @Test func rejectsShortPackets() {
        let packet = reply()
        for length in 0..<28 {
            #expect(IcmpPacket.echoReplySequence(in: packet[..<length], identifier: 0x4E53) == nil)
        }
        var longHeader = packet
        longHeader[0] = 0x4F
        #expect(IcmpPacket.echoReplySequence(in: longHeader, identifier: 0x4E53) == nil)
    }
}
