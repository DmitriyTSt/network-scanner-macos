import Foundation
import ScannerCore
import Synchronization
import Testing
@testable import ScannerNet

/// Подставная сеть 192.168.1.0/24 с виртуальным временем. Ведёт себя как macOS по замерам docs/scanning.md §10:
/// на адрес со свежей записью новый ARP-запрос не уходит.
private final class FakeNetwork: ScanTransport, @unchecked Sendable {
    struct Host {
        var mac: UInt8
        var answersARP = true
        var answersICMP = true
        var refusesUDP = false
    }

    static let epoch = 1_700_000_000

    var hosts: [IPv4Address: Host] = [:]
    var table: [IPv4Address: ArpEntry] = [:]
    var link: (TimeInterval) -> LinkStatus = { _ in .ready }
    var own: Set<IPv4Address> = []
    /// Вызывается на каждом шаге виртуального времени.
    var onTick: (TimeInterval) -> Void = { _ in }
    var sendResult: (TimeInterval) -> SendResult = { _ in .sent }
    var readFails = false

    private(set) var discoveries: [IPv4Address] = []
    private(set) var now: TimeInterval = 0
    private var answers: [(at: TimeInterval, address: IPv4Address)] = []
    private var echoReplies: [EchoReply] = []
    private var refusals: [IPv4Address] = []

    var wallClock: Int { Self.epoch + Int(now) }
    let reachableTime = 120

    func sleep(_ seconds: TimeInterval) async {
        now += seconds
        onTick(now)
        await Task.yield()
    }

    /// Между сканами.
    func advance(_ seconds: TimeInterval) {
        now += seconds
        discoveries = []
    }

    func linkStatus() -> LinkStatus { link(now) }
    func ownAddresses() -> Set<IPv4Address> { own }

    func arpEntries() throws -> [ArpEntry] {
        if readFails { throw ArpTable.ReadError() }
        for answer in answers where answer.at <= now {
            guard let host = hosts[answer.address] else { continue }
            table[answer.address] = ArpEntry(address: answer.address, mac: mac(host.mac), confirmedAt: wallClock)
        }
        answers.removeAll { $0.at <= now }
        return Array(table.values)
    }

    func sendDiscovery(to address: IPv4Address) -> SendResult {
        let result = sendResult(now)
        guard result == .sent else { return result }
        discoveries.append(address)
        resolve(address)
        return .sent
    }

    func sendEcho(to address: IPv4Address, sequence: UInt16) -> SendResult {
        resolve(address)
        if hosts[address]?.answersICMP == true {
            echoReplies.append(EchoReply(address: address, sequence: sequence, receivedAt: now + 0.004))
        }
        // Чужой ответ с нашим номером: адрес не совпадает.
        echoReplies.append(EchoReply(address: IPv4Address("192.168.1.250")!, sequence: sequence, receivedAt: now))
        return .sent
    }

    func sendRefusalProbe(to address: IPv4Address) {
        if hosts[address]?.refusesUDP == true { refusals.append(address) }
    }

    func receiveEchoes() -> [EchoReply] {
        defer { echoReplies = [] }
        return echoReplies
    }

    func receiveRefusals() -> [IPv4Address] {
        defer { refusals = [] }
        return refusals
    }

    private func resolve(_ address: IPv4Address) {
        if let confirmedAt = table[address]?.confirmedAt, wallClock - confirmedAt < reachableTime { return }
        if hosts[address]?.answersARP == true { answers.append((now + 0.05, address)) }
    }
}

private func mac(_ last: UInt8) -> MacAddress { MacAddress(bytes: [0x00, 0x11, 0x22, 0x33, 0x44, last])! }
private func ip(_ last: Int) -> IPv4Address { IPv4Address("192.168.1.\(last)")! }

struct ScanEngineTests {
    private let network = FakeNetwork()
    private let engine: ScanEngine

    init() {
        engine = ScanEngine { [network] _ in network }
    }

    private func interface(prefix: UInt32 = 24, gatewayMAC: MacAddress? = mac(1)) -> NetworkInterface {
        NetworkInterface(
            name: "en0", kind: .wifi, supportsARP: true, address: ip(34),
            mask: IPv4Mask(rawValue: ~UInt32(0) << (32 - prefix))!, gateway: ip(1), gatewayMAC: gatewayMAC
        )
    }

    private func scan(prefix: UInt32 = 24) async -> [ScanEvent] {
        var events: [ScanEvent] = []
        for await event in engine.start(on: interface(prefix: prefix)).events { events.append(event) }
        return events
    }

