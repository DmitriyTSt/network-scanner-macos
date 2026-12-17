import Foundation
import ScannerCore

/// Параметры скана портов (docs/scanning.md §8). Время — в секундах.
enum PortTiming {
    static let window = 128
    static let timeout = 0.6
    /// Сколько тайм-аутов повторяется в конце. Больше — узел, скорее всего, молча отбрасывает соединения.
    static let retryMax = 64
    static let hostRounds = 3
    static let hostWait = 0.5
    static let maxProbes = 32
    static let probeParallel = 4
    static let progressPeriod = 0.3
    /// Сколько ждать свободного дескриптора, прежде чем сдаться.
    static let busyLimit = 5.0
}

/// TCP connect scan одного узла. Порядок — как в `nodemcu/src/port_scan.cpp`:
/// проверка узла, окно неблокирующих `connect`, один повтор тайм-аутов, HTTP- и TLS-пробы открытых портов.
final class PortScan {
    private struct Slot {
        let port: UInt16
        let connection: any TcpConnection
        let startedAt: TimeInterval
    }

    private enum Probe {
        case http(HttpFetch<HttpHead>)
        case tls(any TlsProbe, startedAt: TimeInterval)
    }

    private struct Candidate {
        let port: UInt16
        let probe: PortTable.Probe
    }

    private let address: IPv4Address
    private let mac: MacAddress?
    private let profile: PortProfile
    private let transport: any ScanTransport
    private let responders: ResponderMemory
    private let emit: (PortEvent) -> Void

    private var counts = PortCounts()
    private var nextIndex = 0
    private var slots: [Slot] = []
    private var retry: [UInt16] = []
    private var retryOverflow = false
    private var retrying = false
    private var retryIndex = 0
    private var busySince: TimeInterval?
    private var candidates: [Candidate] = []
    private var stage = PortProgress.Stage.ports
    private var stageCompleted = 0
    private var lastProgress: TimeInterval = -.infinity
    private var nextLinkCheck: TimeInterval = 0

    init(
        address: IPv4Address, mac: MacAddress?, profile: PortProfile, transport: any ScanTransport,
        responders: ResponderMemory, emit: @escaping (PortEvent) -> Void
    ) {
        self.address = address
        self.mac = mac
        self.profile = profile
        self.transport = transport
        self.responders = responders
        self.emit = emit
    }

    func run() async throws {
        do {
            try await transport.checkAccess()
            nextLinkCheck = transport.now + ScanTiming.linkPeriod
            try await checkHost()
            try await scanPorts()
            try await probeServices()
        } catch {
            // Итог проверки нужен и отменённому, и прерванному скану.
            progress(force: true)
            throw error
        }
    }

    // MARK: - Проверка узла

    /// Без ответа на ARP система не отправит ни одного SYN. Узел жив, если ответил сейчас или его ARP-запись свежая,
    /// а сам он отвечать не умеет (docs/scanning.md §4.1).
    private func checkHost() async throws {
        let freshness = ArpFreshness(
            snapshot: (try? transport.arpEntries()) ?? [], scanStart: transport.wallClock,
            reachableTime: transport.reachableTime
        )
        let deadline = transport.now + Double(PortTiming.hostRounds) * PortTiming.hostWait
        var rounds = 0
        var nextRound = transport.now
        var nextTable = transport.now
        while true {
            try tick()
            if rounds < PortTiming.hostRounds, transport.now >= nextRound {
                rounds += 1
                nextRound += PortTiming.hostWait
                _ = transport.sendDiscovery(to: address)
                _ = transport.sendEcho(to: address, sequence: UInt16(rounds))
                transport.sendRefusalProbe(to: address)
            }
            if transport.receiveEchoes().contains(where: { $0.address == address }) {
                if let mac { responders.insert(mac) }
                return
            }
            if transport.receiveRefusals().contains(address) {
                if let mac { responders.insert(mac) }
                return
            }
            if transport.now >= nextTable {
                nextTable = transport.now + ScanTiming.tablePeriod
                if let entry = try? transport.arpEntries().first(where: { $0.address == address }) {
                    switch freshness.verdict(for: entry, now: transport.wallClock) {
                    case .confirmed: return
                    case .recent where entry.mac.map(responders.contains) != true: return
                    case .recent, .stale: break
                    }
                }
            }
            if transport.now >= deadline { throw ScanFailure.hostUnreachable }
            await transport.sleep(ScanTiming.step)
        }
    }

    // MARK: - Порты

    private func scanPorts() async throws {
        stage = .ports
        progress(force: true)
        while true {
            try tick()
            collect()
            try launch()
            stageCompleted = counts.checked
            progress()
            if portsLeft == 0, slots.isEmpty {
                guard !retrying, !retry.isEmpty, !retryOverflow else { break }
                retrying = true
                retryIndex = 0
                continue
            }
            await transport.sleep(ScanTiming.step)
        }
        progress(force: true)
    }

