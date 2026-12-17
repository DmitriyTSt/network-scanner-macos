import Foundation
import ScannerCore

/// Параметры скана (docs/scanning.md §8). Время — в секундах.
enum ScanTiming {
    static let step = 0.01
    static let burst = 8
    static let tablePeriod = 0.15
    static let passWait = 1.2
    static let quickRetryPasses = 1
    static let echoWindow = 32
    static let echoTimeout = 1.0
    /// Пауза между запросами узлу со старой записью.
    static let suspectPeriod = 0.5
    static let linkPeriod = 0.5
    static let progressPeriod = 0.3
    /// Сколько ждать, пока освободится очередь отправки, прежде чем пропустить адрес.
    static let busyLimit = 2.0
    /// Сколько ждать MAC шлюза, если система его не знает.
    static let gatewayWait = 1.0

    // Полный режим.
    static let fullRetryPasses = 3
    /// Пауза перед каждым повтором: спящие устройства успевают проснуться.
    static let fullRetryPause = 2.0
    static let maxKnownDevices = 32
    static let wakeRounds = 5
    static let wakeInterval = 0.5
    static let wakeWait = 1.2

    // Имена.
    static let dnsWindow = 16
    static let dnsTimeout = 1.0
    static let mdnsCollect = 3.5
    static let mdnsSecondQuery = 1.2
    /// Сколько ещё ждать адресных ответов mDNS после окна приёма.
    static let mdnsExtra = 4.0
    static let mdnsUnicastWindow = 4
    static let mdnsUnicastTimeout = 0.7
    static let mdnsMaxTypes = 64
    static let mdnsQuestionsPerPacket = 10
    static let netbiosWindow = 32
    static let netbiosTimeout = 1.0

    // SSDP, UPnP, WS-Discovery.
    static let ssdpCollect = 3.0
    static let ssdpRepeat = 0.5
    static let wsdPort: UInt16 = 3702
    static let wsdCollect = 3.0
    static let wsdRepeat = 0.3
    /// В событие идёт не больше шести типов WSD, как в прошивке.
    static let wsdMaxTypes = 6
    /// Сколько узлов SSDP и WSD запоминается для запросов по HTTP. В прошивке 24 и 8 из-за памяти платы.
    static let discoveryMaxHosts = 64
    /// Адрес длиннее не запрашивается, как в прошивке.
    static let locationCapacity = 96
    static let endpointCapacity = 64
    static let httpConnect = 1.5
    static let httpTotal = 3.0
    static let httpMaxBytes = 32768
    static let httpParallel = 8
}

/// Скан подсети. Порядок — как в `nodemcu/src/scanner.cpp` и `enricher.cpp`: ARP-проход, повторы,
/// пробуждение известных устройств, ICMP RTT, имена, SSDP и UPnP, WS-Discovery. Полный режим отличается числом повторов,
/// пробуждением и источниками имён.
final class NetworkScan {
    var interface: NetworkInterface
    let mode: ScanRecord.Mode
    let transport: any ScanTransport
    private let known: [IPv4Address]
    private let responders: ResponderMemory
    private let emit: (ScanEvent) -> Void

    var own: Set<IPv4Address> = []
    private var freshness = ArpFreshness(snapshot: [], scanStart: 0, reachableTime: 0)

    private var found: [IPv4Address: MacAddress] = [:]
    /// В порядке обнаружения: так же опрашиваются ICMP и источники имён.
    private(set) var foundOrder: [IPv4Address] = []
    private var foundIndex: [IPv4Address: Int] = [:]
    private var measured: Set<IPv4Address> = []

    /// Узлы, запись о которых сама по себе ничего не доказывает, и время следующего запроса к ним.
    private var suspects: [IPv4Address: (mac: MacAddress, nextProbe: TimeInterval)] = [:]
    private var echoes: [UInt16: (address: IPv4Address, sentAt: TimeInterval)] = [:]
    private var sequence: UInt16 = 0
    /// Узлы, ответившие на mDNS раньше, чем нашлись по ARP: им уже отправлен ARP-запрос.
    private var noted: Set<IPv4Address> = []
    private var deduplicator = InfoDeduplicator()

    private var nextTableRead: TimeInterval = 0
    private var nextLinkCheck: TimeInterval = 0
    private var busySince: TimeInterval?
    private var lastProgress: (stage: ScanProgress.Stage, at: TimeInterval)?

    init(
        interface: NetworkInterface,
        mode: ScanRecord.Mode,
        known: [IPv4Address],
        transport: any ScanTransport,
        responders: ResponderMemory,
        emit: @escaping (ScanEvent) -> Void
    ) {
        self.interface = interface
        self.mode = mode
        self.known = known
        self.transport = transport
        self.responders = responders
        self.emit = emit
    }

    var subnet: IPv4Subnet? { interface.subnet }

    func run() async throws {
        guard let subnet else { throw ScanFailure.subnetUnsupported }
        try await transport.checkAccess()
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
        let passes = mode == .full ? ScanTiming.fullRetryPasses : ScanTiming.quickRetryPasses
        for number in 1...passes {
            let missing = hosts.filter { found[$0] == nil }
            if missing.isEmpty { break }
            if mode == .full { try await wait(ScanTiming.fullRetryPause) }
            try await pass(missing, stage: .discoveryRetry(pass: number, passes: passes))
        }
        if mode == .full { try await wake() }
        try await measureRTT()

        try await reverseDNS()
        if mode == .full {
            try await mdns()
            try await netbios()
            try await upnp(ssdp())
            try await wsdGet(wsd())
        }
    }

