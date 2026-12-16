/// MAC-адрес из шести байт.
public struct MacAddress: Hashable, Sendable {
    private let value: UInt64

    public init?(bytes: some Collection<UInt8>) {
        guard bytes.count == 6 else { return nil }
        value = bytes.reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// Адрес назначен не производителем (бит 0x02 первого байта): так выглядят случайные MAC телефонов.
    public var isRandom: Bool { value >> 40 & 0x02 != 0 }

    /// Групповой адрес, в том числе broadcast: устройству принадлежать не может.
    public var isMulticast: Bool { value >> 40 & 0x01 != 0 }
}

extension MacAddress: CustomStringConvertible {
    /// «aa:bb:cc:dd:ee:ff» в нижнем регистре, как в Android-проекте.
    public var description: String {
        stride(from: 40, through: 0, by: -8).map { shift in
            let byte = UInt8(truncatingIfNeeded: value >> UInt64(shift))
            return (byte < 16 ? "0" : "") + String(byte, radix: 16)
        }.joined(separator: ":")
    }
}
