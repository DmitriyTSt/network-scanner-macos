/// Имя DNS по меткам. Имя экземпляра сервиса — одна метка, и точки могут быть внутри неё.
public struct DnsName: Hashable, Sendable {
    public let labels: [String]

    public init(labels: [String]) {
        self.labels = labels
    }

    /// «_http._tcp.local»
    public init(_ text: String) {
        labels = text.split(separator: ".").map(String.init)
    }

    /// «50.1.168.192.in-addr.arpa» для 192.168.1.50.
    public static func reverse(of address: IPv4Address) -> DnsName {
        let octets = address.description.split(separator: ".").reversed().map(String.init)
        return DnsName(labels: octets + ["in-addr", "arpa"])
    }

    /// Адрес, если это обратное имя.
    public var reversedAddress: IPv4Address? {
        guard labels.count == 6, labels[4].lowercased() == "in-addr", labels[5].lowercased() == "arpa" else { return nil }
        return IPv4Address(labels[..<4].reversed().joined(separator: "."))
    }

    public var text: String { labels.joined(separator: ".") }

    /// Имена DNS не зависят от регистра.
    public var key: [String] { labels.map { $0.lowercased() } }
}

/// Сообщение DNS или mDNS (RFC 1035, RFC 6762, RFC 6763). Перенос `lib/netcore/src/dns_msg.cpp`.
public struct DnsMessage: Hashable, Sendable {
    public struct Record: Hashable, Sendable {
        public let name: DnsName
        public let data: Data

        public enum Data: Hashable, Sendable {
            case address(IPv4Address)
            case pointer(DnsName)
            case service(port: UInt16, target: DnsName)
            /// Строки TXT, обычно «ключ=значение».
            case text([[UInt8]])
            /// Запись другого типа или с неразборчивым содержимым.
            case other
        }
    }

    public let id: UInt16
    public let isResponse: Bool
    /// 0 — без ошибки, 3 — имени нет.
    public let responseCode: UInt8
    /// Ответы, авторитетные и дополнительные записи подряд.
    public let records: [Record]

    /// `nil`, если не разбираются заголовок или вопросы. На испорченной записи разбор останавливается,
    /// предыдущие записи остаются.
    public init?(_ bytes: [UInt8]) {
        var reader = DnsReader(bytes: bytes)
        guard let id = reader.uint16(), let flags = reader.uint16(),
              let questions = reader.uint16(), let answers = reader.uint16(),
              let authorities = reader.uint16(), let additional = reader.uint16()
        else { return nil }
        for _ in 0..<questions {
            guard reader.name() != nil, reader.skip(4) else { return nil }
        }
        self.id = id
        isResponse = flags & 0x8000 != 0
        responseCode = UInt8(flags & 0x000F)

        var records: [Record] = []
        for _ in 0..<(Int(answers) + Int(authorities) + Int(additional)) {
            guard let record = reader.record() else { break }
            records.append(record)
        }
        self.records = records
    }
}

public enum DnsQuery {
    public static let maximumLabelLength = 63
    public static let maximumNameLength = 255

    /// Запрос PTR-записей.
    /// - Parameters:
    ///   - asksUnicast: бит QU из mDNS — просьба ответить на адрес отправителя.
    /// - Returns: `nil`, если какое-то имя нельзя записать.
    public static func pointers(
        _ names: [DnsName], id: UInt16 = 0, isRecursive: Bool = false, asksUnicast: Bool = false
    ) -> [UInt8]? {
        var bytes: [UInt8] = []
        func append(_ value: UInt16) { bytes += [UInt8(value >> 8), UInt8(value & 0xFF)] }

        append(id)
        append(isRecursive ? 0x0100 : 0)
        append(UInt16(names.count))
        for _ in 0..<3 { append(0) }
        for name in names {
            let start = bytes.count
            for label in name.labels {
                let label = Array(label.utf8)
                guard (1...maximumLabelLength).contains(label.count) else { return nil }
                bytes.append(UInt8(label.count))
                bytes += label
            }
            bytes.append(0)
            guard bytes.count - start <= maximumNameLength else { return nil }
            append(DnsRecordType.pointer)
            append(asksUnicast ? 0x8001 : 0x0001)
        }
        return bytes
    }
}

