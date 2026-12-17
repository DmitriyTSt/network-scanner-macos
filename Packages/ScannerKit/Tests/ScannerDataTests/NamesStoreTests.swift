import Foundation
import GRDB
import ScannerCore
import Testing
@testable import ScannerData

private func ip(_ last: Int) -> IPv4Address { IPv4Address("192.168.1.\(last)")! }
private func mac(_ last: UInt8) -> MacAddress { MacAddress(bytes: [0x00, 0x11, 0x22, 0x33, 0x44, last])! }

private let interface = NetworkInterface(
    name: "en0", kind: .wifi, supportsARP: true, address: ip(34), mask: IPv4Mask(rawValue: 0xFFFF_FF00)!,
    gateway: ip(1), gatewayMAC: mac(1), ssid: "Home"
)

/// Имена, сервисы и атрибуты в истории (`HistoryDao.recordInfo`).
struct NamesStoreTests {
    private let store = try! HistoryStore.inMemory()

    private func record(_ events: [ScanEvent], mode: ScanRecord.Mode = .full, at time: Int64 = 500) async throws {
        let recorder = ScanRecorder(store: store, mode: mode) { time }
        for event in events { try await recorder.record(event) }
    }

    private func snapshot() async throws -> NetworkSnapshot {
        let contents = try await store.writer.read { try HistoryStore.fetchContents($0, networkId: 1) }
        return try #require(contents).snapshot(vendors: store.vendors)
    }

    private func mdns(_ services: [MdnsInfo.Service], hostname: String? = nil) -> DeviceInfo {
        .mdns(MdnsInfo(hostname: hostname, services: services))
    }