    private func found(_ events: [ScanEvent]) -> Set<IPv4Address> {
        Set(events.compactMap { if case let .found(address, _) = $0 { address } else { nil } })
    }

    private func outcomes(_ events: [ScanEvent]) -> [ScanOutcome] {
        events.compactMap { if case let .finished(outcome) = $0 { outcome } else { nil } }
    }

    private func old(_ last: Int, mac value: UInt8, age: Int) {
        network.table[ip(last)] = ArpEntry(address: ip(last), mac: mac(value), confirmedAt: FakeNetwork.epoch - age)
    }

    // MARK: - MAC шлюза

    private func started(gatewayMAC: MacAddress?) async -> NetworkInterface? {
        var events: [ScanEvent] = []
        for await event in engine.start(on: interface(gatewayMAC: gatewayMAC)).events { events.append(event) }
        #expect(outcomes(events) == [.done])
        guard case let .started(interface) = events.first else { return nil }
        return interface
    }

    @Test func knownGatewayIsNotAsked() async {
        network.hosts = [ip(1): .init(mac: 1)]
        #expect(await started(gatewayMAC: mac(1))?.gatewayMAC == mac(1))
        #expect(network.discoveries.count { $0 == ip(1) } == 1)
    }

    @Test func unknownGatewayIsResolvedBeforeStart() async {
        network.hosts = [ip(1): .init(mac: 1)]
        #expect(await started(gatewayMAC: nil)?.gatewayMAC == mac(1))
        // Найденный до начала скана шлюз всё равно попадает в список.
        #expect(found(await scan()) == [ip(1)])
    }

    @Test func gatewayIsTakenFromTable() async {
        old(1, mac: 1, age: 600)
        #expect(await started(gatewayMAC: nil)?.gatewayMAC == mac(1))
    }

    @Test func silentGatewayDoesNotStopScan() async {
        let interface = await started(gatewayMAC: nil)
        #expect(interface != nil && interface?.gatewayMAC == nil)
        #expect(network.now < 7)
    }

    // MARK: - Обнаружение

    @Test func findsHostsAndMeasuresRTT() async throws {
        network.hosts = [ip(1): .init(mac: 1), ip(200): .init(mac: 2, answersICMP: false)]
        let events = await scan()

        #expect(events.first == .started(interface()))
        #expect(found(events) == [ip(1), ip(200)])
        #expect(outcomes(events) == [.done] && events.last == .finished(.done))
        let infos = events.compactMap { event -> (IPv4Address, Double)? in
            if case let .info(address, _, .icmp(rtt)) = event { (address, rtt) } else { nil }
        }
        #expect(infos.map(\.0) == [ip(1)])
        #expect(try #require(infos.first).1 > 3.9 && infos[0].1 < 4.1)
        #expect(network.now < 5)
    }

    @Test func reportsDevicesBeforeFirstPassEnds() async throws {
        network.hosts = [ip(1): .init(mac: 1)]
        let events = await scan()
        let foundAt = try #require(events.firstIndex(of: .found(ip(1), mac(1))))
        let passEnd = try #require(events.firstIndex(of: .progress(.init(stage: .discovery, completed: 253, total: 253))))
        #expect(foundAt < passEnd)
    }

    @Test func retriesOnlyMissingHosts() async {
        network.hosts = [ip(1): .init(mac: 1), ip(2): .init(mac: 2)]
        _ = await scan()
        let counts = Dictionary(grouping: network.discoveries, by: \.self).mapValues(\.count)
        #expect(counts[ip(1)] == 1 && counts[ip(2)] == 1)
        #expect(counts[ip(3)] == 2)
        #expect(counts[ip(34)] == nil && counts[ip(255)] == nil && counts.count == 253)
    }

    @Test func skipsOwnMulticastAndForeignEntries() async {
        network.own = [ip(34), ip(35)]
        network.hosts = [ip(35): .init(mac: 5)]
        old(35, mac: 5, age: 10)
        for address in [ip(255), ip(0), IPv4Address("224.0.0.251")!] {
            network.table[address] = ArpEntry(address: address, mac: mac(9), confirmedAt: FakeNetwork.epoch)
        }
        network.table[ip(60)] = ArpEntry(
            address: ip(60), mac: MacAddress(bytes: [0x01, 0, 0x5E, 0, 0, 1]), confirmedAt: FakeNetwork.epoch
        )
        #expect(found(await scan()).isEmpty)
    }

    @Test func fullQueueDoesNotLoseAddresses() async {
        network.hosts = [ip(1): .init(mac: 1), ip(250): .init(mac: 2)]
        network.sendResult = { Int($0 * 100) % 3 == 0 ? .sent : .busy }
        #expect(found(await scan()) == [ip(1), ip(250)])
        #expect(Set(network.discoveries).count == 253)
    }

