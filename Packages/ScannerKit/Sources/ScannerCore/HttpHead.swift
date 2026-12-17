/// Потоковый разбор ответа на `GET / HTTP/1.0`: код статуса, заголовки Server и Location, realm из
/// WWW-Authenticate и `<title>` из начала тела. Перенос `nodemcu/lib/netcore/src/http_head.cpp`:
/// строки нормализуются так же (UTF-8, без управляющих символов, не длиннее 64 байт).
public struct HttpHead: Sendable {
    public static let maxField = 64
    /// Сколько тела просматривать в поисках `<title>`.
    public static let maxBodyScan = 6144

    private enum State { case statusLine, headers, body, titleTag, title, done }

    private static let lineCapacity = 192
    private static let rawTitleCapacity = 160
    private static let titleTag = Array("<title".utf8)

    private var state = State.statusLine
    private var line: [UInt8] = []
    private var rawTitle: [UInt8] = []
    private var bodyBytes = 0
    private var match = 0

    public private(set) var status = 0
    public private(set) var server = ""
    public private(set) var location = ""
    public private(set) var realm = ""
    public private(set) var title = ""

    public init() {}

    public var isComplete: Bool { state == .done }
    public var isHttp: Bool { status > 0 }

    public mutating func feed(_ bytes: some Sequence<UInt8>) {
        for byte in bytes {
            if state == .done { return }
            if state == .statusLine || state == .headers {
                putLine(byte)
            } else {
                bodyByte(byte)
            }
        }
    }

    /// Ответ оборвался: дописать то, что успели собрать.
    public mutating func finish() {
        if state == .statusLine || state == .headers {
            if !line.isEmpty { endLine() }
        } else if state == .title {
            endTitle()
        }
        state = .done
    }

    private mutating func putLine(_ byte: UInt8) {
        if byte == UInt8(ascii: "\n") { return endLine() }
        if byte == UInt8(ascii: "\r") { return }
        if line.count + 1 < Self.lineCapacity { line.append(byte) } // длинные строки обрезаются
    }

    private mutating func endLine() {
        let current = line
        line.removeAll(keepingCapacity: true)
        if state == .statusLine {
            // «HTTP/1.1 200 OK»; не HTTP — дальше не читаем.
            guard current.starts(with: Array("HTTP/".utf8)) else {
                state = .done
                return
            }
            let code = current.firstIndex(of: UInt8(ascii: " ")).map { Self.leadingNumber(current[($0 + 1)...]) } ?? 0
            guard (100...999).contains(code) else {
                state = .done
                return
            }
            status = code
            state = .headers
            return
        }
        if current.isEmpty {
            state = .body
            return
        }
        guard let colon = current.firstIndex(of: UInt8(ascii: ":")) else { return }
        var value = current[(colon + 1)...]
        while let first = value.first, first == UInt8(ascii: " ") || first == UInt8(ascii: "\t") { value.removeFirst() }
        header(name: current[..<colon], value: value)
    }

    private mutating func header(name: ArraySlice<UInt8>, value: ArraySlice<UInt8>) {
        let name = String(decoding: name, as: UTF8.self).lowercased()
        switch name {
        case "server":
            if server.isEmpty { server = Self.field(value) }
        case "location":
            if location.isEmpty { location = Self.field(value) }
        case "www-authenticate":
            // Basic realm="TP-LINK Wireless N Router WR841N" — модель часто только здесь.
            guard realm.isEmpty else { return }
            let lowered = value.map { (0x41...0x5A).contains($0) ? $0 + 32 : $0 }
            let key = Array("realm=".utf8)
            guard let offset = lowered.indices.first(where: { lowered[$0...].starts(with: key) }) else { return }
            var rest = value.dropFirst(offset + key.count)
            let quoted = rest.first == UInt8(ascii: "\"")
            if quoted { rest.removeFirst() }
            let end = rest.firstIndex {
                quoted ? $0 == UInt8(ascii: "\"") : ($0 == UInt8(ascii: ",") || $0 == UInt8(ascii: " "))
            } ?? rest.endIndex
            realm = Self.field(rest[..<end])
        default:
            break
        }
    }

    private mutating func bodyByte(_ byte: UInt8) {
        bodyBytes += 1
        switch state {
        case .body:
            let lowered = (0x41...0x5A).contains(byte) ? byte + 32 : byte
            if lowered == Self.titleTag[match] {
                match += 1
                if match == Self.titleTag.count {
                    match = 0
                    state = .titleTag
                }
            } else {
                match = byte == UInt8(ascii: "<") ? 1 : 0
            }
        case .titleTag:
            if byte == UInt8(ascii: ">") { state = .title }
        case .title:
            if byte == UInt8(ascii: "<") {
                endTitle()
                state = .done
                return
            }
            if rawTitle.count + 1 < Self.rawTitleCapacity { rawTitle.append(byte) }
        default:
            break
        }
        if bodyBytes >= Self.maxBodyScan, state != .done {
            if state == .title { endTitle() }
            state = .done
        }
    }