    @Test func namesServicesAndAttributesAreRecorded() async throws {
        try await record([
            .started(interface), .found(ip(5), mac(5)),
            .info(ip(5), mac(5), .dns(hostname: "tv.lan.")),
            .info(ip(5), mac(5), .mdns(MdnsInfo(
                hostname: "Living-Room.local", txt: [.init(key: "model", value: "AppleTV11,1")],
                services: [.init(type: "_airplay._tcp", name: "Гостиная", port: 7000)]
            ))),
            .info(ip(5), mac(5), .netbios(name: nil, workgroup: "WORKGROUP")),
            .finished(.done),
        ])
        let item = try #require(try await snapshot().items.first)
        #expect(Set(item.names.map { "\($0.source)/\($0.kind)/\($0.value)" }) == [
            "dns/hostname/tv", "mdns/hostname/Living-Room", "mdns/service/Гостиная",
        ])
        #expect(item.services.map(\.port) == [7000])
        #expect(item.attr(.model) == "AppleTV11,1" && item.attr(.workgroup) == "WORKGROUP")
        #expect(item.autoName == AutoName(value: "Living-Room", source: "mdns", kind: "hostname"))
        #expect(item.shownName == "Living-Room")
        #expect(try await snapshot().lastScan?.mode == .full)
    }

    @Test func userNameWinsOverAutomatic() async throws {
        try await record([.started(interface), .info(ip(5), mac(5), .dns(hostname: "tv.lan.")), .finished(.done)])
        try await store.saveUserFields(of: 1, name: "Телевизор", type: nil, note: nil)
        #expect(try await snapshot().items.first?.shownName == "Телевизор")
        try await store.saveUserFields(of: 1, name: "", type: nil, note: nil)
        #expect(try await snapshot().items.first?.shownName == "tv")
    }

    /// Только PTR без SRV не затирает известный порт, а SRV с другим портом — заменяет.
    @Test func knownPortIsNotErased() async throws {
        let withPort = MdnsInfo.Service(type: "_ipp._tcp", name: "Printer", port: 631)
        try await record([.started(interface), .info(ip(5), mac(5), mdns([withPort])), .finished(.done)], at: 500)
        try await record(
            [.started(interface), .info(ip(5), mac(5), mdns([.init(type: "_ipp._tcp", name: "Printer", port: nil)])), .finished(.done)],
            at: 600
        )
        var service = try #require(try await snapshot().items.first?.services.first)
        #expect(service.port == 631 && service.lastSeenAt == 600)
        try await record(
            [.started(interface), .info(ip(5), mac(5), mdns([.init(type: "_ipp._tcp", name: "Printer", port: 8631)])), .finished(.done)],
            at: 700
        )
        service = try #require(try await snapshot().items.first?.services.first)
        #expect(service.port == 8631)
    }

    @Test func repeatedNameUpdatesTimeAndKind() async throws {
        try await record([.started(interface), .info(ip(5), mac(5), .dns(hostname: "tv")), .finished(.done)], at: 500)
        try await record([.started(interface), .info(ip(5), mac(5), .dns(hostname: "tv.lan.")), .finished(.done)], at: 600)
        let names = try #require(try await snapshot().items.first?.names)
        #expect(names.count == 1 && names[0].firstSeenAt == 500 && names[0].lastSeenAt == 600)
    }

    /// Ответ mDNS раньше ARP: запись без MAC получает MAC в том же скане, имя остаётся у неё.
    @Test func recordWithoutMacGetsMac() async throws {
        try await record([
            .started(interface),
            .info(ip(60), nil, mdns([.init(type: "_smb._tcp", name: "Mac", port: 445)], hostname: "sleepy.local")),
            .found(ip(60), mac(60)),
            .finished(.done),
        ])
        let items = try await snapshot().items
        #expect(items.count == 1)
        #expect(items.first?.device.mac == mac(60) && items.first?.shownName == "sleepy")
    }

    @Test func mergeMovesNamesWithoutConflicts() async throws {
        try await record([
            .started(interface), .found(ip(5), mac(5)), .info(ip(5), mac(5), .dns(hostname: "phone")), .finished(.done),
        ], at: 500)
        try await record([
            .started(interface), .found(ip(6), mac(6)),
            .info(ip(6), mac(6), .dns(hostname: "phone")),
            .info(ip(6), mac(6), .netbios(name: "PHONE-2", workgroup: nil)),
            .finished(.done),
        ], at: 600)
        #expect(try await store.merge(1, 2) == 1)
        let item = try #require(try await snapshot().items.first)
        #expect(Set(item.names.map(\.value)) == ["phone", "PHONE-2"])
        let orphans = try await store.writer.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM device_name WHERE deviceId = 2")
        }
        #expect(orphans == 0)
    }

    @Test func knownAddressesAreFreshestFirst() async throws {
        try await record([.started(interface), .found(ip(5), mac(5)), .found(ip(6), mac(6)), .finished(.done)], at: 500)
        try await record([.started(interface), .found(ip(7), mac(7)), .finished(.done)], at: 600)
        #expect(try store.knownAddresses(for: interface, limit: 32).first == ip(7))
        #expect(try store.knownAddresses(for: interface, limit: 2).count == 2)
        var other = interface
        other.gatewayMAC = mac(99)
        #expect(try store.knownAddresses(for: other, limit: 32).count == 3) // тот же SSID и подсеть
    }

    /// База предыдущего этапа обновляется без потери данных.
    @Test func migrationFromFirstVersionKeepsHistory() async throws {
        let queue = try DatabaseQueue(configuration: HistoryDatabase.configuration)
        let migrator = HistoryDatabase.migrator
        try migrator.migrate(queue, upTo: "v1-history")
        try await queue.write { db in
            try db.execute(sql: """
                INSERT INTO network (id, subnet, kind) VALUES (1, '192.168.1.0/24', 'wifi');
                INSERT INTO scan (id, networkId, requestId, startedAt, status) VALUES (1, 1, 'r', 1, 'DONE');
                INSERT INTO device (id, networkId, currentIp, mac, userName, firstSeenAt, lastSeenAt, firstScanId)
                VALUES (1, 1, '192.168.1.5', '00:11:22:33:44:05', 'Телевизор', 1, 1, 1);
                INSERT INTO device_mac (networkId, mac, deviceId) VALUES (1, '00:11:22:33:44:05', 1);
                """)
        }
        let store = try HistoryStore(writer: queue, now: 2)
        let contents = try await store.writer.read { try HistoryStore.fetchContents($0, networkId: 1) }
        #expect(contents?.devices.first?.userName == "Телевизор")
        try await store.recordInfo(
            networkId: 1, scanId: 1, mac: mac(5), ip: ip(5), source: .dns,
            EnrichmentParser.parse(.dns(hostname: "tv.lan.")), now: 3
        )
        #expect(try await queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM device_name") } == 1)
        #expect(try await queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM device") } == 1)
    }
    @Test func gatewayIsRecognizedAndUserTypeWins() async throws {
        try await record([
            .started(interface), .found(ip(1), mac(1)), .found(ip(7), mac(7)),
            .info(ip(1), mac(1), .upnp(UpnpInfo(
                friendlyName: "Роутер", manufacturer: "Example", model: "Example Router", modelNumber: "XR-100",
                deviceType: "urn:schemas-upnp-org:device:InternetGatewayDevice:1"
            ))),
            .info(ip(1), mac(1), .ssdp(server: "Linux/5.4 UPnP/1.0")),
            .info(ip(7), mac(7), .wsd(WsdInfo(types: ["wsdp:Device", "pub:Computer"], computer: "DESKTOP-AB12/Workgroup:HOME"))),
            .finished(.done),
        ])
        let router = try #require(try await snapshot().items.first { $0.device.currentIp == ip(1) })
        #expect(router.recognition?.type == "ROUTER")
        #expect(router.recognition?.confidence == .high)
        #expect(router.recognition?.model == "XR-100")
        #expect(router.shownType == .router)
        #expect(router.shownName == "Роутер")
        let pc = try #require(try await snapshot().items.first { $0.device.currentIp == ip(7) })
        #expect(pc.recognition?.type == "COMPUTER")
        #expect(pc.shownName == "DESKTOP-AB12")
        #expect(pc.attr(.workgroup) == "HOME")

        // Тип пользователя важнее, а автоматический остаётся виден.
        try await store.saveUserFields(of: router.id, name: nil, type: .nas, note: nil)
        let edited = try #require(try await snapshot().items.first { $0.id == router.id })
        #expect(edited.shownType == .nas)
        #expect(edited.recognition?.type == "ROUTER")
    }

    @Test func unknownDeviceHasNoType() async throws {
        try await record([.started(interface), .found(ip(9), mac(9)), .finished(.done)])
        let item = try #require(try await snapshot().items.first)
        #expect(item.recognition?.type == nil)
        #expect(item.shownType == nil)
    }
}