    @Test func scanEndsWhenSendingNeverWorks() async {
        network.sendResult = { _ in .busy }
        #expect(outcomes(await scan(prefix: 29)) == [.done])
        network.sendResult = { _ in .rejected }
        #expect(outcomes(await scan()) == [.done])
    }

    // MARK: - Старые записи

    @Test func staleEntryNeedsReply() async {
        old(50, mac: 50, age: 600)
        old(51, mac: 51, age: 600)
        old(52, mac: 52, age: 600)
        network.hosts = [
            ip(51): .init(mac: 51, answersARP: false),
            ip(52): .init(mac: 52, answersARP: false, answersICMP: false, refusesUDP: true),
        ]
        #expect(found(await scan()) == [ip(51), ip(52)])
    }

    /// Телефон отвечал, а перед повторным сканом ушёл: запись ещё свежая, но найденным он не считается.
    @Test func departedDeviceDisappearsAtOnce() async {
        network.hosts = [ip(1): .init(mac: 1), ip(20): .init(mac: 20)]
        #expect(found(await scan()) == [ip(1), ip(20)])
        network.hosts[ip(20)] = nil
        network.advance(5)
        #expect(found(await scan()) == [ip(1)])
    }

    /// Включённый узел, который отвечает только на ARP, не пропадает ни при каком промежутке между сканами.
    @Test(arguments: [0, 30, 110, 130, 170, 600])
    func silentDeviceStays(pause: Int) async {
        network.hosts = [ip(30): .init(mac: 30, answersICMP: false)]
        #expect(found(await scan()) == [ip(30)])
        network.advance(TimeInterval(pause))
        #expect(found(await scan()) == [ip(30)])
    }

    // MARK: - Завершения

    /// Запускает скан и вмешивается в него через полсекунды виртуального времени.
    private func scan(interfering action: @escaping @Sendable (ScanSession) -> Void) async -> [ScanEvent] {
        let current = Mutex<ScanSession?>(nil)
        network.onTick = { time in
            guard time > 0.5 else { return }
            // Виртуальный скан быстрее настоящего: ждём, пока тест получит объект сеанса.
            while true {
                if let session = current.withLock({ $0 }) { return action(session) }
                usleep(100)
            }
        }
        let session = engine.start(on: interface())
        current.withLock { $0 = session }
        var events: [ScanEvent] = []
        for await event in session.events { events.append(event) }
        return events
    }

    @Test func cancelKeepsFoundDevices() async {
        network.hosts = [ip(1): .init(mac: 1)]
        let events = await scan { $0.cancel() }
        #expect(found(events) == [ip(1)])
        #expect(outcomes(events) == [.cancelled] && events.last == .finished(.cancelled))
        #expect(network.now < 0.6)
    }

    @Test func interruptionReportsItsReason() async {
        network.hosts = [ip(1): .init(mac: 1)]
        let events = await scan {
            $0.interrupt(.networkLost)
            $0.cancel()
        }
        #expect(found(events) == [ip(1)])
        #expect(outcomes(events) == [.failed(.networkLost)])
    }

    @Test func lostLinkStopsScanWithPartialResult() async {
        network.hosts = [ip(1): .init(mac: 1)]
        network.link = { $0 < 1 ? .ready : .lost }
        let events = await scan()
        #expect(found(events) == [ip(1)])
        #expect(outcomes(events) == [.failed(.networkLost)])
    }

    @Test func deniedAccessFailsBeforeStart() async {
        network.link = { _ in .denied }
        let events = await scan()
        #expect(events == [.finished(.failed(.localNetworkDenied))])
        #expect(network.discoveries.isEmpty)
    }

    @Test func accessRevokedDuringScan() async {
        network.link = { $0 < 1 ? .ready : .denied }
        let events = await scan()
        #expect(events.first == .started(interface()))
        #expect(outcomes(events) == [.failed(.localNetworkDenied)])
    }

    @Test func invalidSubnets() async {
        #expect(await scan(prefix: 19) == [.finished(.failed(.subnetTooLarge))])
        #expect(await scan(prefix: 31) == [.finished(.failed(.subnetUnsupported))])
    }

    @Test func missingInterfaceAndUnexpectedErrors() async {
        let missing = ScanEngine { _ in throw ScanFailure.noNetwork }
        var events: [ScanEvent] = []
        for await event in missing.start(on: interface()).events { events.append(event) }
        #expect(events == [.finished(.failed(.noNetwork))])

        network.readFails = true
        #expect(outcomes(await scan()) == [.failed(.internalError)])
    }
}
