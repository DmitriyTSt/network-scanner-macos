/// NetBIOS Name Service: запрос состояния узла (NBSTAT, RFC 1002 4.2.17–4.2.18) на UDP 137.
/// Перенос `lib/netcore/src/nbstat.cpp`.
public enum NetbiosStatus {
    public static let port: UInt16 = 137

    public static func query(id: UInt16) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 50)
        bytes[0] = UInt8(id >> 8)
        bytes[1] = UInt8(id & 0xFF)
        bytes[5] = 1 // один вопрос
        bytes[12] = 32
        // Имя «*» и 15 нулевых байт: каждый полубайт + «A».
        bytes[13] = UInt8(ascii: "C")
        bytes[14] = UInt8(ascii: "K")
        for index in 15..<45 { bytes[index] = UInt8(ascii: "A") }
        bytes[47] = 0x21 // NBSTAT
        bytes[49] = 0x01 // IN
        return bytes
    }

    public static func id(of bytes: [UInt8]) -> UInt16? {
        bytes.count >= 2 ? UInt16(bytes[0]) << 8 | UInt16(bytes[1]) : nil
    }

    /// Имя компьютера (уникальное, суффикс 0x00) и рабочая группа (групповое, суффикс 0x00).
    /// `nil`, если это не ответ или в нём нет ни того, ни другого.
    public static func parse(_ bytes: [UInt8]) -> (name: String?, workgroup: String?)? {
        func uint16(_ at: Int) -> Int { Int(bytes[at]) << 8 | Int(bytes[at + 1]) }
        guard bytes.count >= 12, uint16(2) & 0x8000 != 0, uint16(6) != 0 else { return nil }
        var position = 12
        // Имя записи: метки или указатель сжатия.
        while true {
            guard position < bytes.count else { return nil }
            let count = Int(bytes[position])
            if count & 0xC0 == 0xC0 {
                position += 2
                break
            }
            if count == 0 {
                position += 1
                break
            }
            position += 1 + count
        }
        guard position + 10 <= bytes.count, uint16(position) == 0x21 else { return nil }
        let length = uint16(position + 8)
        position += 10
        guard length >= 1, position + length <= bytes.count else { return nil }
        let count = Int(bytes[position])
        position += 1

        var name: String?
        var workgroup: String?
        for _ in 0..<count {
            guard position + 18 <= bytes.count else { break }
            let isGroup = uint16(position + 16) & 0x8000 != 0
            if bytes[position + 15] == 0x00 {
                let text = Self.name(bytes[position..<(position + 15)])
                if !isGroup, name?.isEmpty ?? true { name = text }
                if isGroup, workgroup?.isEmpty ?? true { workgroup = text }
            }
            position += 18
        }
        name = name.flatMap { $0.isEmpty ? nil : $0 }
        workgroup = workgroup.flatMap { $0.isEmpty ? nil : $0 }
        return name == nil && workgroup == nil ? nil : (name, workgroup)
    }

    /// 15 байт с пробелами в конце. Не-ASCII (кодовая страница OEM) — «?».
    private static func name(_ bytes: ArraySlice<UInt8>) -> String {
        var bytes = Array(bytes)
        while let last = bytes.last, last == 0x20 || last == 0 { bytes.removeLast() }
        return String(bytes.map { (0x20..<0x7F).contains($0) ? Character(UnicodeScalar($0)) : "?" })
    }
}
