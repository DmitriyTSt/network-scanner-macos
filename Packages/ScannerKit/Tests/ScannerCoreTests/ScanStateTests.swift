import ScannerCore
import Testing

struct ScanStateTests {
    private let mac = MacAddress(bytes: [0x00, 0x11, 0x22, 0x33, 0x44, 0x55])!

    private func interface(
        prefix: Int = 24, supportsARP: Bool = true, gateway: String? = "192.168.1.1", ssid: String? = nil
    ) -> NetworkInterface {
        let mask = IPv4Mask(rawValue: prefix == 0 ? 0 : ~UInt32(0) << UInt32(32 - prefix))!
        return NetworkInterface(
            name: "en0", kind: .wifi, supportsARP: supportsARP, address: IPv4Address("192.168.1.34")!, mask: mask,
            gateway: gateway.flatMap { IPv4Address($0) }, ssid: ssid
        )
    }

    @Test func collectsDevicesInAddressOrder() {
        var state = ScanState(interface: interface())
        for ip in ["192.168.1.100", "192.168.1.9", "192.168.1.20", "192.168.1.9"] {
            state.apply(.found(IPv4Address(ip)!, mac))
        }
        state.apply(.info(IPv4Address("192.168.1.20")!, mac, .icmp(rtt: 4.5)))
        state.apply(.info(IPv4Address("192.168.1.77")!, mac, .icmp(rtt: 1)))
        #expect(state.devices.map(\.address.description) == ["192.168.1.9", "192.168.1.20", "192.168.1.100"])
        #expect(state.devices.map(\.rtt) == [nil, 4.5, nil])
    }

    @Test func outcomeIsFinal() {
        var state = ScanState(interface: interface())
        state.apply(.progress(.init(stage: .discovery, completed: 8, total: 253)))
        #expect(state.isRunning && !state.isPartial)
        state.apply(.finished(.failed(.networkLost)))
        state.apply(.found(IPv4Address("192.168.1.9")!, mac))
        state.apply(.finished(.done))
        #expect(state.failure == .networkLost)
        #expect(state.isPartial)
        #expect(state.devices.isEmpty && state.progress == nil)
    }

    @Test(arguments: [(24, false), (22, false), (21, true), (20, true), (19, false)])
    func confirmationDependsOnSize(prefix: Int, expected: Bool) {
        #expect(ScanLimits.needsConfirmation(for: interface(prefix: prefix)) == expected)
    }

    @Test func limits() {
        #expect(ScanLimits.failure(for: interface()) == nil)
        #expect(ScanLimits.failure(for: interface(prefix: 20)) == nil)
        #expect(ScanLimits.failure(for: interface(prefix: 19)) == .subnetTooLarge)
        #expect(ScanLimits.failure(for: interface(prefix: 31)) == .subnetUnsupported)
        #expect(ScanLimits.failure(for: interface(supportsARP: false)) == .noNetwork)
    }

    @Test func unknownDetailsDoNotMakeAnotherNetwork() {
        #expect(interface(ssid: nil).isSameNetwork(as: interface(ssid: "Home")))
        #expect(interface(gateway: nil).isSameNetwork(as: interface()))
        #expect(!interface(ssid: "Home").isSameNetwork(as: interface(ssid: "Guest")))
        #expect(!interface(gateway: "192.168.1.254").isSameNetwork(as: interface()))
        #expect(!interface(prefix: 25).isSameNetwork(as: interface()))
    }

    @Test func macKinds() {
        #expect(!mac.isRandom && !mac.isMulticast)
        #expect(MacAddress(bytes: [0xDA, 0, 0, 0, 0, 1])!.isRandom)
        #expect(MacAddress(bytes: [0x01, 0, 0x5E, 0, 0, 1])!.isMulticast)
    }
}