    private var portsLeft: Int {
        retrying ? retry.count - retryIndex : profile.total - nextIndex
    }

    private func nextPort() -> UInt16 {
        retrying ? retry[retryIndex] : profile.port(at: nextIndex)
    }

    private func advance() {
        if retrying { retryIndex += 1 } else { nextIndex += 1 }
    }

    /// Итог законченных соединений. Повтор: тайм-аут уже посчитан, ответ переводит порт в свой счётчик.
    private func collect() {
        let now = transport.now
        slots.removeAll { slot in
            switch slot.connection.connectState() {
            case .pending:
                guard now - slot.startedAt >= PortTiming.timeout else { return false }
                timedOut(slot.port)
            case .connected: opened(slot.port)
            case .refused: closed()
            case .failed: failed(slot.port)
            }
            return true
        }
    }

    private func launch() throws {
        let now = transport.now
        while slots.count < PortTiming.window, portsLeft > 0 {
            let port = nextPort()
            switch transport.openPort(port, at: address) {
            case let .connecting(connection):
                slots.append(Slot(port: port, connection: connection, startedAt: now))
            case .refused:
                closed()
            case .failed:
                failed(port)
            case .busy:
                // Тот же порт на следующем шаге.
                let since = busySince ?? now
                busySince = since
                if now - since >= PortTiming.busyLimit { throw ScanFailure.internalError }
                return
            }
            busySince = nil
            advance()
        }
    }

    private func opened(_ port: UInt16) {
        recovered()
        counts.open += 1
        let entry = PortTable.find(port)
        emit(.open(port: port, guess: entry?.guess))
        if let entry, entry.probe != .none, candidates.count < PortTiming.maxProbes {
            candidates.append(Candidate(port: port, probe: entry.probe))
        }
    }

    private func closed() {
        recovered()
        counts.closed += 1
    }

    private func failed(_ port: UInt16) {
        recovered()
        counts.errors += 1
        emit(.error(port: port))
    }

    private func timedOut(_ port: UInt16) {
        guard !retrying else { return }
        counts.timeouts += 1
        if retry.count < PortTiming.retryMax {
            retry.append(port)
        } else {
            retryOverflow = true
        }
    }

    private func recovered() {
        if retrying { counts.timeouts -= 1 }
    }

    // MARK: - Пробы

    /// HTTP и TLS на открытых портах таблицы, не больше `probeParallel` одновременно.
    private func probeServices() async throws {
        guard !candidates.isEmpty else { return }
        stage = .probes
        stageCompleted = 0
        progress(force: true)
        var next = 0
        var active: [(candidate: Candidate, probe: Probe)] = []
        while true {
            try tick()
            while active.count < PortTiming.probeParallel, next < candidates.count {
                let candidate = candidates[next]
                next += 1
                if let probe = start(candidate) {
                    active.append((candidate, probe))
                } else {
                    stageCompleted += 1 // порт перестал отвечать между сканом и пробой
                }
            }
            let now = transport.now
            active.removeAll { item in
                guard let result = poll(item.probe, now: now) else { return false }
                stageCompleted += 1
                if let details = result { emit(.info(port: item.candidate.port, details)) }
                return true
            }
            progress()
            if active.isEmpty, next >= candidates.count { break }
            await transport.sleep(ScanTiming.step)
        }
        progress(force: true)
    }

    private func start(_ candidate: Candidate) -> Probe? {
        switch candidate.probe {
        case .http:
            guard let url = HttpURL("http://\(address):\(candidate.port)/") else { return nil }
            return HttpFetch(
                entry: 0, url: url, request: HttpFetch<HttpHead>.request(url), sink: HttpHead(), transport: transport
            ).map(Probe.http)
        case .tls:
            return transport.startTLS(to: address, port: candidate.port).map { .tls($0, startedAt: transport.now) }
        case .none:
            return nil
        }
    }

    /// `nil` — проба ещё идёт; внутри — сведения или `nil`, если ответ ничего не дал.
    private func poll(_ probe: Probe, now: TimeInterval) -> PortDetails?? {
        switch probe {
        case let .http(fetch):
            guard fetch.step(now: now) else { return nil }
            var head = fetch.sink
            head.finish()
            return .some(PortDetails.http(head))
        case let .tls(tls, startedAt):
            if let result = tls.result() { return .some(result) }
            return now - startedAt > ScanTiming.httpTotal ? .some(nil) : nil
        }
    }

    // MARK: - Общее

    private func tick() throws {
        try Task.checkCancellation()
        if transport.now >= nextLinkCheck {
            nextLinkCheck = transport.now + ScanTiming.linkPeriod
            try transport.checkLink()
        }
    }

    private func progress(force: Bool = false) {
        let now = transport.now
        guard force || now - lastProgress >= PortTiming.progressPeriod else { return }
        lastProgress = now
        let total = stage == .ports ? profile.total : candidates.count
        emit(.progress(PortProgress(stage: stage, completed: min(stageCompleted, total), total: total, counts: counts)))
    }
}
