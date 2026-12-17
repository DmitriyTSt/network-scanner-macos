import Foundation
import ScannerCore

/// Окно «один запрос на узел» с тайм-аутом. Перенос `Enricher::Sweep` и `pumpSweep`:
/// узлы, найденные по ходу этапа, тоже опрашиваются.
struct HostSweep {
    enum Send { case sent, busy, skip }

    let window: Int
    let timeout: TimeInterval
    private(set) var next = 0
    private(set) var done = 0
    private var active: [Int: TimeInterval] = [:]

    init(window: Int, timeout: TimeInterval) {
        self.window = window
        self.timeout = timeout
    }

    /// Ответ узла освобождает место в окне. `false`, если запроса ему не было или он уже закрыт.
    mutating func complete(_ host: Int) -> Bool {
        guard active.removeValue(forKey: host) != nil else { return false }
        done += 1
        return true
    }

    mutating func pump(now: TimeInterval, total: Int, send: (Int) -> Send) {
        for (host, sentAt) in active where now - sentAt > timeout {
            active[host] = nil
            done += 1
        }
        while active.count < window, next < total {
            switch send(next) {
            case .busy:
                return
            case .skip:
                done += 1
            case .sent:
                active[next] = now
            }
            next += 1
        }
    }

    func finished(total: Int) -> Bool { next >= total && active.isEmpty }
}

extension NetworkScan {
    // MARK: - Reverse DNS

    /// PTR-запросы к DNS интерфейса скана: системный резолвер при VPN спросит не тот сервер.
    /// Первый сервер может не знать локальных имён, поэтому неназванные узлы спрашиваются у второго сервера,
    /// а если его нет — у шлюза.
    func reverseDNS() async throws {
        let servers = interface.dns.compactMap(IPv4Address.init)
        guard let first = servers.first ?? interface.gateway else { return }
        let fallback = servers.dropFirst().first { $0 != first } ?? interface.gateway.flatMap { $0 != first ? $0 : nil }
        // Сокет не открылся — этап пропускается, как в прошивке.
        guard let channel = try? transport.openUDP(mdnsGroup: false) else { return }
        var named: Set<Int> = []
        var round = 0
        var server = first
        progress(.reverseDNS, 0, 0, force: true)

        while true {
            let base = UInt16.random(in: 0...UInt16.max)
            var sweep = HostSweep(window: ScanTiming.dnsWindow, timeout: ScanTiming.dnsTimeout)
            while true {
                try tick()
                for datagram in channel.receive() where datagram.address == server && datagram.port == 53 {
                    guard let message = DnsMessage(datagram.bytes), message.isResponse else { continue }
                    let host = Int(message.id &- base)
                    guard host < foundOrder.count, sweep.complete(host), message.responseCode == 0 else { continue }
                    let address = foundOrder[host]
                    heard(from: address)
                    let ptr = message.records.lazy.compactMap { record -> DnsName? in
                        if case let .pointer(target) = record.data, !target.labels.isEmpty { target } else { nil }
                    }.first
                    if let ptr {
                        named.insert(host)
                        report(.dns(hostname: ptr.text + "."), about: address)
                    }
                }
                sweep.pump(now: transport.now, total: foundOrder.count) { host in
                    if round == 1, named.contains(host) { return .skip }
                    guard let query = DnsQuery.pointers(
                        [.reverse(of: foundOrder[host])], id: base &+ UInt16(truncatingIfNeeded: host), isRecursive: true
                    ) else { return .skip }
                    return sendResult(channel.send(query, to: server, port: 53))
                }
                progress(.reverseDNS, sweep.done, foundOrder.count)
                if sweep.finished(total: foundOrder.count) { break }
                await transport.sleep(ScanTiming.step)
            }
            guard round == 0, let fallback, named.count < foundOrder.count else { break }
            round = 1
            server = fallback
        }
        progress(.reverseDNS, foundOrder.count, foundOrder.count, force: true)
    }

    // MARK: - mDNS / DNS-SD

    /// Типы DNS-SD, которые спрашиваются всегда, кроме найденных через `_services`. Как в `enricher.cpp`.
    static let mdnsTypes = [
        "_services._dns-sd._udp.local", "_device-info._tcp.local", "_workstation._tcp.local",
        "_http._tcp.local", "_airplay._tcp.local", "_raop._tcp.local",
        "_companion-link._tcp.local", "_googlecast._tcp.local", "_spotify-connect._tcp.local",
        "_ipp._tcp.local", "_printer._tcp.local", "_pdl-datastream._tcp.local",
        "_smb._tcp.local", "_afpovertcp._tcp.local", "_ssh._tcp.local",
        "_sftp-ssh._tcp.local", "_hap._tcp.local", "_androidtvremote2._tcp.local",
        "_yandexio._tcp.local", "_amzn-wplay._tcp.local", "_rdlink._tcp.local",
        "_sleep-proxy._udp.local",
    ].map(DnsName.init)

