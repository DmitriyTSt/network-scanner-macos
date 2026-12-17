import ScannerCore

/// Сборщик DNS-пакетов для тестов: как `Buf` в `test_enrich.cpp`. Копия из ScannerCoreTests.
struct DnsBytes {
    var bytes: [UInt8] = []

    var count: Int { bytes.count }

    mutating func u8(_ value: UInt8) { bytes.append(value) }

    mutating func u16(_ value: UInt16) {
        u8(UInt8(value >> 8))
        u8(UInt8(value & 0xFF))
    }

    mutating func u32(_ value: UInt32) {
        u16(UInt16(value >> 16))
        u16(UInt16(value & 0xFFFF))
    }

    mutating func label(_ text: String) {
        let utf8 = Array(text.utf8)
        u8(UInt8(utf8.count))
        bytes += utf8
    }

    /// Имя без сжатия: «a.b.local» по точкам.
    mutating func name(_ text: String) {
        for label in text.split(separator: ".") { self.label(String(label)) }
        u8(0)
    }

    mutating func pointer(_ offset: Int) { u16(0xC000 | UInt16(offset)) }

    /// Заголовок ответа без вопросов.
    mutating func header(id: UInt16 = 0, flags: UInt16 = 0x8400, answers: UInt16, additional: UInt16 = 0) {
        u16(id)
        u16(flags)
        u16(0)
        u16(answers)
        u16(0)
        u16(additional)
    }

    /// Тип, класс, TTL; возвращает позицию длины данных.
    mutating func record(_ type: UInt16) -> Int {
        u16(type)
        u16(0x8001)
        u32(120)
        let at = count
        u16(0)
        return at
    }

    mutating func fixLength(_ at: Int) {
        let length = UInt16(count - at - 2)
        bytes[at] = UInt8(length >> 8)
        bytes[at + 1] = UInt8(length & 0xFF)
    }

    // Записи без сжатия.

    mutating func a(_ name: String, _ address: IPv4Address) {
        self.name(name)
        let at = record(1)
        u32(address.rawValue)
        fixLength(at)
    }

    mutating func ptr(_ name: String, _ target: [String]) {
        self.name(name)
        let at = record(12)
        for label in target { self.label(label) }
        u8(0)
        fixLength(at)
    }

    mutating func srv(_ instance: [String], port: UInt16, target: String) {
        for label in instance { self.label(label) }
        u8(0)
        let at = record(33)
        u16(0)
        u16(0)
        u16(port)
        name(target)
        fixLength(at)
    }

    mutating func txt(_ instance: [String], _ strings: [String]) {
        for label in instance { self.label(label) }
        u8(0)
        let at = record(16)
        for string in strings { label(string) }
        fixLength(at)
    }
}
