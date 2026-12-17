import Foundation
@testable import ScannerCore
import Testing

/// Перенос `test_port_table_*` из `nodemcu/test/test_netcore/test_ports.cpp` и `PopularPortsTest` Android.
struct PortTableTests {
    @Test func sortedAndLookup() throws {
        let ports = PortTable.popularPorts
        #expect(ports.count == 105)
        #expect(zip(ports, ports.dropFirst()).allSatisfy { $0 < $1 })
        let https = try #require(PortTable.find(443))
        #expect(https.guess == "https")
        #expect(https.probe == .tls)
        #expect(PortTable.find(80)?.probe == .http)
        #expect(PortTable.find(21) != nil)
        #expect(PortTable.find(62078) != nil)
        #expect(PortTable.find(1) == nil)
        #expect(PortTable.find(65535) == nil)
    }

    @Test func profiles() {
        let range = PortProfile.range(from: 20, to: 22)
        #expect(range.total == 3)
        #expect((0..<3).map(range.port(at:)) == [20, 21, 22])
        #expect(PortProfile.all.total == 65535)
        #expect(PortProfile.all.port(at: 0) == 1)
        #expect(PortProfile.all.port(at: 65534) == 65535)
        #expect(PortProfile.popular.total == PortTable.popular.count)
        #expect(PortProfile.popular.port(at: 0) == 21)

        #expect(PortProfile.range(0, 10) == nil)
        #expect(PortProfile.range(10, 5) == nil)
        #expect(PortProfile.range(1, 65536) == nil)
        #expect(PortProfile.range(5, 5) == .range(from: 5, to: 5))

        #expect(PortProfile.popular.covers(8123))
        #expect(!PortProfile.popular.covers(40000))
        #expect(range.covers(22) && !range.covers(23))
        #expect(PortProfile.all.covers(40000))
    }

    /// Набор совпадает с прошивкой: порты, предположения, пробы и версия.
    @Test func matchesFirmwareTable() throws {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "projects/network-scanner-nodemcu-android/nodemcu/lib/netcore/src")
        guard let table = try? String(contentsOf: folder.appending(path: "port_table.cpp"), encoding: .utf8),
              let header = try? String(contentsOf: folder.appending(path: "port_table.h"), encoding: .utf8)
        else {
            // Android-проекта рядом нет: сверять не с чем.
            return
        }
        let row = /\{(\d+), ([HTN]), "([^"]*)"\},/
        let rows = table.matches(of: row).map { match -> PortTable.Entry in
            let probe: PortTable.Probe = switch match.2 {
            case "H": .http
            case "T": .tls
            default: .none
            }
            return PortTable.Entry(UInt16(match.1)!, probe, String(match.3))
        }
        #expect(rows == PortTable.popular)
        let version = try #require(header.firstMatch(of: /kPopularPortsVersion = (\d+)/))
        #expect(Int(version.1) == PortTable.version)
    }
}