enum DnsRecordType {
    static let address: UInt16 = 1
    static let pointer: UInt16 = 12
    static let text: UInt16 = 16
    static let service: UInt16 = 33
}

/// Чтение по порядку. Любой выход за границы — `nil`.
private struct DnsReader {
    private static let maximumJumps = 16

    let bytes: [UInt8]
    private var position = 0

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func uint16() -> UInt16? {
        guard position + 2 <= bytes.count else { return nil }
        defer { position += 2 }
        return UInt16(bytes[position]) << 8 | UInt16(bytes[position + 1])
    }

    mutating func skip(_ count: Int) -> Bool {
        guard position + count <= bytes.count else { return false }
        position += count
        return true
    }

    mutating func name() -> DnsName? {
        var labels: [String] = []
        var length = 1
        var jumps = 0
        var cursor = position
        // Где продолжать чтение после имени: сразу за первым указателем.
        var end: Int?
        while true {
            guard cursor < bytes.count else { return nil }
            let count = Int(bytes[cursor])
            switch count & 0xC0 {
            case 0xC0:
                guard cursor + 1 < bytes.count else { return nil }
                let target = (count & 0x3F) << 8 | Int(bytes[cursor + 1])
                end = end ?? cursor + 2
                jumps += 1
                // Только назад: так не бывает циклов.
                guard target < cursor, jumps <= Self.maximumJumps else { return nil }
                cursor = target
            case 0 where count == 0:
                position = end ?? cursor + 1
                return DnsName(labels: labels)
            case 0:
                length += count + 1
                guard cursor + 1 + count <= bytes.count, length <= DnsQuery.maximumNameLength else { return nil }
                labels.append(String(networkText: bytes[(cursor + 1)..<(cursor + 1 + count)]))
                cursor += 1 + count
            default:
                return nil
            }
        }
    }

    mutating func record() -> DnsMessage.Record? {
        // Класс и срок жизни не нужны: наблюдение относится к моменту ответа.
        guard let name = name(), let type = uint16(), skip(6), let length = uint16() else { return nil }
        let start = position
        guard skip(Int(length)) else { return nil }
        let next = position
        defer { position = next }
        position = start
        return DnsMessage.Record(name: name, data: data(type: type, end: next))
    }

    private mutating func data(type: UInt16, end: Int) -> DnsMessage.Record.Data {
        switch type {
        case DnsRecordType.address where end - position == 4:
            return .address(IPv4Address(rawValue: bytes[position..<end].reduce(0) { $0 << 8 | UInt32($1) }))
        case DnsRecordType.pointer:
            return name().map { .pointer($0) } ?? .other
        case DnsRecordType.service where end - position >= 7:
            guard skip(4), let port = uint16(), let target = name() else { return .other }
            return .service(port: port, target: target)
        case DnsRecordType.text:
            return .text(strings(to: end))
        default:
            return .other
        }
    }

    private mutating func strings(to end: Int) -> [[UInt8]] {
        var strings: [[UInt8]] = []
        while position < end {
            let next = position + 1 + Int(bytes[position])
            guard next <= end else { break }
            if next > position + 1 { strings.append(Array(bytes[(position + 1)..<next])) }
            position = next
        }
        return strings
    }
}

extension String {
    /// Текст из сетевого пакета: управляющие символы становятся пробелами, неверный UTF-8 — знаком замены.
    init(networkText bytes: some Collection<UInt8>) {
        self.init(decoding: bytes.map { $0 < 0x20 || $0 == 0x7F ? 0x20 : $0 }, as: UTF8.self)
    }
}
