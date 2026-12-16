import Foundation
import GRDB
import ScannerCore
import Synchronization
import Testing
@testable import ScannerData

private func ip(_ last: Int) -> IPv4Address { IPv4Address("192.168.1.\(last)")! }
private func mac(_ last: UInt8) -> MacAddress { MacAddress(bytes: [0x00, 0x11, 0x22, 0x33, 0x44, last])! }

private func makeInterface(
    ssid: String? = "Home", gatewayMAC: MacAddress? = mac(1), kind: NetworkInterface.Kind = .wifi, name: String = "en0"
) -> NetworkInterface {
    NetworkInterface(
        name: name, kind: kind, supportsARP: true, address: ip(34), mask: IPv4Mask(rawValue: 0xFFFF_FF00)!,
        gateway: ip(1), gatewayMAC: gatewayMAC, ssid: ssid
    )
}

/// Скан для теста: узлы в порядке обнаружения и итог. `nil` — приложение закрылось посреди скана.
private struct Scan {
    var hosts: [(ip: IPv4Address, mac: MacAddress?)]
    var outcome: ScanRecord.Status? = .done
    var interface = makeInterface()
}

struct HistoryStoreTests {
    private let store = try! HistoryStore.inMemory()
    private let clock = Clock()

    private final class Clock: Sendable {
        let value = Mutex<Int64>(1_000_000)
        func next() -> Int64 { value.withLock { $0 += 1000; return $0 } }
    }

    @discardableResult
    private func run(_ scan: Scan) async throws -> (scanId: Int64, networkId: Int64) {
        let ids = try await store.startScan(
            on: scan.interface, identity: #require(scan.interface.networkIdentity), requestId: "r", mode: .quick,
            now: clock.next()
        )
        for host in scan.hosts {
            try await store.recordFound(
                networkId: ids.networkId, scanId: ids.scanId, mac: host.mac, ip: host.ip, rttMs: nil, now: clock.next()
            )
        }
        if let outcome = scan.outcome {
            try await store.finishScan(ids.scanId, status: outcome, failureCode: nil, now: clock.next())
        }
        return ids
    }

    private func snapshot(_ networkId: Int64 = 1) async throws -> NetworkSnapshot {
        let contents = try await store.writer.read { try HistoryStore.fetchContents($0, networkId: networkId) }
        return try #require(contents).snapshot(vendors: store.vendors)
    }

    private func summaries() async throws -> [NetworkSummary] {
        try await store.writer.read { try HistoryStore.fetchSummaries($0) }
    }

