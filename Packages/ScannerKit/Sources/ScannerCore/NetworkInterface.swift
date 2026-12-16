/// Сетевой интерфейс с IPv4-адресом.
public struct NetworkInterface: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        case wifi, ethernet, bridge, vpn, other
    }

    /// Системное имя: «en0».
    public let name: String
    /// Название из системных настроек: «Wi-Fi», «USB 10/100/1000 LAN». У виртуальных интерфейсов его может не быть.
    public let displayName: String?
    public let kind: Kind
    /// Есть ли на интерфейсе ARP. Без него устройства сети не видны.
    public let supportsARP: Bool
    public let address: IPv4Address
    public let mask: IPv4Mask
    public let mac: MacAddress?
    public let gateway: IPv4Address?
    /// По нему сеть узнаётся в истории. `nil`, если система его ещё не знает.
    public var gatewayMAC: MacAddress?
    public let dns: [String]
    /// `nil`, если это не Wi-Fi или нет доступа к геолокации.
    public let ssid: String?
    /// Уровень сигнала Wi-Fi, dBm.
    public let rssi: Int?

    public init(
        name: String,
        displayName: String? = nil,
        kind: Kind,
        supportsARP: Bool,
        address: IPv4Address,
        mask: IPv4Mask,
        mac: MacAddress? = nil,
        gateway: IPv4Address? = nil,
        gatewayMAC: MacAddress? = nil,
        dns: [String] = [],
        ssid: String? = nil,
        rssi: Int? = nil
    ) {
        self.name = name
        self.displayName = displayName
        self.kind = kind
        self.supportsARP = supportsARP
        self.address = address
        self.mask = mask
        self.mac = mac
        self.gateway = gateway
        self.gatewayMAC = gatewayMAC
        self.dns = dns
        self.ssid = ssid
        self.rssi = rssi
    }

    public var id: String { name }

    /// `nil` для масок /31 и /32.
    public var subnet: IPv4Subnet? { IPv4Subnet(address: address, mask: mask) }

    /// Та же ли это сеть. SSID и шлюз могут стать известны позже, поэтому `nil` различием не считается.
    public func isSameNetwork(as other: NetworkInterface) -> Bool {
        func compatible<T: Equatable>(_ lhs: T?, _ rhs: T?) -> Bool { lhs == nil || rhs == nil || lhs == rhs }
        return name == other.name && subnet == other.subnet
            && compatible(gateway, other.gateway) && compatible(ssid, other.ssid)
    }
}