    /// По MAC шлюза сеть узнаётся в истории (docs/requirements.md §4), поэтому он нужен до начала скана.
    /// Шлюз не ответил — скан идёт без него.
    private func gatewayMAC() async throws -> MacAddress? {
        if let mac = interface.gatewayMAC { return mac }
        guard let gateway = interface.gateway, subnet?.contains(gateway) == true, !own.contains(gateway) else {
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

    // MARK: - Обнаружение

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
        try await wait(ScanTiming.passWait)
        nextTableRead = 0
        try tick()
    }

    /// Известные по истории устройства, которые не нашлись. Адресный ARP с Mac не отправить, поэтому им идут
    /// ICMP и UDP: при живой записи кадр уйдёт адресно и точка доступа разбудит телефон, иначе уйдёт broadcast ARP.
    private func wake() async throws {
        let targets = known.filter { subnet?.contains($0) == true && !own.contains($0) }.prefix(ScanTiming.maxKnownDevices)
        guard targets.contains(where: { found[$0] == nil }) else { return }
        progress(.wake, 0, ScanTiming.wakeRounds, force: true)
        for round in 1...ScanTiming.wakeRounds {
            for address in targets where found[address] == nil {
                _ = sendEcho(to: address)
                _ = transport.sendDiscovery(to: address)
            }
            progress(.wake, round, ScanTiming.wakeRounds)
            try await wait(round < ScanTiming.wakeRounds ? ScanTiming.wakeInterval : ScanTiming.wakeWait)
        }
        progress(.wake, ScanTiming.wakeRounds, ScanTiming.wakeRounds, force: true)
    }

    private func measureRTT() async throws {
        var next = 0
        var waiting: [IPv4Address: TimeInterval] = [:]
        let total = foundOrder.count
        progress(.rtt, 0, total, force: true)
        while true {
            try tick()
            waiting = waiting.filter { !measured.contains($0.key) && transport.now < $0.value }
            while next < total, waiting.count < ScanTiming.echoWindow {
                let address = foundOrder[next]
                if !measured.contains(address) {
                    let result = sendEcho(to: address)
                    if result == .sent { waiting[address] = transport.now + ScanTiming.echoTimeout }
                    if result == .busy, !isBusyTooLong() { break }
                }
                busySince = nil
                next += 1
            }
            progress(.rtt, next - waiting.count, total)
            if waiting.isEmpty, next == total { break }
            await transport.sleep(ScanTiming.step)
        }
        progress(.rtt, total, total, force: true)
    }

    // MARK: - Общий шаг

    func wait(_ seconds: TimeInterval) async throws {
        let deadline = transport.now + seconds
        while transport.now < deadline {
            try tick()
            await transport.sleep(ScanTiming.step)
        }
    }

    func tick() throws {
        try Task.checkCancellation()
        let now = transport.now
        if now >= nextLinkCheck {
            nextLinkCheck = now + ScanTiming.linkPeriod
            try transport.checkLink()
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
        accepts(address) && !mac.isMulticast
    }

    /// Адрес узла этой подсети, не принадлежащий Mac.
    func accepts(_ address: IPv4Address) -> Bool {
        subnet?.contains(address) == true && !own.contains(address)
    }

    private func add(_ address: IPv4Address, _ mac: MacAddress) {
        guard found[address] == nil else { return }
        found[address] = mac
        foundIndex[address] = foundOrder.count
        foundOrder.append(address)
        suspects[address] = nil
        emit(.found(address, mac))
    }

    func index(of address: IPv4Address) -> Int? { foundIndex[address] }

    /// Узел ответил на ICMP или UDP-пробу: он в сети, какой бы старой ни была запись.
    private func confirm(_ address: IPv4Address) {
        heard(from: address)
        if let mac = found[address] { responders.insert(mac) }
    }

    /// Узел сам прислал пакет, например ответ mDNS. Старая запись подтверждена, но в «умеющие отвечать»
    /// он не попадает: быстрый скан mDNS не спрашивает и считал бы его ушедшим (docs/scanning.md §4.1).
    func heard(from address: IPv4Address) {
        if let suspect = suspects[address] { add(address, suspect.mac) }
    }

    /// Сведения об узле. Узел без MAC ответил раньше, чем нашёлся по ARP: ему уходит ARP-запрос.
    func report(_ info: DeviceInfo, about address: IPv4Address) {
        guard accepts(address), let info = deduplicator.novel(info, at: address) else { return }
        if found[address] == nil, noted.insert(address).inserted { _ = transport.sendDiscovery(to: address) }
        emit(.info(address, found[address], info))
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
    func isBusyTooLong() -> Bool {
        let since = busySince ?? transport.now
        busySince = since
        return transport.now - since > ScanTiming.busyLimit
    }

    func notBusy() { busySince = nil }

    func progress(_ stage: ScanProgress.Stage, _ completed: Int, _ total: Int, force: Bool = false) {
        let now = transport.now
        if !force, let last = lastProgress, last.stage == stage, now - last.at < ScanTiming.progressPeriod { return }
        lastProgress = (stage, now)
        emit(.progress(ScanProgress(stage: stage, completed: completed, total: total)))
    }
}
