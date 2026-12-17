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

/// Порты в истории: `PortRecorder`, `HistoryDao` и `PortRecorderTest` Android.
struct PortsStoreTests {
    private let store = try! HistoryStore.inMemory()

    /// Устройство 1 — 192.168.1.5, устройство 2 — 192.168.1.6.
    private func scanNetwork(found: [Int] = [5, 6], at time: Int64 = 100) async throws {
        let recorder = ScanRecorder(store: store) { time }
        try await recorder.record(.started(interface))
        for last in found { try await recorder.record(.found(ip(last), mac(UInt8(last)))) }
        try await recorder.record(.finished(.done))
    }

    private func scanPorts(
        device: Int64 = 1, _ profile: PortProfile, _ events: [PortEvent], at time: Int64 = 1000
    ) async throws {
        let recorder = PortRecorder(store: store, deviceId: device, profile: profile) { time }
        try await recorder.start()
        for event in events { try await recorder.record(event) }
    }

    private func details(_ device: Int64 = 1) async throws -> DeviceDetails {
        try #require(try await store.writer.read { try HistoryStore.fetchDetails($0, deviceId: device) })
    }

    private func progress(_ counts: PortCounts, total: Int = 105) -> PortEvent {
        .progress(PortProgress(stage: .ports, completed: counts.checked, total: total, counts: counts))
    }

    @Test func openPortsAndDetailsAreRecorded() async throws {
        try await scanNetwork()
        try await scanPorts(.popular, [
            .open(port: 443, guess: "https"),
            .open(port: 80, guess: "http"),
            .info(port: 443, PortDetails(httpStatus: 200, httpServer: "nginx")),
            .info(port: 443, PortDetails(tlsSubject: "synology", tlsSan: ["synology", "nas.local"], tlsSelfSigned: false)),
            progress(PortCounts(open: 2, closed: 100, timeouts: 3)),
            .finished(.done),
        ])
        let result = try await details()
        #expect(result.ports.map(\.port) == [80, 443])
        let https = result.ports[1]
        // HTTP и TLS одного порта хранятся вместе, SAN — через перевод строки.
        #expect(https.httpServer == "nginx" && https.tlsSubject == "synology")
        #expect(https.tlsSan == "synology\nnas.local")
        #expect(https.details.tlsSan == ["synology", "nas.local"])
        #expect(https.serviceGuess == "https" && https.firstSeenAt == 1000)
        let scan = try #require(result.lastPortScan)
        #expect(scan.status == .done && scan.profile == .popular && scan.fromPort == 0 && scan.toPort == 0)
        #expect(scan.checked == 105 && scan.openCount == 2 && scan.closedCount == 100 && scan.timeouts == 3)
    }

    /// `completed scan removes only ports it checked`.
    @Test func portsToRemove() {
        let known = [22, 80, 443, 8123, 40000]
        #expect(PortProfile.popular.portsToRemove(known: known, open: [80, 443]) == [22, 8123])
        #expect(PortProfile.range(from: 1, to: 100).portsToRemove(known: known, open: [80]) == [22])
        #expect(PortProfile.all.portsToRemove(known: known, open: [80]) == [22, 443, 8123, 40000])
    }

    @Test func closedPortDisappearsOnlyAfterCompletedScan() async throws {
        try await scanNetwork()
        try await scanPorts(.popular, [.open(port: 22, guess: "ssh"), .open(port: 40000, guess: nil), .finished(.done)])
        // Отменённый скан только добавляет.
        try await scanPorts(.popular, [.open(port: 80, guess: "http"), .finished(.cancelled)], at: 2000)
        #expect(try await details().ports.map(\.port) == [22, 80, 40000])
        try await scanPorts(.popular, [.open(port: 80, guess: "http"), .finished(.failed(.networkLost))], at: 3000)
        #expect(try await details().ports.map(\.port) == [22, 80, 40000])
        let failed = try #require(try await details().lastPortScan)
        #expect(failed.status == .failed && failed.failureCode == "NETWORK_LOST" && failed.openCount == nil)
        // Завершённый: 22 закрылся, 40000 вне набора.
        try await scanPorts(.popular, [.open(port: 80, guess: "http"), .finished(.done)], at: 4000)
        #expect(try await details().ports.map(\.port) == [80, 40000])
        #expect(try await details().ports.first?.firstSeenAt == 2000)
    }

    @Test func rangeIsStored() async throws {
        try await scanNetwork()
        try await scanPorts(.range(from: 1000, to: 2000), [.finished(.done)])
        let scan = try #require(try await details().lastPortScan)
        #expect(scan.profile == .range && scan.fromPort == 1000 && scan.toPort == 2000)
        #expect(scan.portProfile == .range(from: 1000, to: 2000) && scan.total == 1001)
    }

    @Test func goneDeviceIsNotRecorded() async throws {
        try await scanNetwork()
        try await scanPorts(device: 77, .popular, [.open(port: 80, guess: "http"), .finished(.done)])
        let count = try await store.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM port_scan") }
        #expect(count == 0)
    }

    @Test func runningScanIsInterruptedOnLaunch() async throws {
        let queue = try DatabaseQueue(configuration: HistoryDatabase.configuration)
        let first = try HistoryStore(writer: queue, now: 1)
        let recorder = ScanRecorder(store: first) { 100 }
        try await recorder.record(.started(interface))
        try await recorder.record(.found(ip(5), mac(5)))
        try await recorder.record(.finished(.done))
        let ports = PortRecorder(store: first, deviceId: 1, profile: .all) { 200 }
        try await ports.start()
        try await ports.record(.open(port: 22, guess: "ssh"))

        let second = try HistoryStore(writer: queue, now: 300)
        let scan = try #require(try await second.writer.read { try HistoryStore.lastPortScan($0, deviceId: 1) })
        #expect(scan.status == .failed && scan.failureCode == "INTERRUPTED" && scan.finishedAt == 300)
        #expect(try await second.writer.read { try HistoryStore.ports($0, deviceId: 1) }.map(\.port) == [22])
    }

    @Test func mergeMovesPorts() async throws {
        // Устройства не встречались в одном скане: их можно объединить.
        try await scanNetwork(found: [5], at: 100)
        try await scanNetwork(found: [6], at: 200)
        try await scanPorts(device: 1, .popular, [.open(port: 22, guess: "ssh"), .finished(.done)])
        try await scanPorts(device: 2, .popular, [.open(port: 22, guess: "ssh"), .open(port: 80, guess: "http"), .finished(.done)], at: 2000)
        let survivor = try #require(try await store.merge(1, 2))
        let result = try await details(survivor)
        #expect(result.ports.map(\.port) == [22, 80])
        let scans = try await store.writer.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM port_scan WHERE deviceId = ?", arguments: [survivor])
        }
        #expect(scans == 2)
    }

    @Test func portsAreRecognitionHints() async throws {
        try await scanNetwork()
        try await scanPorts(.popular, [
            .open(port: 5000, guess: "http-alt"),
            .info(port: 5000, PortDetails(httpStatus: 200, httpServer: "nginx", httpTitle: "HOME-NAS - Synology NAS")),
            .finished(.done),
        ])
        let contents = try await store.writer.read { try HistoryStore.fetchContents($0, networkId: 1) }
        let item = try #require(contents?.snapshot(vendors: store.vendors).item(1))
        #expect(item.recognition?.type == "NAS")
        #expect(item.recognition?.confidence == .high)
    }
}
