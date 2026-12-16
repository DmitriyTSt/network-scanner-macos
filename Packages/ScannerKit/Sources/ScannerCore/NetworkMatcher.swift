/// По чему узнаётся сеть (docs/requirements.md §4).
public struct NetworkIdentity: Hashable, Sendable {
    public let subnet: String
    public let ssid: String?
    public let gatewayMac: MacAddress?

    public init(subnet: String, ssid: String?, gatewayMac: MacAddress?) {
        self.subnet = subnet
        self.ssid = ssid
        self.gatewayMac = gatewayMac
    }
}

extension NetworkInterface {
    /// `nil`, если в подсети нет адресов узлов: такая сеть не сканируется.
    public var networkIdentity: NetworkIdentity? {
        subnet.map { NetworkIdentity(subnet: $0.description, ssid: ssid, gatewayMac: gatewayMAC) }
    }
}

public enum NetworkMatcher {
    /// Находит сеть в истории.
    /// - Parameter networks: сети, начиная с той, которую сканировали последней. Подходящих может быть несколько.
    public static func match(_ identity: NetworkIdentity, in networks: [NetworkRecord]) -> NetworkRecord? {
        let candidates = networks.filter { $0.subnet == identity.subnet }
        // Тот же роутер: кабель и Wi-Fi дают одну историю.
        if let mac = identity.gatewayMac, let network = candidates.first(where: { $0.gatewayMac == mac }) {
            return network
        }
        // То же имя: история переживает замену роутера.
        if let ssid = identity.ssid, let network = candidates.first(where: { $0.ssid == ssid }) {
            return network
        }
        guard identity.gatewayMac == nil, identity.ssid == nil else { return nil }
        return candidates.first { $0.gatewayMac == nil && $0.ssid == nil }
    }
}
