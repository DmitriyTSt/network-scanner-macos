/// Потоковое извлечение текста заданных элементов XML без построения дерева. Перенос
/// `nodemcu/lib/netcore/src/xml_extract.cpp`: терпит обрывки, чужие пространства имён и мусор вокруг документа.
///
/// Документ подаётся кусками любого размера. Имена сравниваются без префикса и без учёта регистра;
/// берётся первое непустое вхождение каждого элемента; пробелы схлопываются, базовые сущности
/// (`&amp; &lt; &gt; &quot; &apos; &#N; &#xN;`) раскрываются. Комментарии, CDATA и инструкции пропускаются.
public struct XmlExtractor: Sendable {
    public static let maxTags = 8
    /// Длина значения, байт UTF-8, как в прошивке: XAddrs может содержать адреса IPv6 и IPv4.
    public static let maxValue = 192
    private static let maxName = 31
    private static let maxEntity = 9

    private enum State { case text, lt, name, attrs, skip, capture }

    private let tags: [[UInt8]]
    private var state = State.text
    private var name: [UInt8] = []
    private var isClosing = false
    private var quote: UInt8 = 0
    private var previous: UInt8 = 0
    private var capture: Int?
    private var spacePending = false
    private var entity: [UInt8] = []
    private var inEntity = false
    private var values: [[UInt8]]
    private var found: [Bool]

    public init(tags: [String]) {
        self.tags = tags.prefix(Self.maxTags).map { Array($0.lowercased().utf8) }
        values = Array(repeating: [], count: self.tags.count)
        found = Array(repeating: false, count: self.tags.count)
    }

    public func has(_ index: Int) -> Bool { index < found.count && found[index] }

    /// `nil`, если элемент не встретился или был пустым.
    public func value(_ index: Int) -> String? {
        has(index) ? String(decoding: values[index], as: UTF8.self) : nil
    }

    /// Найдены все элементы: дальше читать незачем.
    public var isComplete: Bool { !found.contains(false) }

    public mutating func feed(_ bytes: some Sequence<UInt8>) {
        for byte in bytes {
            switch state {
            case .capture:
                if byte == UInt8(ascii: "<") {
                    finishCapture()
                    state = .lt
                } else if inEntity {
                    if byte == UInt8(ascii: ";") {
                        flushEntity()
                    } else if entity.count < Self.maxEntity {
                        entity.append(byte)
                    } else {
                        flushEntity() // слишком длинная — не сущность
                    }
                } else if byte == UInt8(ascii: "&") {
                    inEntity = true
                    entity.removeAll(keepingCapacity: true)
                } else {
                    put(byte)
                }
            case .text:
                if byte == UInt8(ascii: "<") { state = .lt }
            case .lt:
                name.removeAll(keepingCapacity: true)
                isClosing = false
                quote = 0
                switch byte {
                case UInt8(ascii: "/"):
                    isClosing = true
                    state = .name
                case UInt8(ascii: "!"), UInt8(ascii: "?"):
                    state = .skip
                case UInt8(ascii: "<"):
                    state = .lt
                case UInt8(ascii: ">"), UInt8(ascii: " "):
                    state = .text
                default:
                    name.append(byte)
                    state = .name
                }
            case .name:
                switch byte {
                case UInt8(ascii: ":"):
                    name.removeAll(keepingCapacity: true) // префикс пространства имён отбрасывается
                case UInt8(ascii: ">"):
                    tagEnd(selfClosing: false)
                case UInt8(ascii: "/"), UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r"), UInt8(ascii: "\n"):
                    state = .attrs
                default:
                    if name.count < Self.maxName { name.append(byte) }
                }
            case .attrs:
                if quote != 0 {
                    if byte == quote { quote = 0 }
                } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    quote = byte
                } else if byte == UInt8(ascii: ">") {
                    tagEnd(selfClosing: previous == UInt8(ascii: "/"))
                }
            case .skip:
                if byte == UInt8(ascii: ">") { state = .text }
            }
            previous = byte
        }
    }

    private mutating func put(_ byte: UInt8) {
        guard let index = capture else { return }
        if byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") || byte == UInt8(ascii: "\r") || byte == UInt8(ascii: "\n") {
            if !values[index].isEmpty { spacePending = true } // ведущие пробелы не нужны
            return
        }
        if spacePending {
            spacePending = false
            if values[index].count < Self.maxValue { values[index].append(UInt8(ascii: " ")) }
        }
        if values[index].count < Self.maxValue { values[index].append(byte < 0x20 ? UInt8(ascii: " ") : byte) }
    }

    private mutating func flushEntity() {
        inEntity = false
        let text = String(decoding: entity, as: UTF8.self)
        let named: [String: UInt8] = ["amp": 0x26, "lt": 0x3C, "gt": 0x3E, "quot": 0x22, "apos": 0x27]
        if let byte = named[text] {
            put(byte)
            return
        }
        if text.hasPrefix("#") {
            let digits = text.dropFirst()
            let value = digits.first == "x" || digits.first == "X"
                ? Self.leadingNumber(digits.dropFirst(), radix: 16)
                : Self.leadingNumber(digits, radix: 10)
            // Кодовая точка записывается в UTF-8.
            switch value {
            case 1..<0x80:
                put(UInt8(value))
            case 0x80..<0x800:
                put(UInt8(0xC0 | value >> 6))
                put(UInt8(0x80 | value & 0x3F))
            case 0x800..<0x10000:
                put(UInt8(0xE0 | value >> 12))
                put(UInt8(0x80 | value >> 6 & 0x3F))
                put(UInt8(0x80 | value & 0x3F))
            default:
                break
            }
            return
        }
        // Неизвестная сущность остаётся как есть.
        put(UInt8(ascii: "&"))
        for byte in entity { put(byte) }
        put(UInt8(ascii: ";"))
    }

    /// Как `strtol`: цифры до первой не-цифры, без цифр — 0.
    private static func leadingNumber(_ text: Substring, radix: Int) -> Int {
        var value = 0
        for character in text {
            guard let digit = character.hexDigitValue, digit < radix else { break }
            value = value * radix + digit
            if value > 0x10FFFF { return 0 }
        }
        return value
    }

    private mutating func finishCapture() {
        guard let index = capture else { return }
        if inEntity { flushEntity() }
        FirmwareText.dropIncompleteUTF8(&values[index])
        if !values[index].isEmpty { found[index] = true } // пустой элемент не мешает следующему вхождению
        capture = nil
        spacePending = false
    }

    private mutating func tagEnd(selfClosing: Bool) {
        state = .text
        guard !isClosing, !selfClosing else { return }
        let lowered = name.map { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) ? $0 + 32 : $0 }
        guard let index = tags.indices.first(where: { !found[$0] && tags[$0] == lowered }) else { return }
        capture = index
        values[index].removeAll(keepingCapacity: true)
        spacePending = false
        state = .capture
    }
}
