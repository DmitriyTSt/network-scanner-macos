/// MAC-адрес из шести байт.
public struct MacAddress: Hashable, Sendable {
    private let value: UInt64

    public init?(bytes: some Collection<UInt8>) {
        guard bytes.count == 6 else { return nil }
        value = bytes.reduce(0) { $0 << 8 | UInt64($1) }
    }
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
