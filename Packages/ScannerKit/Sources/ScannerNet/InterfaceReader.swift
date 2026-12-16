import CoreWLAN
import Darwin
import Foundation
import ScannerCore
import SystemConfiguration

/// Читает сведения об интерфейсах из системы. В сеть ничего не отправляет.
enum InterfaceReader {
    static func read(store: SCDynamicStore?) -> [NetworkInterface] {
        var facts = InterfaceFacts()
        readAddresses(into: &facts)
        readHardware(into: &facts)
        readServices(into: &facts)
        if let store { readServiceStates(from: store, into: &facts) }
        readWiFi(into: &facts)
        return InterfaceAssembler.assemble(facts).map(addGatewayMAC)
    }

    /// При ручной настройке адреса MAC шлюза в сведениях о службе может не быть, но он есть в ARP-таблице.
    private static func addGatewayMAC(to interface: NetworkInterface) -> NetworkInterface {
        guard interface.supportsARP, interface.gatewayMAC == nil, let gateway = interface.gateway else { return interface }
        var interface = interface
        let entries = try? ArpTable.read(interfaceIndex: if_nametoindex(interface.name))
        interface.gatewayMAC = entries?.first { $0.address == gateway }?.mac
        return interface
    }

    /// Только адреса IPv4: дешевле полного чтения, нужно часто во время скана.
    static func ipv4Addresses() -> [InterfaceFacts.Address] {
        var facts = InterfaceFacts()
        readAddresses(into: &facts)
        return facts.addresses
    }

    private static func readAddresses(into facts: inout InterfaceFacts) {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return }
        defer { freeifaddrs(head) }

        for pointer in sequence(first: head, next: { $0.pointee.ifa_next }) {
            let item = pointer.pointee
            guard let address = item.ifa_addr else { continue }
            let name = String(cString: item.ifa_name)

            switch Int32(address.pointee.sa_family) {
            case AF_INET:
                guard let mask = item.ifa_netmask else { continue }
                facts.addresses.append(.init(
                    name: name,
                    flags: Int32(bitPattern: item.ifa_flags),
                    address: IPv4Address(rawValue: ipv4(address)),
                    mask: ipv4(mask)
                ))
            case AF_LINK:
                facts.macs[name] = mac(address)
            default:
                break
            }
        }
    }

    private static func ipv4(_ address: UnsafeMutablePointer<sockaddr>) -> UInt32 {
        address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
        }
    }

    private static func mac(_ address: UnsafeMutablePointer<sockaddr>) -> MacAddress? {
        // sockaddr_dl: после заголовка идут имя интерфейса и сразу за ним адрес.
        let (offset, length) = address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) {
            (MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)! + Int($0.pointee.sdl_nlen), Int($0.pointee.sdl_alen))
        }
        guard offset + length <= Int(address.pointee.sa_len) else { return nil }
        return MacAddress(bytes: UnsafeRawBufferPointer(start: UnsafeRawPointer(address) + offset, count: length))
    }

    private static func readHardware(into facts: inout InterfaceFacts) {
        for interface in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
            guard let name = SCNetworkInterfaceGetBSDName(interface) as String? else { continue }
            facts.hardware[name] = .init(
                displayName: SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?,
                kind: kind(of: interface)
            )
        }
    }

    private static func kind(of interface: SCNetworkInterface) -> NetworkInterface.Kind {
        guard let type = SCNetworkInterfaceGetInterfaceType(interface) else { return .other }
        if CFEqual(type, kSCNetworkInterfaceTypeIEEE80211) { return .wifi }
        if CFEqual(type, kSCNetworkInterfaceTypeEthernet) { return .ethernet }
        // Константы для мостов в публичных заголовках нет.
        return type as String == "Bridge" ? .bridge : .other
    }

    private static func readServices(into facts: inout InterfaceFacts) {
        guard let preferences = SCPreferencesCreate(nil, "ScannerKit" as CFString, nil),
              let set = SCNetworkSetCopyCurrent(preferences)
        else { return }
        for id in SCNetworkSetGetServiceOrder(set) as? [String] ?? [] {
            guard let service = SCNetworkServiceCopy(preferences, id as CFString) else { continue }
            let interface = SCNetworkServiceGetInterface(service)
            facts.services.append(.init(
                id: id,
                name: SCNetworkServiceGetName(service) as String?,
                interfaceName: interface.flatMap { SCNetworkInterfaceGetBSDName($0) as String? }
            ))
        }
    }

    private static func readServiceStates(from store: SCDynamicStore, into facts: inout InterfaceFacts) {
        let patterns = ["State:/Network/Service/[^/]+/(IPv4|DNS)"] as CFArray
        let values = SCDynamicStoreCopyMultiple(store, nil, patterns) as? [String: [String: Any]] ?? [:]
        for (key, value) in values {
            let parts = key.split(separator: "/")
            guard parts.count == 5 else { continue }
            var state = facts.serviceStates[String(parts[3])] ?? .init()
            // У записи DNS часто нет InterfaceName, поэтому она связывается по id службы.
            if let interfaceName = value["InterfaceName"] as? String { state.interfaceName = interfaceName }
            if parts[4] == "IPv4" {
                let router = value["Router"] as? String
                state.router = router.flatMap { IPv4Address($0) }
                if router != nil, value["ARPResolvedIPAddress"] as? String == router {
                    state.routerMAC = (value["ARPResolvedHardwareAddress"] as? String).flatMap { MacAddress($0) }
                }
            } else {
                state.dns = value["ServerAddresses"] as? [String] ?? []
            }
            facts.serviceStates[String(parts[3])] = state
        }
    }

    private static func readWiFi(into facts: inout InterfaceFacts) {
        for name in Set(facts.addresses.map(\.name)) where facts.hardware[name]?.kind == .wifi {
            guard let interface = CWWiFiClient.shared().interface(withName: name) else { continue }
            let rssi = interface.rssiValue()
            facts.wifi[name] = .init(ssid: interface.ssid(), rssi: rssi == 0 ? nil : rssi)
        }
    }
}
