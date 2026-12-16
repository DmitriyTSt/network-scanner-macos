import Foundation
import ScannerCore

/// Параметры скана (docs/scanning.md §8). Время — в секундах.
enum ScanTiming {
    static let step = 0.01
    static let burst = 8
    static let tablePeriod = 0.15
    static let passWait = 1.2
    static let retryPasses = 1
    static let echoWindow = 32
    static let echoTimeout = 1.0
    /// Пауза между запросами узлу со старой записью.
    static let suspectPeriod = 0.5
    static let linkPeriod = 0.5
    static let progressPeriod = 0.3
    /// Сколько ждать, пока освободится очередь отправки, прежде чем пропустить адрес.
    static let busyLimit = 2.0
    static let accessAttempts = 3
    /// Сколько ждать MAC шлюза, если система его не знает.
    static let gatewayWait = 1.0
}

/// Один быстрый скан: ARP-проход, повтор по ненайденным, ICMP RTT. Порядок — как в `nodemcu/src/scanner.cpp`.
final class QuickScan {
    private var interface: NetworkInterface
    private let transport: any ScanTransport
    private let responders: ResponderMemory
    private let emit: (ScanEvent) -> Void

    private var own: Set<IPv4Address> = []
    private var freshness = ArpFreshness(snapshot: [], scanStart: 0, reachableTime: 0)

    private var found: [IPv4Address: MacAddress] = [:]
    /// В порядке обнаружения: так же измеряется RTT.
    private var foundOrder: [IPv4Address] = []
    private var measured: Set<IPv4Address> = []

    /// Узлы, запись о которых сама по себе ничего не доказывает, и время следующего запроса к ним.
    private var suspects: [IPv4Address: (mac: MacAddress, nextProbe: TimeInterval)] = [:]
    private var echoes: [UInt16: (address: IPv4Address, sentAt: TimeInterval)] = [:]
    private var sequence: UInt16 = 0

    private var nextTableRead: TimeInterval = 0
    private var nextLinkCheck: TimeInterval = 0
    private var busySince: TimeInterval?
    private var lastProgress: (stage: ScanProgress.Stage, at: TimeInterval)?

    init(
        interface: NetworkInterface,
        transport: any ScanTransport,
        responders: ResponderMemory,
        emit: @escaping (ScanEvent) -> Void
    ) {
        self.interface = interface
        self.transport = transport
        self.responders = responders
        self.emit = emit
    }

    func run() async throws {
        guard let subnet = interface.subnet else { throw ScanFailure.subnetUnsupported }
        try await checkAccess()
        own = transport.ownAddresses().union([interface.address])
        interface.gatewayMAC = try await gatewayMAC()
        emit(.started(interface))

        freshness = ArpFreshness(
            snapshot: try transport.arpEntries(),
            scanStart: transport.wallClock,
            reachableTime: transport.reachableTime
        )
        nextLinkCheck = transport.now + ScanTiming.linkPeriod

        let hosts = (0..<subnet.hostCount).map(subnet.host(at:)).filter { !own.contains($0) }
        try await pass(hosts, stage: .discovery)
        for _ in 0..<ScanTiming.retryPasses {
            let missing = hosts.filter { found[$0] == nil }
            if missing.isEmpty { break }
            try await pass(missing, stage: .discoveryRetry)
        }
        try await measureRTT()
    }

    /// Первое обращение к сети показывает системный диалог. До согласия скан не начинается:
    /// иначе он закончился бы пустым списком.
    private func checkAccess() async throws {
        for attempt in 1...ScanTiming.accessAttempts {
            try Task.checkCancellation()
            switch transport.linkStatus() {
            case .ready: return
            case .lost: throw ScanFailure.networkLost
            case .denied where attempt == ScanTiming.accessAttempts: throw ScanFailure.localNetworkDenied
            case .denied: await transport.sleep(0.3)
            }
        }
    }

    /// По MAC шлюза сеть узнаётся в истории (docs/requirements.md §4), поэтому он нужен до начала скана.
    /// Шлюз не ответил — скан идёт без него.
    private func gatewayMAC() async throws -> MacAddress? {
        if let mac = interface.gatewayMAC { return mac }
        guard let gateway = interface.gateway, interface.subnet?.contains(gateway) == true, !own.contains(gateway) else {
            return nil
        }
        let deadline = transport.now + ScanTiming.gatewayWait
        var sent = false
        while true {
            try Task.checkCancellation()
            if let mac = try transport.arpEntries().first(where: { $0.address == gateway })?.mac { return mac }
            guard transport.now < deadline else { return nil }
            if !sent { sent = transport.sendDiscovery(to: gateway) != .busy }
            await transport.sleep(0.05)
        }
    }

    // MARK: - Этапы

    /// Отправляет запрос каждому адресу и ждёт ответы.
    private func pass(_ hosts: [IPv4Address], stage: ScanProgress.Stage) async throws {
        var index = 0
        while index < hosts.count {
            try tick()
            var sent = 0
            while index < hosts.count, sent < ScanTiming.burst {
                if found[hosts[index]] != nil {
                    index += 1
                    continue
                }
                if transport.sendDiscovery(to: hosts[index]) == .busy, !isBusyTooLong() { break }
                busySince = nil
                index += 1
                sent += 1
            }
            progress(stage, index, hosts.count, force: index == hosts.count)
            await transport.sleep(ScanTiming.step)
        }
        let deadline = transport.now + ScanTiming.passWait
        while transport.now < deadline {
            try tick()
            await transport.sleep(ScanTiming.step)
        }
        nextTableRead = 0
        try tick()
    }

