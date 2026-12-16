/// ICMP echo: сборка запроса и разбор ответа.
enum IcmpPacket {
    static func echoRequest(identifier: UInt16, sequence: UInt16) -> [UInt8] {
        var packet: [UInt8] = [8, 0, 0, 0]
        packet += [UInt8(identifier >> 8), UInt8(identifier & 0xFF), UInt8(sequence >> 8), UInt8(sequence & 0xFF)]
        packet += (0..<16).map { UInt8(ascii: "a") + $0 }
        let sum = checksum(packet)
        packet[2] = UInt8(sum >> 8)
        packet[3] = UInt8(sum & 0xFF)
        return packet
    }

    /// Номер запроса, если это ответ именно нам. Сокет получает и чужие ответы, например на запущенный рядом `ping`.
    /// - Parameter packet: пакет вместе с IP-заголовком, как его отдаёт система.
    static func echoReplySequence(in packet: some RandomAccessCollection<UInt8>, identifier: UInt16) -> UInt16? {
        let bytes = Array(packet)
        guard let first = bytes.first, first >> 4 == 4 else { return nil }
        let header = Int(first & 0x0F) * 4
        guard header >= 20, bytes.count >= header + 8, bytes[header] == 0, bytes[header + 1] == 0 else { return nil }
        guard UInt16(bytes[header + 4]) << 8 | UInt16(bytes[header + 5]) == identifier else { return nil }
        return UInt16(bytes[header + 6]) << 8 | UInt16(bytes[header + 7])
    }

    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        for index in stride(from: 0, to: bytes.count, by: 2) {
            sum += UInt32(bytes[index]) << 8 | (index + 1 < bytes.count ? UInt32(bytes[index + 1]) : 0)
        }
        while sum >> 16 != 0 { sum = sum & 0xFFFF + sum >> 16 }
        return ~UInt16(sum)
    }
}