    private func count(_ table: String) async throws -> Int {
        try await store.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)")! }
    }

    private func periods(of deviceId: Int64) async throws -> [IPv4Address] {
        try await store.writer.read {
            try IpHistoryRecord.fetchAll($0, sql: "SELECT * FROM ip_history WHERE deviceId = ? ORDER BY id", arguments: [deviceId])
        }.map(\.ip)
    }

    // MARK: - Повторные сканы

    @Test func repeatedScansDoNotCreateDuplicates() async throws {
        let hosts: [(IPv4Address, MacAddress?)] = [(ip(1), mac(1)), (ip(20), mac(20)), (ip(9), mac(9))]
        for _ in 0..<3 {
            try await run(Scan(hosts: hosts))
            let snapshot = try await snapshot()
            #expect(snapshot.items.map(\.device.currentIp) == [ip(1), ip(9), ip(20)])
            #expect(snapshot.items.allSatisfy { $0.presence == .found })
        }
        #expect(try await count("network") == 1)
        #expect(try await count("device") == 3)
        #expect(try await count("scan") == 3)
        #expect(try await count("observation") == 9)
        #expect(try await count("ip_history") == 3)
    }

    @Test func newAndMissingDevices() async throws {
        try await run(Scan(hosts: [(ip(1), mac(1)), (ip(5), mac(5))]))
        try await run(Scan(hosts: [(ip(1), mac(1)), (ip(20), mac(20))]))
        var snapshot = try await snapshot()
        // Ненайденное — в конце, хотя его IP меньше.
        #expect(snapshot.items.map(\.device.currentIp) == [ip(1), ip(20), ip(5)])
        #expect(snapshot.items.map(\.presence) == [.found, .new, .notDetected])
        #expect(snapshot.foundCount == 2)

        try await run(Scan(hosts: [(ip(1), mac(1))], outcome: .cancelled))
        snapshot = try await self.snapshot()
        #expect(snapshot.items.map(\.presence) == [.found, .unchecked, .unchecked])

        try await run(Scan(hosts: [], outcome: nil))
        #expect(try await self.snapshot().items.allSatisfy { $0.presence == .pending })
    }

    @Test func repeatedObservationKeepsRttAndFirstTime() async throws {
        let ids = try await run(Scan(hosts: [(ip(5), mac(5))], outcome: nil))
        try await store.recordFound(networkId: ids.networkId, scanId: ids.scanId, mac: mac(5), ip: ip(5), rttMs: 4.5, now: 7_000_000)
        try await store.recordFound(networkId: ids.networkId, scanId: ids.scanId, mac: nil, ip: ip(5), rttMs: nil, now: 8_000_000)
        let rows = try await store.writer.read { try ObservationRecord.fetchAll($0, sql: "SELECT * FROM observation") }
        #expect(rows == [ObservationRecord(scanId: 1, deviceId: 1, ip: ip(5), mac: mac(5), rttMs: 4.5, at: 1_002_000)])
        #expect(try await snapshot().items[0].device.lastSeenAt == 8_000_000)
    }

    // MARK: - Адреса

    @Test func ipChangeThereAndBackGivesThreePeriods() async throws {
        for last in [10, 20, 10, 10] { try await run(Scan(hosts: [(ip(last), mac(5))])) }
        #expect(try await count("device") == 1)
        #expect(try await periods(of: 1) == [ip(10), ip(20), ip(10)])
    }

    /// Провод и Wi-Fi одного узла: одно устройство, меньший IP и «+1».
    @Test func simultaneousIpsAreOneDevice() async throws {
        for _ in 0..<3 { try await run(Scan(hosts: [(ip(155), mac(5)), (ip(6), mac(5))])) }
        let item = try #require(try await snapshot().items.first)
        #expect(item.device.currentIp == ip(6) && item.ips == [ip(6), ip(155)] && item.extraIps == 1)
        #expect(try await count("device") == 1)
        #expect(try await periods(of: 1) == [ip(155), ip(6)])

        // Неполный скан без второго адреса его период не обрывает.
        try await run(Scan(hosts: [(ip(6), mac(5))], outcome: .cancelled))
        #expect(try await snapshot().items[0].extraIps == 0)
        try await run(Scan(hosts: [(ip(6), mac(5)), (ip(155), mac(5))]))
        #expect(try await periods(of: 1) == [ip(155), ip(6)])

        // А полный — обрывает.
        try await run(Scan(hosts: [(ip(6), mac(5))]))
        try await run(Scan(hosts: [(ip(6), mac(5)), (ip(155), mac(5))]))
        #expect(try await periods(of: 1) == [ip(155), ip(6), ip(155)])
    }

    // MARK: - Записи без MAC

    @Test func orphanGetsMacInSameScan() async throws {
        try await run(Scan(hosts: [(ip(5), nil), (ip(5), mac(5))]))
        let items = try await snapshot().items
        #expect(items.map(\.device.mac) == [mac(5)] && items[0].device.id == 1)
        try await run(Scan(hosts: [(ip(5), mac(5))]))
        #expect(try await count("device") == 1)
    }

    @Test func orphanIsAbsorbedByKnownDevice() async throws {
        try await run(Scan(hosts: [(ip(5), mac(5))]))
        // Устройство сменило IP, и имя пришло раньше ARP.
        try await run(Scan(hosts: [(ip(7), nil), (ip(7), mac(5))]))
        let items = try await snapshot().items
        #expect(items.map(\.device.id) == [1] && items[0].device.currentIp == ip(7))
        #expect(try await count("observation") == 2)
        #expect(try await periods(of: 1) == [ip(5), ip(7)])
    }

    @Test func orphanFromOldScanIsKept() async throws {
        try await run(Scan(hosts: [(ip(5), nil)]))
        try await run(Scan(hosts: [(ip(5), mac(5))]))
        #expect(try await count("device") == 2)
    }

    @Test func observationWithoutMacFindsDeviceByIp() async throws {
        try await run(Scan(hosts: [(ip(6), mac(5)), (ip(155), mac(5)), (ip(155), nil), (ip(6), nil)]))
        #expect(try await count("device") == 1)
        #expect(try await snapshot().items[0].ips == [ip(6), ip(155)])
    }

    // MARK: - Сети

    @Test func cableAndWiFiOfOneRouterShareHistory() async throws {
        try await run(Scan(hosts: [(ip(5), mac(5))]))
        try await run(Scan(hosts: [(ip(5), mac(5))], interface: makeInterface(ssid: nil, kind: .ethernet, name: "en5")))
        let network = try #require(try await summaries().first).network
        #expect(try await count("network") == 1)
        #expect(network.ssid == "Home" && network.kind == .ethernet)
    }

    @Test func ssidLearnedLaterRenamesSameNetwork() async throws {
        let id = try await run(Scan(hosts: [], interface: makeInterface(ssid: nil))).networkId
        try await store.setMissingSSID("Home", network: id)
        try await store.setMissingSSID("Other", network: id)
        #expect(try await summaries().map(\.network.ssid) == ["Home"])
        #expect(try await run(Scan(hosts: [])).networkId == id)
    }

    @Test func replacedRouterUpdatesMac() async throws {
        try await run(Scan(hosts: []))
        try await run(Scan(hosts: [], interface: makeInterface(gatewayMAC: mac(99))))
        #expect(try await summaries().map(\.network.gatewayMac) == [mac(99)])
        // Не узнали MAC в этот раз — прежний остаётся.
        try await run(Scan(hosts: [], interface: makeInterface(gatewayMAC: nil)))
        #expect(try await summaries().map(\.network.gatewayMac) == [mac(99)])
    }

    @Test func differentNetworksAreListedByLastScan() async throws {
        try await run(Scan(hosts: [(ip(5), mac(5))]))
        try await run(Scan(hosts: [(ip(5), mac(5)), (ip(6), mac(6))], outcome: .failed, interface: makeInterface(ssid: "Office", gatewayMAC: mac(2))))
        #expect(try await summaries().map(\.network.ssid) == ["Office", "Home"])
        #expect(try await summaries().map(\.deviceCount) == [2, 1])
        try await run(Scan(hosts: []))
        #expect(try await summaries().map(\.network.ssid) == ["Home", "Office"])
        // Одно и то же устройство в двух сетях — две записи.
        #expect(try await count("device") == 3)
    }

    @Test func renameSurvivesScan() async throws {
        let id = try await run(Scan(hosts: [])).networkId
        try await store.renameNetwork(id, to: "  Дача ")
        try await run(Scan(hosts: []))
        #expect(try await summaries().map(\.network.userName) == ["Дача"])
        try await store.renameNetwork(id, to: " ")
        #expect(try await summaries().map(\.network.userName) == [nil])
    }

    @Test func deletingNetworkRemovesOnlyItsHistory() async throws {
        let home = try await run(Scan(hosts: [(ip(5), mac(5))])).networkId
        try await run(Scan(hosts: [(ip(6), mac(6))], interface: makeInterface(ssid: "Office", gatewayMAC: mac(2))))
        try await store.deleteNetwork(home)
        for table in ["network", "device", "device_mac", "scan", "observation", "ip_history"] {
            #expect(try await count(table) == 1, "\(table)")
        }
        // Номер удалённой сети не достаётся новой.
        #expect(try await run(Scan(hosts: [])).networkId == 3)
    }

    // MARK: - Действия с устройством

    private func details(_ deviceId: Int64) async throws -> DeviceDetails? {
        try await store.writer.read { try HistoryStore.fetchDetails($0, deviceId: deviceId) }
    }

    @Test func userFieldsSurviveScanAndCanBeCleared() async throws {
        try await run(Scan(hosts: [(ip(5), mac(5))]))
        try await store.saveUserFields(of: 1, name: "  Телевизор ", type: .tv, note: "в гостиной\n")
        try await run(Scan(hosts: [(ip(6), mac(5))]))
        let device = try #require(try await snapshot().items.first?.device)
        #expect(device.userName == "Телевизор" && device.deviceType == .tv && device.note == "в гостиной")
        #expect(device.currentIp == ip(6))

        try await store.saveUserFields(of: 1, name: " ", type: nil, note: "")
        let cleared = try #require(try await snapshot().items.first?.device)
        #expect(cleared.userName == nil && cleared.userType == nil && cleared.note == nil)
    }

    /// Телефон сменил случайный MAC: старая запись 1, новая 2.
    private func changeRandomMac() async throws {
        try await run(Scan(hosts: [(ip(7), Self.oldMac), (ip(1), mac(1))]))
        try await store.saveUserFields(of: 1, name: "Телефон", type: nil, note: nil)
        try await run(Scan(hosts: [(ip(7), Self.newMac), (ip(1), mac(1))]))
    }

    private static let oldMac = MacAddress("da:11:00:00:00:01")!
    private static let newMac = MacAddress("6e:42:00:00:00:02")!

    @Test(arguments: [(1, 3), (3, 1)] as [(Int64, Int64)])
    func mergeKeepsOneDeviceWithWholeHistory(a: Int64, b: Int64) async throws {
        try await changeRandomMac()
        try await store.saveUserFields(of: 3, name: "другое", type: .phone, note: "заметка")
        let before = try await snapshot()
        let appeared = try #require(before.item(3))
        #expect(before.mergeSuggestion(for: appeared)?.id == 1)
        #expect(try await store.merge(a, b) == 1)

        let item = try #require(try await snapshot().item(1))
        #expect(try await count("device") == 2)
        #expect(item.device.mac == Self.newMac && item.device.userName == "Телефон")
        #expect(item.device.deviceType == .phone && item.device.note == "заметка")
        #expect(item.presence == .found && item.ips == [ip(7)])
        let details = try #require(try await details(1))
        #expect(details.oldMacs == [Self.oldMac])
        #expect(details.ipHistory.map(\.ip) == [ip(7)])
        #expect(details.seenTogether == [1, 2])
        #expect(try await self.details(3) == nil)

        // И прежний, и новый MAC ведут к той же записи.
        try await run(Scan(hosts: [(ip(8), Self.oldMac)]))
        #expect(try await count("device") == 2)
        #expect(try await snapshot().item(1)?.device.currentIp == ip(8))
        #expect(try await self.details(1)?.oldMacs == [Self.newMac])
    }

    @Test func devicesSeenTogetherAreNotMerged() async throws {
        try await changeRandomMac()
        let snapshot = try await snapshot()
        let phone = try #require(snapshot.item(3))
        let together = try #require(try await details(3)).seenTogether
        #expect(together == [2, 3])
        #expect(snapshot.mergeCandidates(for: phone, seenTogether: together).map(\.id) == [1])

        // Список был верным, но скан успел найти оба устройства.
        try await run(Scan(hosts: [(ip(7), Self.newMac), (ip(9), Self.oldMac)]))
        #expect(try await store.merge(3, 1) == nil)
        #expect(try await store.merge(3, 2) == nil)
        #expect(try await store.merge(3, 3) == nil)
        #expect(try await store.merge(3, 99) == nil)
        #expect(try await count("device") == 3)
    }

    @Test func devicesOfDifferentNetworksAreNotMerged() async throws {
        try await run(Scan(hosts: [(ip(5), mac(5))]))
        try await run(Scan(hosts: [(ip(5), mac(6))], interface: makeInterface(ssid: "Office", gatewayMAC: mac(9))))
        #expect(try await count("network") == 2)
        #expect(try await store.merge(1, 2) == nil)
    }

    @Test func detailsShowRttOfLastScanWithDevice() async throws {
        let ids = try await run(Scan(hosts: [(ip(5), mac(5)), (ip(6), mac(5))], outcome: nil))
        #expect(try await details(1)?.rtt == nil)
        for (address, rtt) in [(ip(5), 4.5), (ip(6), 9.0)] {
            try await store.recordFound(
                networkId: ids.networkId, scanId: ids.scanId, mac: mac(5), ip: address, rttMs: rtt, now: clock.next()
            )
        }
        #expect(try await details(1)?.rtt == 4.5)
        // Скан без этого устройства ничего не меняет, скан без ответа на ICMP — убирает устаревшее время.
        try await run(Scan(hosts: []))
        #expect(try await details(1)?.rtt == 4.5)
        try await run(Scan(hosts: [(ip(5), mac(5))]))
        #expect(try await details(1)?.rtt == nil)
    }

    // MARK: - Наблюдение

    @Test func observationReportsChangesAndDeletion() async throws {
        let ids = try await run(Scan(hosts: [], outcome: nil))
        var counts: [Int?] = []
        for try await snapshot in store.snapshots(of: ids.networkId) {
            counts.append(snapshot?.items.count)
            switch counts.count {
            case 1:
                try await store.recordFound(networkId: ids.networkId, scanId: ids.scanId, mac: mac(5), ip: ip(5), rttMs: nil, now: 1)
            case 2:
                try await store.deleteNetwork(ids.networkId)
            default:
                break
            }
            if snapshot == nil { break }
        }
        #expect(counts == [0, 1, nil])
    }

    // MARK: - Файл

    @Test func interruptedScanSurvivesRestart() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Папка с пробелом/scanner.db")

        do {
            let store = try HistoryStore(url: url)
            let ids = try await store.startScan(
                on: makeInterface(), identity: makeInterface().networkIdentity!, requestId: "r", mode: .quick, now: 1
            )
            try await store.recordFound(networkId: ids.networkId, scanId: ids.scanId, mac: mac(5), ip: ip(5), rttMs: nil, now: 2)
            try await store.saveUserFields(of: 1, name: "Телевизор", type: .tv, note: "заметка")
        }
        let reopened = try HistoryStore(url: url, now: 77)
        let contents = try await reopened.writer.read { try HistoryStore.fetchContents($0, networkId: 1) }
        let scan = try #require(contents?.lastScan)
        #expect(scan.status == .failed && scan.failureCode == "INTERRUPTED" && scan.finishedAt == 77)
        let device = try #require(contents?.devices.first)
        #expect(contents?.devices.count == 1 && device.mac == mac(5))
        #expect(device.userName == "Телевизор" && device.deviceType == .tv && device.note == "заметка")
    }

    @Test func damagedFileIsReportedAndKept() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".db")
        defer { try? FileManager.default.removeItem(at: url) }
        let garbage = Data(repeating: 0x41, count: 4096)
        try garbage.write(to: url)
        #expect(throws: (any Error).self) { try HistoryStore(url: url) }
        #expect(try Data(contentsOf: url) == garbage)
    }
}

