import Foundation
import ScannerCore
import Testing
@testable import ScannerNet

struct PingTests {
    private let network = FakeNetwork()
    private let engine: ScanEngine
    private let interface = NetworkInterface(
        name: "en0", kind: .wifi, supportsARP: true, address: ip(34), mask: IPv4Mask(rawValue: 0xFFFF_FF00)!, gateway: ip(1)
    )

    init() {
        engine = ScanEngine { [network] _ in network }
        network.hosts = [ip(1): .init(mac: 1)]
    }

    private func ping(_ address: IPv4Address = ip(1)) async -> [PingEvent] {
        var events: [PingEvent] = []
        for await event in engine.startPing(to: address, on: interface).events { events.append(event) }
        return events
    }

    private func samples(_ events: [PingEvent]) -> [PingSample] {
        events.compactMap { if case let .sample(sample) = $0 { sample } else { nil } }
    }

    private func answered(_ events: [PingEvent]) -> [Bool] { samples(events).map { $0.rtt != nil } }

    @Test func fourRepliesOneSecondApart() async {
        let events = await ping()
        #expect(samples(events).map(\.number) == [1, 2, 3, 4])
        #expect(samples(events).allSatisfy { abs(($0.rtt ?? 0) - 4) < 0.1 })
        #expect(events.count == 5 && events.last == .finished(.done))
        #expect(network.echoes.map(\.sequence) == [1, 2, 3, 4])
        for (index, echo) in network.echoes.enumerated() { #expect(abs(echo.at - Double(index)) < 0.02) }
        // После последнего ответа ждать больше нечего.
        #expect(network.now < 3.1)
    }

    /// Подставная сеть вдобавок шлёт ответ с тем же номером с чужого адреса.
    @Test func missingHostLosesEverything() async {
        let events = await ping(ip(77))
        #expect(answered(events) == [false, false, false, false] && events.last == .finished(.done))
        #expect(network.now > 3.9 && network.now < 4.1)
    }

    @Test func singleLossDoesNotShiftOthers() async {
        network.echoDelay = { $0 == 2 ? nil : 0.004 }
        #expect(answered(await ping()) == [true, false, true, true])
    }

    @Test func lateReplyIsLost() async {
        network.echoDelay = { $0 == 1 ? 1.5 : 0.004 }
        #expect(answered(await ping()) == [false, true, true, true])
    }

    @Test func slowReplyKeepsItsTime() async throws {
        network.echoDelay = { _ in 0.8 }
        let first = try #require(samples(await ping()).first?.rtt)
        #expect(abs(first - 800) < 0.1)
    }

    @Test func fullQueueIsRetried() async {
        network.echoResult = { $0 < 0.2 ? .busy : .sent }
        #expect(answered(await ping()) == [true, true, true, true])
        network.echoResult = { _ in .busy }
        #expect(answered(await ping()) == [false, false, false, false])
    }

    @Test func rejectedPacketIsLost() async {
        network.echoResult = { _ in .rejected }
        let events = await ping()
        #expect(answered(events) == [false, false, false, false] && events.last == .finished(.done))
    }

    @Test func deniedAccessSendsNothing() async {
        network.link = { _ in .denied }
        #expect(await ping() == [.finished(.failed(.localNetworkDenied))])
        #expect(network.echoes.isEmpty)
    }

    @Test func lostNetworkKeepsSamples() async {
        network.link = { $0 < 1.4 ? .ready : .lost }
        let events = await ping()
        #expect(answered(events) == [true, true])
        #expect(events.last == .finished(.failed(.networkLost)))
    }

    /// Настоящие часы: отмена должна сработать сразу, не дожидаясь тайм-аута.
    @Test func cancelFinishesAtOnce() async {
        let slow = RealTimeNetwork()
        let session = ScanEngine { _ in slow }.startPing(to: ip(77), on: interface)
        let started = Date.now
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            session.cancel()
        }
        var events: [PingEvent] = []
        for await event in session.events { events.append(event) }
        #expect(events == [.finished(.cancelled)])
        #expect(Date.now.timeIntervalSince(started) < 0.8)
    }
}

/// Пустая сеть в настоящем времени.
private final class RealTimeNetwork: ScanTransport, @unchecked Sendable {
    var now: TimeInterval { MonotonicTime.now }
    let wallClock = 0
    let reachableTime = 120
    func sleep(_ seconds: TimeInterval) async { try? await Task.sleep(for: .seconds(seconds)) }
    func linkStatus() -> LinkStatus { .ready }
    func ownAddresses() -> Set<IPv4Address> { [] }
    func arpEntries() throws -> [ArpEntry] { [] }
    func sendDiscovery(to address: IPv4Address) -> SendResult { .sent }
    func sendEcho(to address: IPv4Address, sequence: UInt16) -> SendResult { .sent }
    func sendRefusalProbe(to address: IPv4Address) {}
    func receiveEchoes() -> [EchoReply] { [] }
    func receiveRefusals() -> [IPv4Address] { [] }
    func openUDP(mdnsGroup: Bool) throws -> any UdpChannel { throw Socket.OpenError() }
    func connectTCP(to address: IPv4Address, port: UInt16) -> (any TcpConnection)? { nil }
    func openPort(_ port: UInt16, at address: IPv4Address) -> PortAttempt { .failed }
    func startTLS(to address: IPv4Address, port: UInt16) -> (any TlsProbe)? { nil }
}