    /// Запросы с обычного порта (legacy unicast): ответы на них приходят адресно нам, а не mDNSResponder.
    /// Второй сокет слушает группу. Через 1,2 с запросы повторяются вместе с типами из `_services`.
    /// Кроме того, каждый узел получает обратный PTR-запрос на свой порт 5353: Apple, Avahi и Windows
    /// так называют свой `.local`-хост.
    func mdns() async throws {
        // Сокет не открылся — этап пропускается, как в прошивке.
        guard let channel = try? transport.openUDP(mdnsGroup: false) else { return }
        // Без группы ответы всё равно придут адресно, поэтому её недоступность не мешает этапу.
        let group = try? transport.openUDP(mdnsGroup: true)
        var types = Self.mdnsTypes
        let started = transport.now
        var repeated = false
        var sweep = HostSweep(window: ScanTiming.mdnsUnicastWindow, timeout: ScanTiming.mdnsUnicastTimeout)
        progress(.mdns, 0, 0, force: true)
        sendMdnsQueries(types, on: channel, asksUnicast: true)

        while true {
            try tick()
            for datagram in channel.receive() + (group?.receive() ?? []) {
                guard accepts(datagram.address), let message = DnsMessage(datagram.bytes) else { continue }
                let result = MdnsObservations.parse(message, from: datagram.address, accepts: accepts)
                if message.isResponse { heard(from: datagram.address) }
                for type in result.types where types.count < ScanTiming.mdnsMaxTypes
                    && !types.contains(where: { $0.key == type.key }) {
                    types.append(type)
                }
                for (address, info) in result.infos { report(.mdns(info), about: address) }
                if message.isResponse, let host = index(of: datagram.address) { _ = sweep.complete(host) }
            }
            let elapsed = transport.now - started
            if !repeated, elapsed >= ScanTiming.mdnsSecondQuery {
                repeated = true
                sendMdnsQueries(types, on: channel, asksUnicast: false)
            }
            sweep.pump(now: transport.now, total: foundOrder.count) { host in
                guard let query = DnsQuery.pointers([.reverse(of: foundOrder[host])], asksUnicast: true) else {
                    return .skip
                }
                return sendResult(channel.send(query, to: foundOrder[host], port: Mdns.port))
            }
            progress(.mdns, 0, 0)
            if elapsed >= ScanTiming.mdnsCollect, sweep.finished(total: foundOrder.count) { break }
            if elapsed >= ScanTiming.mdnsCollect + ScanTiming.mdnsExtra { break }
            await transport.sleep(ScanTiming.step)
        }
    }

    /// Вопросы пакуются по десять в пакет. Бит QU просит ответить адресно.
    private func sendMdnsQueries(_ types: [DnsName], on channel: any UdpChannel, asksUnicast: Bool) {
        var start = 0
        while start < types.count {
            let chunk = Array(types[start..<min(start + ScanTiming.mdnsQuestionsPerPacket, types.count)])
            start += chunk.count
            if let query = DnsQuery.pointers(chunk, asksUnicast: asksUnicast) {
                _ = channel.send(query, to: Mdns.group, port: Mdns.port)
            }
        }
    }

    // MARK: - NetBIOS

    /// Запрос NBSTAT каждому найденному узлу. Ответ принимается только с порта 137 того же адреса.
    func netbios() async throws {
        // Сокет не открылся — этап пропускается, как в прошивке.
        guard let channel = try? transport.openUDP(mdnsGroup: false) else { return }
        let base = UInt16.random(in: 0...UInt16.max)
        var sweep = HostSweep(window: ScanTiming.netbiosWindow, timeout: ScanTiming.netbiosTimeout)
        progress(.netbios, 0, 0, force: true)
        while true {
            try tick()
            for datagram in channel.receive() where datagram.port == NetbiosStatus.port {
                guard let id = NetbiosStatus.id(of: datagram.bytes) else { continue }
                let host = Int(id &- base)
                guard host < foundOrder.count, foundOrder[host] == datagram.address, sweep.complete(host) else { continue }
                heard(from: datagram.address)
                if let status = NetbiosStatus.parse(datagram.bytes) {
                    report(.netbios(name: status.name, workgroup: status.workgroup), about: datagram.address)
                }
            }
            sweep.pump(now: transport.now, total: foundOrder.count) { host in
                let query = NetbiosStatus.query(id: base &+ UInt16(truncatingIfNeeded: host))
                return sendResult(channel.send(query, to: foundOrder[host], port: NetbiosStatus.port))
            }
            progress(.netbios, sweep.done, foundOrder.count)
            if sweep.finished(total: foundOrder.count) { break }
            await transport.sleep(ScanTiming.step)
        }
        progress(.netbios, foundOrder.count, foundOrder.count, force: true)
    }

    /// Занятая очередь откладывает запрос, но не дольше `busyLimit`: потом узел пропускается.
    private func sendResult(_ result: SendResult) -> HostSweep.Send {
        switch result {
        case .sent:
            notBusy()
            return .sent
        case .busy:
            return isBusyTooLong() ? .skip : .busy
        case .rejected:
            notBusy()
            return .skip
        }
    }
}