struct ScanRecorderTests {
    private let store = try! HistoryStore.inMemory()

    private func lastScan() async throws -> ScanRecord? {
        try await store.writer.read { try HistoryStore.fetchSummaries($0) }.first?.lastScan
    }

    private func record(_ events: [ScanEvent]) async throws -> ScanRecorder {
        let recorder = ScanRecorder(store: store) { 500 }
        for event in events { try await recorder.record(event) }
        return recorder
    }

    @Test(arguments: [
        (ScanOutcome.done, ScanRecord.Status.done, nil),
        (.cancelled, .cancelled, nil),
        (.failed(.networkLost), .failed, "NETWORK_LOST"),
    ] as [(ScanOutcome, ScanRecord.Status, String?)])
    func writesWholeScan(outcome: ScanOutcome, status: ScanRecord.Status, code: String?) async throws {
        let recorder = try await record([
            .started(makeInterface()), .found(ip(5), mac(5)), .progress(.init(stage: .discovery, completed: 8, total: 253)),
            .info(ip(5), mac(5), .icmp(rtt: 4.5)), .finished(outcome),
        ])
        let scan = try #require(try await lastScan())
        #expect(scan.status == status && scan.failureCode == code && scan.finishedAt == 500 && scan.mode == .quick)
        #expect(await recorder.networkId == 1)
        let rtt = try await store.writer.read { try Double.fetchAll($0, sql: "SELECT rttMs FROM observation") }
        #expect(rtt == [4.5])
    }

    /// Скан без доступа к сети в историю не попадает.
    @Test func failureBeforeStartIsNotRecorded() async throws {
        let recorder = try await record([.finished(.failed(.localNetworkDenied))])
        #expect(try await lastScan() == nil)
        #expect(await recorder.networkId == nil)
    }
}