    private mutating func endTitle() {
        // Переводы строк и табы — пробелы (их схлопнет `field`), затем сущности.
        let spaced = rawTitle.map { $0 == 0x0D || $0 == 0x0A || $0 == 0x09 ? 0x20 : $0 }
        title = Self.field(Self.decodeHtmlEntities(spaced))
    }

    /// `setField`: управляющие символы — пробелы, неверный UTF-8 — «?», пробелы схлопнуты, не длиннее 64 байт.
    static func field(_ bytes: some Collection<UInt8>) -> String {
        var text = FirmwareText.copyBytes(bytes.prefix(while: { $0 != 0 }), capacity: lineCapacity)
        text = FirmwareText.sanitizeUTF8(text)
        text = FirmwareText.collapseSpaces(text)
        text = FirmwareText.truncateUTF8(text, max: maxField)
        return String(decoding: text, as: UTF8.self)
    }

    private static func leadingNumber(_ bytes: ArraySlice<UInt8>) -> Int {
        var value = 0
        for byte in bytes {
            guard (0x30...0x39).contains(byte), value < 100_000 else { break }
            value = value * 10 + Int(byte - 0x30)
        }
        return value
    }

    /// Базовые HTML-сущности: `&amp; &lt; &gt; &quot; &apos; &nbsp; &#N; &#xN;` (только ASCII).
    public static func decodeHtmlEntities(_ bytes: [UInt8]) -> [UInt8] {
        let named: [(String, UInt8)] = [
            ("amp;", 0x26), ("lt;", 0x3C), ("gt;", 0x3E), ("quot;", 0x22), ("apos;", 0x27), ("nbsp;", 0x20),
        ]
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "&"),
               let semi = bytes[index...].firstIndex(of: UInt8(ascii: ";")), semi - index <= 8 {
                let entity = bytes[(index + 1)...semi]
                var replacement: UInt8?
                if let match = named.first(where: { entity.elementsEqual($0.0.utf8) }) {
                    replacement = match.1
                } else if entity.first == UInt8(ascii: "#") {
                    let digits = entity.dropFirst().dropLast()
                    let hex = digits.first == UInt8(ascii: "x") || digits.first == UInt8(ascii: "X")
                    let text = String(decoding: hex ? digits.dropFirst() : digits, as: UTF8.self)
                    if let value = Int(Self.numericPrefix(text, hex: hex), radix: hex ? 16 : 10),
                       (0x20..<0x7F).contains(value) {
                        replacement = UInt8(value)
                    }
                }
                if let replacement {
                    result.append(replacement)
                    index = semi + 1
                    continue
                }
            }
            result.append(bytes[index])
            index += 1
        }
        return result
    }

    /// Как `strtol`: число — начало строки до первого чужого символа.
    private static func numericPrefix(_ text: String, hex: Bool) -> String {
        String(text.prefix { hex ? $0.isHexDigit : $0.isASCII && $0.isNumber })
    }
}

extension FirmwareText {
    /// `utf8Sanitize`: неверная последовательность UTF-8 заменяется «?» побайтно.
    static func sanitizeUTF8(_ bytes: [UInt8]) -> [UInt8] {
        var result = bytes
        var index = 0
        while index < result.count {
            let byte = result[index]
            let need = byte < 0x80 ? 0 : byte & 0xE0 == 0xC0 ? 1 : byte & 0xF0 == 0xE0 ? 2 : byte & 0xF8 == 0xF0 ? 3 : 4
            var ok = need < 4 && byte != 0xC0 && byte != 0xC1
            var k = 1
            while ok, k <= need {
                ok = index + k < result.count && result[index + k] & 0xC0 == 0x80
                k += 1
            }
            if !ok {
                result[index] = UInt8(ascii: "?")
                index += 1
                continue
            }
            index += need + 1
        }
        return result
    }

    /// `collapseSpaces`: пробельные символы схлопываются в один пробел, по краям убираются.
    static func collapseSpaces(_ bytes: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        var space = false
        for byte in bytes {
            if byte == 0x20 || byte == 0x09 || byte == 0x0D || byte == 0x0A {
                space = true
                continue
            }
            if space, !result.isEmpty { result.append(0x20) }
            space = false
            result.append(byte)
        }
        return result
    }

    /// `utf8Truncate`: не длиннее `max` байт, без обрезанного символа.
    static func truncateUTF8(_ bytes: [UInt8], max: Int) -> [UInt8] {
        guard bytes.count > max else { return bytes }
        var cut = max
        while cut > 0, bytes[cut] & 0xC0 == 0x80 { cut -= 1 }
        return Array(bytes[..<cut])
    }
}
