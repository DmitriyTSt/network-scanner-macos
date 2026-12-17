/// SSDP (UPnP Device Architecture 1.1): запрос M-SEARCH и разбор заголовков ответа или анонса NOTIFY.
/// Тело и прочие заголовки не нужны. Перенос `nodemcu/lib/netcore/src/ssdp.cpp`.
public enum Ssdp {
    public static let group = IPv4Address(rawValue: 0xEFFF_FFFA) // 239.255.255.250
    public static let port: UInt16 = 1900

    public static func mSearch(st: String, mx: Int) -> [UInt8] {
        Array("""
        M-SEARCH * HTTP/1.1\r
        HOST: 239.255.255.250:1900\r
        MAN: "ssdp:discover"\r
        MX: \(mx)\r
        ST: \(st)\r
        \r

        """.utf8)
    }

    public struct Response: Hashable, Sendable {
        public var location = ""
        public var server = ""
        /// ST ответа или NT анонса.
        public var st = ""
        public var isNotify = false

        /// Ёмкость полей в прошивке, с завершающим нулём: длинные значения обрезаются так же.
        static let locationCapacity = 128
        static let serverCapacity = 64
        static let stCapacity = 64

        /// `nil`, если это не ответ 200 OK и не NOTIFY или в нём нет LOCATION.
        public init?(_ bytes: [UInt8]) {
            var first = true
            for line in Self.lines(bytes) {
                if first {
                    first = false
                    let line = Array(line)
                    if line.count >= 12, line.starts(with: Array("HTTP/1.".utf8)), Array(line[8..<12]) == Array(" 200".utf8) {
                        // Ответ на M-SEARCH.
                    } else if line.starts(with: Array("NOTIFY".utf8)) {
                        isNotify = true
                    } else {
                        return nil
                    }
                } else if line.isEmpty {
                    break // конец заголовков
                } else if let value = Self.header(line, "LOCATION", capacity: Self.locationCapacity) {
                    location = value
                } else if let value = Self.header(line, "SERVER", capacity: Self.serverCapacity) {
                    server = value
                } else if let value = Self.header(line, "ST", capacity: Self.stCapacity) {
                    st = value
                } else if let value = Self.header(line, "NT", capacity: Self.stCapacity) {
                    st = value
                }
            }
            if location.isEmpty { return nil }
        }

        /// Строки без `\r\n` и `\n`.
        private static func lines(_ bytes: [UInt8]) -> [ArraySlice<UInt8>] {
            var result: [ArraySlice<UInt8>] = []
            var start = 0
            while start < bytes.count {
                var end = start
                while end < bytes.count, bytes[end] != UInt8(ascii: "\n") { end += 1 }
                var line = bytes[start..<end]
                if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
                result.append(line)
                start = end + 1
            }
            return result
        }

        /// Значение заголовка `name` (заглавными, без двоеточия) или `nil`.
        private static func header(_ line: ArraySlice<UInt8>, _ name: String, capacity: Int) -> String? {
            let name = Array(name.utf8)
            guard line.count > name.count, line[line.startIndex + name.count] == UInt8(ascii: ":") else { return nil }
            for (offset, expected) in name.enumerated() {
                var byte = line[line.startIndex + offset]
                if (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) { byte -= 32 }
                guard byte == expected else { return nil }
            }
            let value = FirmwareText.copy(line.dropFirst(name.count + 1), capacity: capacity)
            return value.trimmingSpacesAndTabs()
        }
    }
}

/// Работа с текстом как в `nodemcu/lib/netcore/src/text.cpp`: тогда значения совпадают с Android.
enum FirmwareText {
    /// `copyText`: управляющие символы — пробелы; не больше `capacity - 1` байт, без обрезанного символа UTF-8.
    static func copy(_ bytes: some Collection<UInt8>, capacity: Int) -> String {
        String(decoding: copyBytes(bytes, capacity: capacity), as: UTF8.self)
    }

    /// `copyText` без перевода в строку: неверный UTF-8 остаётся для `sanitizeUTF8`.
    static func copyBytes(_ bytes: some Collection<UInt8>, capacity: Int) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(min(bytes.count, capacity))
        var truncated = false
        for byte in bytes {
            if result.count + 1 >= capacity {
                truncated = true
                break
            }
            result.append(byte < 0x20 || byte == 0x7F ? 0x20 : byte)
        }
        if truncated { dropIncompleteUTF8(&result) }
        return result
    }

    /// `utf8DropIncomplete`: обрезанный в конце символ UTF-8 убирается.
    static func dropIncompleteUTF8(_ bytes: inout [UInt8]) {
        var cut = bytes.count
        while cut > 0, bytes[cut - 1] & 0xC0 == 0x80 { cut -= 1 }
        if cut == 0 {
            bytes.removeAll() // одни байты продолжения
            return
        }
        let lead = bytes[cut - 1]
        if lead < 0xC0 {
            bytes.removeSubrange(cut...) // продолжения без ведущего байта
            return
        }
        let need = lead & 0xE0 == 0xC0 ? 2 : lead & 0xF0 == 0xE0 ? 3 : 4
        if bytes.count - (cut - 1) < need { bytes.removeSubrange((cut - 1)...) }
    }
}

extension String {
    /// `trimSpaces`: только пробелы и табуляции по краям.
    func trimmingSpacesAndTabs() -> String {
        var scalars = Substring(self)
        while let first = scalars.first, first == " " || first == "\t" { scalars.removeFirst() }
        while let last = scalars.last, last == " " || last == "\t" { scalars.removeLast() }
        return String(scalars)
    }
}
