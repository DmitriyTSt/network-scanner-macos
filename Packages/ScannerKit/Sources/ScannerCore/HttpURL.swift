/// «http://a.b.c.d[:port][/path]» — только IPv4-литерал. Перенос `nodemcu/lib/netcore/src/url.cpp`:
/// по имени узла запрос не делается, поэтому адрес можно сверить с тем, кто ответил.
public struct HttpURL: Hashable, Sendable {
    public let address: IPv4Address
    public let port: UInt16
    /// «/» , если пути нет.
    public let path: String

    public init?(_ text: String) {
        let bytes = Array(text.utf8)
        let scheme = Array("http://".utf8)
        guard bytes.count >= scheme.count,
              zip(bytes, scheme).allSatisfy({ ($0 | 0x20) == $1 || $0 == $1 })
        else { return nil }
        var index = scheme.count
        let hostStart = index
        while index < bytes.count, bytes[index] != UInt8(ascii: ":"), bytes[index] != UInt8(ascii: "/") { index += 1 }
        let host = bytes[hostStart..<index]
        guard (1...15).contains(host.count), let address = IPv4Address(String(decoding: host, as: UTF8.self)) else {
            return nil
        }
        var port: UInt32 = 80
        if index < bytes.count, bytes[index] == UInt8(ascii: ":") {
            index += 1
            var value: UInt32 = 0
            var digits = 0
            while index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) {
                value = value * 10 + UInt32(bytes[index] - UInt8(ascii: "0"))
                digits += 1
                if digits > 5 { return nil }
                index += 1
            }
            guard digits > 0, (1...65535).contains(value) else { return nil }
            port = value
        }
        if index == bytes.count {
            path = "/"
        } else if bytes[index] == UInt8(ascii: "/") {
            path = String(decoding: bytes[index...], as: UTF8.self)
        } else {
            return nil
        }
        self.address = address
        self.port = UInt16(port)
    }
}
