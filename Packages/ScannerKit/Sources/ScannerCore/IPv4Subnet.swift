/// Маска подсети — непрерывная последовательность единиц.
public struct IPv4Mask: Hashable, Sendable {
    public let rawValue: UInt32

    public init?(rawValue: UInt32) {
        let inverted = ~rawValue
        guard inverted & (inverted &+ 1) == 0 else { return nil }
        self.rawValue = rawValue
    }

    public var prefixLength: Int { rawValue.nonzeroBitCount }
}

extension IPv4Mask: CustomStringConvertible {
    public var description: String { IPv4Address(rawValue: rawValue).description }
}

/// Подсеть, в которой есть адреса узлов.
public struct IPv4Subnet: Hashable, Sendable {
    public let network: IPv4Address
    public let mask: IPv4Mask

    /// `nil` для /31 и /32: в них нет адресов узлов.
    public init?(address: IPv4Address, mask: IPv4Mask) {
        guard mask.prefixLength <= 30 else { return nil }
        network = IPv4Address(rawValue: address.rawValue & mask.rawValue)
        self.mask = mask
    }

    public var broadcast: IPv4Address { IPv4Address(rawValue: network.rawValue | ~mask.rawValue) }

    /// Число адресов узлов: без адреса сети и broadcast.
    public var hostCount: Int { Int(~mask.rawValue) - 1 }

    /// Адрес узла с номером от 0 до `hostCount - 1`.
    public func host(at index: Int) -> IPv4Address {
        precondition((0..<hostCount).contains(index), "Номер узла вне подсети")
        return IPv4Address(rawValue: network.rawValue + 1 + UInt32(index))
    }

    /// Номер узла либо `nil`, если адрес не принадлежит узлу этой подсети.
    public func index(of address: IPv4Address) -> Int? {
        contains(address) ? Int(address.rawValue - network.rawValue - 1) : nil
    }

    public func contains(_ address: IPv4Address) -> Bool {
        address > network && address < broadcast
    }
}

extension IPv4Subnet: CustomStringConvertible {
    public var description: String { "\(network)/\(mask.prefixLength)" }
}
