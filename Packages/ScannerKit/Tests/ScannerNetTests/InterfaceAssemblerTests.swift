import Darwin
import Testing
import ScannerCore
@testable import ScannerNet

/// Все адреса, имена и идентификаторы выдуманы.
struct InterfaceAssemblerTests {
    private static let lan = IFF_UP | IFF_BROADCAST | IFF_RUNNING
    private static let tunnel = IFF_UP | IFF_POINTOPOINT | IFF_RUNNING

    private func address(_ name: String, _ ip: String, flags: Int32 = lan, mask: UInt32 = 0xFFFF_FF00) -> InterfaceFacts.Address {
        .init(name: name, flags: flags, address: IPv4Address(ip)!, mask: mask)
    }

    /// Wi-Fi на en0 и включённый VPN на utun7, который стоит первым.
    private var wifiWithVPN: InterfaceFacts {
        InterfaceFacts(
            addresses: [
                address("lo0", "127.0.0.1", flags: IFF_UP | IFF_LOOPBACK, mask: 0xFF00_0000),
                address("utun7", "10.8.0.2", flags: Self.tunnel, mask: 0xFFFF_FFFF),
                address("en0", "192.168.1.34"),
            ],
            hardware: ["en0": .init(displayName: "Wi-Fi", kind: .wifi)],
            services: [.init(id: "VPN", name: "Рабочий VPN", interfaceName: nil), .init(id: "WIFI", name: "Wi-Fi", interfaceName: "en0")],
            serviceStates: [
                "VPN": .init(interfaceName: "utun7", router: IPv4Address("10.8.0.1"), dns: ["10.8.0.53"]),
                "WIFI": .init(
                    interfaceName: "en0", router: IPv4Address("192.168.1.1"), routerMAC: MacAddress("00:11:22:33:44:01"),
                    dns: ["192.168.1.1", "8.8.8.8"]
                ),
            ],
            wifi: ["en0": .init(ssid: "Home", rssi: -50)]
        )
    }

    @Test func keepsGatewayAndDNSPerInterface() throws {
        let list = InterfaceAssembler.assemble(wifiWithVPN)
        #expect(list.map(\.name) == ["utun7", "en0"])

        let vpn = try #require(list.first)
        #expect(vpn.kind == .vpn)
        #expect(!vpn.supportsARP)
        #expect(vpn.displayName == "Рабочий VPN")
        #expect(vpn.subnet == nil)

        let wifi = try #require(list.last)
        #expect(wifi.kind == .wifi)
        #expect(wifi.supportsARP)
        #expect(wifi.gateway?.description == "192.168.1.1")
        #expect(wifi.gatewayMAC?.description == "00:11:22:33:44:01")
        #expect(wifi.dns == ["192.168.1.1", "8.8.8.8"])
        #expect(wifi.ssid == "Home")
        #expect(wifi.rssi == -50)
        #expect(InterfaceSelection.automatic.resolve(in: list) == .ready(wifi))
    }

    @Test func linkLocalAndInactiveAddressesAreSkipped() {
        let facts = InterfaceFacts(addresses: [
            address("en5", "169.254.10.20", mask: 0xFFFF_0000),
            address("en6", "192.168.5.2", flags: IFF_BROADCAST),
        ])
        #expect(InterfaceAssembler.assemble(facts).isEmpty)
    }

    @Test func orderFollowsServicesThenName() {
        let facts = InterfaceFacts(
            addresses: [address("bridge101", "192.168.65.1"), address("bridge100", "192.168.64.1"), address("en0", "192.168.1.34"), address("en5", "192.168.1.35")],
            services: [.init(id: "LAN", interfaceName: "en5"), .init(id: "WIFI", interfaceName: "en0")]
        )
        #expect(InterfaceAssembler.assemble(facts).map(\.name) == ["en5", "en0", "bridge100", "bridge101"])
    }

    @Test func virtualMachineBridge() throws {
        let bridge = try #require(InterfaceAssembler.assemble(.init(addresses: [address("bridge100", "192.168.64.1")])).first)
        #expect(bridge.kind == .bridge)
        #expect(bridge.supportsARP)
        #expect(bridge.displayName == nil)
        #expect(bridge.gateway == nil)
        #expect(bridge.dns.isEmpty)
    }

    @Test func addressFromGatewaySubnetWins() throws {
        let facts = InterfaceFacts(
            addresses: [address("en0", "10.0.0.5"), address("en0", "192.168.1.34")],
            serviceStates: ["WIFI": .init(interfaceName: "en0", router: IPv4Address("192.168.1.1"))]
        )
        let list = InterfaceAssembler.assemble(facts)
        #expect(list.count == 1)
        #expect(try #require(list.first).address.description == "192.168.1.34")
    }

    @Test func serviceWithRouterWinsOverServiceWithout() throws {
        let facts = InterfaceFacts(
            addresses: [address("en0", "192.168.1.34")],
            services: [.init(id: "A", interfaceName: "en0"), .init(id: "B", interfaceName: "en0")],
            serviceStates: [
                "A": .init(interfaceName: "en0"),
                "B": .init(interfaceName: "en0", router: IPv4Address("192.168.1.1"), dns: ["192.168.1.1"]),
            ]
        )
        let interface = try #require(InterfaceAssembler.assemble(facts).first)
        #expect(interface.gateway?.description == "192.168.1.1")
        #expect(interface.dns == ["192.168.1.1"])
    }
}
