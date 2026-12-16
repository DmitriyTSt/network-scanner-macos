/// MAC-адрес из шести байт.
public struct MacAddress: Hashable, Sendable {
    let rawValue: UInt64

    public init?(bytes: some Collection<UInt8>) {
        guard bytes.count == 6 else { return nil }
        rawValue = bytes.reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// Шесть шестнадцатеричных чисел через двоеточие. Система иногда опускает ведущий ноль: «0:1b:…».
    public init?(_ string: String) {
        let parts = string.split(separator: ":", omittingEmptySubsequences: false)
        let bytes = parts.compactMap { part in
            (1...2).contains(part.count) && part.allSatisfy(\.isHexDigit) ? UInt8(part, radix: 16) : nil
        }
        guard bytes.count == parts.count else { return nil }
        self.init(bytes: bytes)
    }

    /// Адрес назначен не производителем (бит 0x02 первого байта): так выглядят случайные MAC телефонов.
    public var isRandom: Bool { rawValue >> 40 & 0x02 != 0 }

    /// Групповой адрес, в том числе broadcast: устройству принадлежать не может.
    public var isMulticast: Bool { rawValue >> 40 & 0x01 != 0 }
}

extension MacAddress: CustomStringConvertible {
    /// «aa:bb:cc:dd:ee:ff» в нижнем регистре, как в Android-проекте.
    public var description: String {
        stride(from: 40, through: 0, by: -8).map { shift in
            let byte = UInt8(truncatingIfNeeded: rawValue >> UInt64(shift))
            return (byte < 16 ? "0" : "") + String(byte, radix: 16)
        }.joined(separator: ":")
    }
}