    private func measureRTT() async throws {
        var next = 0
        var waiting: [IPv4Address: TimeInterval] = [:]
        progress(.rtt, 0, foundOrder.count, force: true)
        while true {
            try tick()
            waiting = waiting.filter { !measured.contains($0.key) && transport.now < $0.value }
            while next < foundOrder.count, waiting.count < ScanTiming.echoWindow {
                let address = foundOrder[next]
                if !measured.contains(address) {
                    let result = sendEcho(to: address)
                    if result == .sent { waiting[address] = transport.now + ScanTiming.echoTimeout }
                    if result == .busy, !isBusyTooLong() { break }
                }
                busySince = nil
                next += 1
            }
            progress(.rtt, next - waiting.count, foundOrder.count)
            if waiting.isEmpty, next == foundOrder.count { break }
            await transport.sleep(ScanTiming.step)
        }
        progress(.rtt, foundOrder.count, foundOrder.count, force: true)
    }

    // MARK: - Общий шаг

    private func tick() throws {
        try Task.checkCancellation()
        let now = transport.now
        if now >= nextLinkCheck {
            nextLinkCheck = now + ScanTiming.linkPeriod
            switch transport.linkStatus() {
            case .ready: break
            case .denied: throw ScanFailure.localNetworkDenied
            case .lost: throw ScanFailure.networkLost
            }
        }
        if now >= nextTableRead {
            nextTableRead = now + ScanTiming.tablePeriod
            try readTable()
            for address in transport.receiveRefusals() { confirm(address) }
        }
        receiveEchoes()
        probeSuspects()
    }

    private func readTable() throws {
        let wallClock = transport.wallClock
        for entry in try transport.arpEntries() {
            guard let mac = entry.mac, found[entry.address] == nil, isCandidate(entry.address, mac) else { continue }
            switch freshness.verdict(for: entry, now: wallClock) {
            case .confirmed:
                add(entry.address, mac)
            case .recent where !responders.contains(mac):
                // Узел отвечает только на ARP, а переспрашивать его система пока не станет.
                add(entry.address, mac)
            case .recent, .stale:
                if suspects[entry.address]?.mac != mac { suspects[entry.address] = (mac, 0) }
            }
        }
    }

    private func isCandidate(_ address: IPv4Address, _ mac: MacAddress) -> Bool {
        interface.subnet?.contains(address) == true && !own.contains(address) && !mac.isMulticast
    }

    private func add(_ address: IPv4Address, _ mac: MacAddress) {
        guard found[address] == nil else { return }
        found[address] = mac
        foundOrder.append(address)
        suspects[address] = nil
        emit(.found(address, mac))
    }

    /// Узел ответил сам: он в сети, какой бы старой ни была запись.
    private func confirm(_ address: IPv4Address) {
        if let suspect = suspects[address] { add(address, suspect.mac) }
        if let mac = found[address] { responders.insert(mac) }
    }

    /// Запросы повторяются до конца скана: телефон в режиме сна отвечает не сразу и не на каждый.
    private func probeSuspects() {
        let now = transport.now
        for (address, suspect) in suspects.filter({ $0.value.nextProbe <= now }).prefix(ScanTiming.burst) {
            guard sendEcho(to: address) != .busy else { return }
            transport.sendRefusalProbe(to: address)
            suspects[address] = (suspect.mac, now + ScanTiming.suspectPeriod)
        }
    }

    private func sendEcho(to address: IPv4Address) -> SendResult {
        sequence &+= 1
        let sentAt = transport.now
        let result = transport.sendEcho(to: address, sequence: sequence)
        if result == .sent { echoes[sequence] = (address, sentAt) }
        return result
    }

    private func receiveEchoes() {
        for reply in transport.receiveEchoes() {
            guard let echo = echoes[reply.sequence], echo.address == reply.address else { continue }
            echoes[reply.sequence] = nil
            confirm(reply.address)
            guard let mac = found[reply.address], measured.insert(reply.address).inserted else { continue }
            emit(.info(reply.address, mac, .icmp(rtt: max(0, reply.receivedAt - echo.sentAt) * 1000)))
        }
    }

    /// Очередь отправки обычно освобождается за миллисекунды. Если нет — адрес пропускается, чтобы скан закончился.
    private func isBusyTooLong() -> Bool {
        let since = busySince ?? transport.now
        busySince = since
        return transport.now - since > ScanTiming.busyLimit
    }

    private func progress(_ stage: ScanProgress.Stage, _ completed: Int, _ total: Int, force: Bool = false) {
        let now = transport.now
        if !force, let last = lastProgress, last.stage == stage, now - last.at < ScanTiming.progressPeriod { return }
        lastProgress = (stage, now)
        emit(.progress(ScanProgress(stage: stage, completed: completed, total: total)))
    }
}
