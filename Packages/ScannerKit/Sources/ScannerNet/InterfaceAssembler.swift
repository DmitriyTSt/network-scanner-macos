import Darwin
import ScannerCore

/// Сырые сведения системы об интерфейсах, ещё не связанные между собой.
struct InterfaceFacts {
    /// IPv4-адрес интерфейса из `getifaddrs`.
    struct Address {
        var name: String
        var flags: Int32
        var address: IPv4Address
        var mask: UInt32
    }

    /// Интерфейс, известный системным настройкам.
    struct Hardware {
        var displayName: String?
        var kind: NetworkInterface.Kind
    }

    /// Служба из системных настроек.
    struct Service {
        var id: String
        var name: String?
        /// У VPN-служб имя интерфейса заранее неизвестно.
        var interfaceName: String?
    }

    /// Текущее состояние службы: ключи `State:/Network/Service/<id>/IPv4` и `…/DNS`.
    struct ServiceState {
        var interfaceName: String?
        var router: IPv4Address?
        var routerMAC: MacAddress?
        var dns: [String] = []
    }

    struct WiFi {
        var ssid: String?
        var rssi: Int?
    }

    var addresses: [Address] = []
    var macs: [String: MacAddress] = [:]
    var hardware: [String: Hardware] = [:]
    /// В порядке служб системы.
    var services: [Service] = []
    var serviceStates: [String: ServiceState] = [:]
    var wifi: [String: WiFi] = [:]
}

/// Собирает список интерфейсов из сырых сведений. Без обращений к системе.
enum InterfaceAssembler {
    static func assemble(_ facts: InterfaceFacts) -> [NetworkInterface] {
        let order = Dictionary(uniqueKeysWithValues: facts.services.enumerated().map { ($1.id, $0) })
        // Состояния служб в порядке самих служб; неизвестные настройкам — в конце.
        let states = facts.serviceStates.sorted {
            (order[$0.key] ?? .max, $0.key) < (order[$1.key] ?? .max, $1.key)
        }

        let usable = facts.addresses.filter {
            $0.flags & IFF_UP != 0 && $0.flags & IFF_LOOPBACK == 0 && !$0.address.isLinkLocal
        }

        let interfaces = Dictionary(grouping: usable, by: \.name).compactMap { name, addresses -> (Int, NetworkInterface)? in
            let own = states.filter { $0.value.interfaceName == name }
            let primary = own.first { $0.value.router != nil } ?? own.first
            let dns = primary.flatMap { $0.value.dns.isEmpty ? nil : $0.value.dns }
                ?? own.first { !$0.value.dns.isEmpty }?.value.dns
                ?? []
            let gateway = primary?.value.router

            // Адресов может быть несколько: нужен тот, из подсети которого виден шлюз.
            let candidates = addresses.compactMap { item in
                IPv4Mask(rawValue: item.mask).map { (address: item.address, mask: $0, flags: item.flags) }
            }
            let chosen = candidates.first { candidate in
                guard let gateway else { return false }
                return IPv4Subnet(address: candidate.address, mask: candidate.mask)?.contains(gateway) == true
            } ?? candidates.first
            guard let chosen else { return nil }

            let kind = kind(of: name, flags: chosen.flags, hardware: facts.hardware[name])
            let service = facts.services.first { $0.interfaceName == name }
                ?? facts.services.first { service in own.contains { $0.key == service.id } }
            let position = service.flatMap { order[$0.id] } ?? .max

            return (position, NetworkInterface(
                name: name,
                displayName: facts.hardware[name]?.displayName ?? service?.name,
                kind: kind,
                supportsARP: chosen.flags & IFF_BROADCAST != 0 && chosen.flags & IFF_POINTOPOINT == 0,
                address: chosen.address,
                mask: chosen.mask,
                mac: facts.macs[name],
                gateway: gateway,
                gatewayMAC: primary?.value.routerMAC,
                dns: dns,
                ssid: facts.wifi[name]?.ssid,
                rssi: facts.wifi[name]?.rssi
            ))
        }

        return interfaces
            .sorted { ($0.0, $0.1.name) < ($1.0, $1.1.name) }
            .map(\.1)
    }

    private static func kind(
        of name: String,
        flags: Int32,
        hardware: InterfaceFacts.Hardware?
    ) -> NetworkInterface.Kind {
        if flags & IFF_POINTOPOINT != 0 { return .vpn }
        if let hardware, hardware.kind != .other { return hardware.kind }
        // Мосты виртуальных машин (bridge100) в системных настройках не значатся.
        return name.hasPrefix("bridge") ? .bridge : .other
    }
}
