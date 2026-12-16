import Darwin
import ScannerCore

/// ARP-таблица системы: `sysctl` с `NET_RT_FLAGS`, работает в песочнице без прав.
enum ArpTable {
    struct ReadError: Error {}

    static func read(interfaceIndex: UInt32) throws -> [ArpEntry] {
        var mib = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO]
        // Таблица может вырасти между запросом размера и чтением.
        for _ in 0..<4 {
            var size = 0
            guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0 else { throw ReadError() }
            guard size > 0 else { return [] }
            var buffer = [UInt8](repeating: 0, count: size + size / 4 + 1024)
            size = buffer.count
            if sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0 {
                return parse(buffer[..<size], interfaceIndex: interfaceIndex, maxAge: maxAge)
            }
            guard errno == ENOMEM else { throw ReadError() }
        }
        throw ReadError()
    }

    /// Сколько система хранит запись после подтверждения.
    static var maxAge: Int { setting("net.link.ether.inet.max_age") ?? 1200 }

    /// В пределах полутора этих сроков система не отправляет новый ARP-запрос.
    static var reachableTime: Int { setting("net.link.ether.inet.arp_llreach_base") ?? 120 }

    private static func setting(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, value > 0 else { return nil }
        return Int(value)
    }

    /// Разбирает ответ `sysctl`: подряд идут `rt_msghdr`, IPv4-адрес и `sockaddr_dl` с MAC.
    static func parse(_ bytes: some Collection<UInt8>, interfaceIndex: UInt32, maxAge: Int) -> [ArpEntry] {
        Array(bytes).withUnsafeBytes { buffer in
            var entries: [ArpEntry] = []
            let headerSize = MemoryLayout<rt_msghdr>.size
            var offset = 0
            while offset + headerSize <= buffer.count {
                let header = buffer.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self)
                let length = Int(header.rtm_msglen)
                guard length >= headerSize, offset + length <= buffer.count else { break }
                let message = UnsafeRawBufferPointer(rebasing: buffer[offset..<offset + length])
                offset += length

                guard header.rtm_version == UInt8(RTM_VERSION), UInt32(header.rtm_index) == interfaceIndex,
                      header.rtm_addrs & (RTA_DST | RTA_GATEWAY) == RTA_DST | RTA_GATEWAY,
                      let address = ipv4(in: message, at: headerSize)
                else { continue }
                // Адреса выровнены по 4 байта.
                let linkOffset = headerSize + (Int(message[headerSize]) + 3) & ~3
                let expire = Int(header.rtm_rmx.rmx_expire)
                entries.append(ArpEntry(
                    address: address,
                    mac: mac(in: message, at: linkOffset),
                    confirmedAt: expire == 0 ? nil : expire - maxAge
                ))
            }
            return entries
        }
    }

    private static func ipv4(in message: UnsafeRawBufferPointer, at offset: Int) -> IPv4Address? {
        // sockaddr_in: длина, семейство, порт (2 байта), адрес (4 байта).
        guard offset + 8 <= message.count, message[offset] >= 8, message[offset + 1] == UInt8(AF_INET) else { return nil }
        return IPv4Address(rawValue: UInt32(bigEndian: message.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)))
    }

    private static func mac(in message: UnsafeRawBufferPointer, at offset: Int) -> MacAddress? {
        // sockaddr_dl: длины имени и адреса — байты 5 и 6, данные с байта 8.
        guard offset + 8 <= message.count, message[offset + 1] == UInt8(AF_LINK) else { return nil }
        let start = offset + 8 + Int(message[offset + 5])
        let length = Int(message[offset + 6])
        guard length == 6, start + length <= message.count else { return nil }
        return MacAddress(bytes: message[start..<start + length])
    }
}
