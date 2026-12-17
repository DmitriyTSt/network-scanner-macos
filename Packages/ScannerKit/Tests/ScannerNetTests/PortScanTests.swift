import Foundation
import ScannerCore
import Testing
@testable import ScannerNet

/// Скан портов на подставной сети с виртуальным временем.
struct PortScanTests {
    private let network = FakeNetwork()
    private let engine: ScanEngine
    private let interface = NetworkInterface(
        name: "en0", kind: .wifi, supportsARP: true, address: ip(34), mask: IPv4Mask(rawValue: 0xFFFF_FF00)!, gateway: ip(1)
    )
    private let target = ip(10)

    init() {
        engine = ScanEngine { [network] _ in network }
        network.hosts = [ip(10): .init(mac: 10)]
    }

    private func scan(_ profile: PortProfile, cancelAfter: Int? = nil) async -> [PortEvent] {
        let session = engine.startPorts(to: target, mac: mac(10), profile: profile, on: interface)
        var events: [PortEvent] = []
        for await event in session.events {
            events.append(event)
            if let cancelAfter, events.count == cancelAfter { session.cancel() }
        }
        return events
    }

    private func open(_ events: [PortEvent]) -> [UInt16] {
        events.compactMap { if case let .open(port, _) = $0 { port } else { nil } }
    }

    private func details(_ events: [PortEvent]) -> [UInt16: PortDetails] {
        Dictionary(events.compactMap { if case let .info(port, details) = $0 { (port, details) } else { nil } }) { $1 }
    }

    private func lastCounts(_ events: [PortEvent]) -> PortCounts? {
        events.reversed().lazy.compactMap { if case let .progress(progress) = $0 { progress.counts } else { nil } }.first
    }

    private func finished(_ events: [PortEvent]) -> [ScanOutcome] {
        events.compactMap { if case let .finished(outcome) = $0 { outcome } else { nil } }
    }

    private func http(_ text: String) -> FakeTcpServer {
        FakeTcpServer { _ in Array(text.utf8) }
    }

    @Test func popularPortsWithProbes() async {
        network.portReply = { _, port, _ in
            switch port {
            case 22, 80, 443: .open
            case 8080: .silent
            case 9100: .failed
            default: .refused
            }
        }
        network.tcpServer = { [http] _, port in
            port == 80 ? http("HTTP/1.1 401 Unauthorized\r\nServer: httpd\r\nWWW-Authenticate: Basic realm=\"Router\"\r\n\r\n") : nil
        }
        network.tlsCertificate = { _, port in port == 443 ? PortDetails(tlsSubject: "router.local") : nil }

        let events = await scan(.popular)
        #expect(open(events) == [22, 80, 443])
        #expect(events.contains(.open(port: 80, guess: "http")))
        #expect(events.contains(.error(port: 9100)))
        let info = details(events)
        #expect(info[80] == PortDetails(httpStatus: 401, httpServer: "httpd", httpRealm: "Router"))
        #expect(info[443]?.tlsSubject == "router.local")
        #expect(info[22] == nil) // у ssh пробы нет
        #expect(lastCounts(events) == PortCounts(open: 3, closed: 100, timeouts: 1, errors: 1))
        // Тайм-аут повторён один раз.
        #expect(network.portAttempts[8080] == 2)
        #expect(network.portAttempts[22] == 1)
        #expect(network.tcpRequests.first?.request.hasPrefix("GET / HTTP/1.0\r\n") == true)
        #expect(finished(events) == [.done])
        #expect(events.last == .finished(.done))
    }

    @Test func retryMovesTimeoutToItsCounter() async {
        network.portReply = { _, port, attempt in port == 5000 && attempt == 1 ? .silent : port == 5000 ? .refused : .refused }
        let events = await scan(.range(from: 4990, to: 5009))
        #expect(lastCounts(events) == PortCounts(closed: 20))
        #expect(network.portAttempts[5000] == 2)
    }

    @Test func tooManyTimeoutsAreNotRetried() async {
        network.portReply = { _, _, _ in .silent }
        let events = await scan(.range(from: 1, to: 100))
        #expect(lastCounts(events) == PortCounts(timeouts: 100))
        #expect(network.portAttempts.values.allSatisfy { $0 == 1 })
        #expect(events.last == .finished(.done))
    }

    @Test func windowLimitsOpenConnections() async {
        network.portReply = { _, _, _ in .silent }
        let events = await scan(.range(from: 1, to: 1000))
        #expect(network.maxLivePorts == PortTiming.window)
        #expect(lastCounts(events)?.timeouts == 1000)
        // 1000 портов окнами по 128 с тайм-аутом 0,6 с.
        #expect(network.now > 4.5 && network.now < 6.5)
    }

    @Test func silentHostIsUnreachable() async {
        network.hosts = [:]
        let events = await scan(.popular)
        #expect(finished(events) == [.failed(.hostUnreachable)])
        #expect(network.portAttempts.isEmpty)
        #expect(network.now >= 1.5 && network.now < 1.7)
    }

    @Test func hostAnsweringOnlyArpIsScanned() async {
        network.hosts = [ip(10): .init(mac: 10, answersICMP: false)]
        let events = await scan(.range(from: 1, to: 10))
        #expect(events.last == .finished(.done))
        #expect(lastCounts(events)?.closed == 10)
    }

    @Test func busyDescriptorsDoNotLosePorts() async {
        network.portBusy = { $0 < 0.3 }
        let events = await scan(.range(from: 1, to: 300))
        #expect(lastCounts(events)?.checked == 300)
        #expect(network.portAttempts.count == 300)
    }

    @Test func descriptorsNeverFreeEndScan() async {
        network.portBusy = { _ in true }
        let events = await scan(.popular)
        #expect(finished(events) == [.failed(.internalError)])
    }

    @Test func probesAreLimited() async {
        network.portReply = { _, _, _ in .open }
        network.tcpServer = { [http] _, _ in http("HTTP/1.0 200 OK\r\n\r\n") }
        network.tlsCertificate = { _, _ in PortDetails(tlsSubject: "x") }
        let events = await scan(.popular)
        let probes = network.tcpRequests.count + network.tlsStarted.count
        #expect(probes == PortTiming.maxProbes)
        #expect(network.maxLiveProbes <= PortTiming.probeParallel)
        #expect(details(events).count == PortTiming.maxProbes)
        let last = events.reversed().lazy.compactMap { if case let .progress(p) = $0 { p } else { nil } }.first
        #expect(last?.stage == .probes && last?.completed == PortTiming.maxProbes)
    }

    @Test func networkLostKeepsFoundPorts() async {
        network.portReply = { _, port, _ in port == 7 ? .open : .silent }
        network.link = { $0 > 3 ? .lost : .ready }
        let events = await scan(.all)
        #expect(open(events) == [7])
        #expect(finished(events) == [.failed(.networkLost)])
        // Итог проверки отдан перед завершением.
        guard case .progress = events[events.count - 2] else {
            Issue.record("нет итога перед завершением")
            return
        }
        #expect((lastCounts(events)?.checked ?? 0) > 0)
    }

    @Test func cancelEndsOnce() async {
        network.portReply = { _, _, _ in .silent }
        let events = await scan(.all, cancelAfter: 3)
        #expect(finished(events) == [.cancelled])
        #expect(events.last == .finished(.cancelled))
    }
}
