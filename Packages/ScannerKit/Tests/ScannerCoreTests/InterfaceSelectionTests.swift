import Foundation
import Testing
import ScannerCore

struct InterfaceSelectionTests {
    private func interface(_ name: String, _ kind: NetworkInterface.Kind) -> NetworkInterface {
        NetworkInterface(
            name: name,
            kind: kind,
            supportsARP: kind != .vpn,
            address: IPv4Address("192.168.1.10")!,
            mask: IPv4Mask(rawValue: 0xFFFF_FF00)!
        )
    }

    @Test func automaticSkipsVPNAndBridges() {
        let wifi = interface("en0", .wifi)
        let list = [interface("utun7", .vpn), interface("bridge100", .bridge), wifi, interface("en5", .ethernet)]
        #expect(InterfaceSelection.automatic.resolve(in: list) == .ready(wifi))
    }

    @Test func automaticFollowsServiceOrder() {
        let cable = interface("en5", .ethernet)
        #expect(InterfaceSelection.automatic.resolve(in: [cable, interface("en0", .wifi)]) == .ready(cable))
    }

    @Test func automaticWithoutPhysicalInterface() {
        #expect(InterfaceSelection.automatic.resolve(in: []) == .noNetwork)
        #expect(InterfaceSelection.automatic.resolve(in: [interface("utun7", .vpn)]) == .noNetwork)
    }

    @Test func manualSelectionIsNotReplacedSilently() {
        let wifi = interface("en0", .wifi), cable = interface("en5", .ethernet)
        let selection = InterfaceSelection.manual(name: "en5", title: "USB LAN")
        #expect(selection.resolve(in: [wifi, cable]) == .ready(cable))
        #expect(selection.resolve(in: [wifi]) == .disconnected(name: "en5", title: "USB LAN"))
    }

    @Test func bridgeCanBeSelectedManually() {
        let bridge = interface("bridge100", .bridge)
        #expect(InterfaceSelection.manual(name: "bridge100", title: "Мост").resolve(in: [bridge]) == .ready(bridge))
    }

    @Test(arguments: [InterfaceSelection.automatic, .manual(name: "en5", title: "USB LAN")])
    func survivesStorage(selection: InterfaceSelection) throws {
        let data = try JSONEncoder().encode(selection)
        #expect(try JSONDecoder().decode(InterfaceSelection.self, from: data) == selection)
    }
}
