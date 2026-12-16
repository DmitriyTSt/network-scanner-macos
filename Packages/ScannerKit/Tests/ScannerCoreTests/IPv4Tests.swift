import Testing
import ScannerCore

/// Случаи — из `nodemcu/test/test_netcore/test_main.cpp` Android-проекта.
struct IPv4Tests {
    private func subnet(_ address: UInt32, _ mask: UInt32) -> IPv4Subnet? {
        IPv4Mask(rawValue: mask).flatMap { IPv4Subnet(address: IPv4Address(rawValue: address), mask: $0) }
    }

    @Test func subnet24() throws {
        let s = try #require(subnet(0xC0A8_0122, 0xFFFF_FF00))
        #expect(s.network.rawValue == 0xC0A8_0100)
        #expect(s.broadcast.rawValue == 0xC0A8_01FF)
        #expect(s.hostCount == 254)
        #expect(s.host(at: 0).rawValue == 0xC0A8_0101)
        #expect(s.host(at: 253).rawValue == 0xC0A8_01FE)
        #expect(s.contains(IPv4Address(rawValue: 0xC0A8_0101)))
        #expect(!s.contains(s.network))
        #expect(!s.contains(s.broadcast))
        #expect(s.index(of: IPv4Address(rawValue: 0xC0A8_0122)) == 33)
        #expect(s.index(of: s.broadcast) == nil)
        #expect(s.description == "192.168.1.0/24")
    }

    @Test func otherMasks() throws {
        let wide = try #require(subnet(0x0A00_0105, 0xFFFF_F000))
        #expect(wide.network.rawValue == 0x0A00_0000)
        #expect(wide.hostCount == 4094)
        #expect(wide.description == "10.0.0.0/20")
        #expect(subnet(0xC0A8_0105, 0xFFFF_FFFC)?.hostCount == 2)
        #expect(subnet(0xC0A8_0105, 0xFFFF_FFFE) == nil)
        #expect(subnet(0xC0A8_0105, 0xFFFF_FFFF) == nil)
        #expect(IPv4Mask(rawValue: 0xFF00_FF00) == nil)
        #expect(IPv4Mask(rawValue: 0)?.prefixLength == 0)
        #expect(IPv4Mask(rawValue: 0xFFFF_FFFF)?.prefixLength == 32)
        #expect(IPv4Mask(rawValue: 0xFFFF_FF00)?.description == "255.255.255.0")
    }

    @Test(arguments: [
        ("192.168.1.50", 0xC0A8_0132), ("0.0.0.0", 0), ("255.255.255.255", 0xFFFF_FFFF), ("10.0.100.9", 0x0A00_6409),
    ] as [(String, UInt32)])
    func parseValid(string: String, value: UInt32) {
        #expect(IPv4Address(string)?.rawValue == value)
        #expect(IPv4Address(rawValue: value).description == string)
    }

    @Test(arguments: [
        "", "1.2.3", "1.2.3.4.5", "256.1.1.1", "1.2.3.4 ", " 1.2.3.4", "1..2.3", "1.2.3.", ".1.2.3", "01.2.3.4",
        "1.2.3.004", "a.b.c.d", "1.2.3.-4", "+1.2.3.4", "1.2.3.4x", "1000.1.1.1", "1,2,3,4", "192.168.1.1/24",
    ])
    func parseInvalid(string: String) {
        #expect(IPv4Address(string) == nil)
    }

    @Test func addressesAreOrderedAsNumbers() {
        let sorted = ["192.168.1.100", "192.168.1.9", "10.0.0.200", "192.168.1.20"].compactMap { IPv4Address($0) }.sorted()
        #expect(sorted.map(\.description) == ["10.0.0.200", "192.168.1.9", "192.168.1.20", "192.168.1.100"])
    }

    @Test func linkLocal() {
        #expect(IPv4Address("169.254.10.20")?.isLinkLocal == true)
        #expect(IPv4Address("169.253.10.20")?.isLinkLocal == false)
    }

    @Test func macAddress() {
        #expect(MacAddress(bytes: [0x60, 0x01, 0x94, 0xAB, 0xCD, 0x0F])?.description == "60:01:94:ab:cd:0f")
        #expect(MacAddress(bytes: []) == nil)
    }
}
