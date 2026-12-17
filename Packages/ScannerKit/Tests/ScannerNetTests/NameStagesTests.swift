import Foundation
import ScannerCore
import Synchronization
import Testing
@testable import ScannerNet

/// Полный режим и источники имён на подставной сети.
struct NameStagesTests {
    private let network = FakeNetwork()
    private let engine: ScanEngine
    private let dns1 = ip(53)
    private let dns2 = ip(54)

    init() {
        engine = ScanEngine { [network] _ in network }
    }

    private func interface(dns: [IPv4Address]? = nil) -> NetworkInterface {
        NetworkInterface(
            name: "en0", kind: .wifi, supportsARP: true, address: ip(34),
            mask: IPv4Mask(rawValue: 0xFFFF_FF00)!, gateway: ip(1), gatewayMAC: mac(1),
            dns: (dns ?? [dns1, dns2]).map(\.description)
        )
    }

    private func scan(_ mode: ScanRecord.Mode, dns: [IPv4Address]? = nil, known: [IPv4Address] = []) async -> [ScanEvent] {
        var events: [ScanEvent] = []
        for await event in engine.start(on: interface(dns: dns), mode: mode, known: known).events { events.append(event) }
        return events
    }

    private func infos(_ events: [ScanEvent]) -> [(address: IPv4Address, mac: MacAddress?, info: DeviceInfo)] {
        events.compactMap {
            guard case let .info(address, mac, info) = $0, info.source != nil else { return nil }
            return (address, mac, info)
        }
    }

    private func stages(_ events: [ScanEvent]) -> [ScanProgress.Stage] {
        var result: [ScanProgress.Stage] = []
        for case let .progress(progress) in events where result.last != progress.stage { result.append(progress.stage) }
        return result
    }

    // MARK: - Ответы

    /// Имя из вопроса запроса: метки начиная с 12-го байта.
    private func question(_ bytes: [UInt8]) -> DnsName {
        var labels: [String] = []
        var position = 12
        while position < bytes.count, bytes[position] != 0 {
            let count = Int(bytes[position])
            labels.append(String(decoding: bytes[(position + 1)..<(position + 1 + count)], as: UTF8.self))
            position += 1 + count
        }
        return DnsName(labels: labels)
    }

    private func ptrReply(to packet: UdpPacket, from source: IPv4Address, name: String?, code: UInt16 = 0) -> UdpReply {
        var m = DnsBytes()
        m.header(id: UInt16(packet.bytes[0]) << 8 | UInt16(packet.bytes[1]), flags: 0x8180 | code, answers: name == nil ? 0 : 1)
        if let name { m.ptr(question(packet.bytes).text, name.split(separator: ".").map(String.init)) }
        return UdpReply(datagram: Datagram(address: source, port: packet.port, bytes: m.bytes))
    }

    private func reply(_ m: DnsBytes, from source: IPv4Address, multicast: Bool = false) -> UdpReply {
        UdpReply(datagram: Datagram(address: source, port: Mdns.port, bytes: m.bytes), multicast: multicast)
    }

    private func isGroupQuery(_ packet: UdpPacket) -> Bool { packet.to == Mdns.group && packet.port == Mdns.port }

    // MARK: - Reverse DNS

    @Test func quickScanAsksOnlyDNS() async {
        network.hosts = [ip(1): .init(mac: 1), ip(5): .init(mac: 5)]
        network.udpReply = { [self] packet in
            guard packet.to == dns1, question(packet.bytes) == .reverse(of: ip(5)) else { return [] }
            return [ptrReply(to: packet, from: dns1, name: "tv.lan")]
        }
        let events = await scan(.quick)

        #expect(events.last == .finished(.done))
        let found = infos(events)
        #expect(found.count == 1)
        #expect(found.first?.address == ip(5) && found.first?.mac == mac(5))
        #expect(found.first?.info == .dns(hostname: "tv.lan."))
        #expect(network.udpSent.allSatisfy { $0.port == 53 })
        #expect(!stages(events).contains(.mdns) && !stages(events).contains(.netbios) && !stages(events).contains(.wake))
    }

    /// Первый сервер не знает локальных имён: неназванные узлы спрашиваются у второго.
    @Test func fallbackServerAsksOnlyUnnamed() async {
        network.hosts = [ip(1): .init(mac: 1), ip(5): .init(mac: 5)]
        network.udpReply = { [self] packet in
            let name = question(packet.bytes)
            switch (packet.to, name) {
            case (dns1, .reverse(of: ip(5))):
                return [ptrReply(to: packet, from: dns1, name: "tv.lan")]
            case (dns1, _):
                // NXDOMAIN и подделка с чужого адреса с тем же номером.
                return [ptrReply(to: packet, from: dns1, name: nil, code: 3), ptrReply(to: packet, from: ip(99), name: "evil.lan")]
            case (dns2, .reverse(of: ip(1))):
                return [ptrReply(to: packet, from: dns2, name: "router.lan")]
            default:
                return []
            }
        }
        let events = await scan(.quick)

        #expect(Set(infos(events).map(\.info)) == [.dns(hostname: "tv.lan."), .dns(hostname: "router.lan.")])
        #expect(network.udpSent.filter { $0.to == dns2 }.map { question($0.bytes) } == [.reverse(of: ip(1))])
    }

    @Test func gatewayIsAskedWithoutServers() async {
        network.hosts = [ip(1): .init(mac: 1)]
        _ = await scan(.quick, dns: [])
        #expect(network.udpSent.map(\.to) == [ip(1)])
    }

    // MARK: - mDNS

    @Test func mdnsCollectsServicesAndSleepProxy() async throws {
        network.hosts = [ip(1): .init(mac: 1), ip(2): .init(mac: 2), ip(5): .init(mac: 5)]
        network.udpReply = { [self] packet in
            guard isGroupQuery(packet) else { return [] }
            var tv = DnsBytes()
            tv.header(answers: 2)
            tv.srv(["TV", "_airplay", "_tcp", "local"], port: 7000, target: "tv.local")
            tv.a("tv.local", ip(5))
            // Спящий Mac: отвечает Sleep Proxy, сам узел ещё не найден по ARP.
            var proxy = DnsBytes()
            proxy.header(answers: 2)
            proxy.srv(["Mac", "_smb", "_tcp", "local"], port: 445, target: "sleepy.local")
            proxy.a("sleepy.local", ip(60))
            network.hosts[ip(60)] = .init(mac: 60, answersICMP: false)
            return [reply(tv, from: ip(5)), reply(proxy, from: ip(2), multicast: true)]
        }
        let events = await scan(.full)

        #expect(events.last == .finished(.done))
        let mdns = infos(events).filter { $0.info.source == .mdns }
        let tv = try #require(mdns.first { $0.address == ip(5) })
        #expect(tv.mac == mac(5))
        #expect(tv.info == .mdns(MdnsInfo(hostname: "tv.local", services: [.init(type: "_airplay._tcp", name: "TV", port: 7000)])))
        // Ответ пришёл раньше ARP: сведения без MAC, затем узел находится.
        let sleepy = try #require(mdns.first { $0.address == ip(60) })
        #expect(sleepy.mac == nil)
        let infoIndex = try #require(events.firstIndex { if case .info(ip(60), _, _) = $0 { true } else { false } })
        let foundIndex = try #require(events.firstIndex(of: .found(ip(60), mac(60))))
        #expect(infoIndex < foundIndex)
        // Повторы ответов не дублируют сведения.
        #expect(mdns.count { $0.address == ip(5) } == 1)
    }

    @Test func mdnsRepeatsQueriesWithNewTypes() async throws {
        network.hosts = [ip(1): .init(mac: 1), ip(5): .init(mac: 5)]
        network.udpReply = { [self] packet in
            guard isGroupQuery(packet), packet.bytes[packet.bytes.count - 2] == 0x80 else { return [] }
            var types = DnsBytes()
            types.header(answers: 1)
            types.ptr("_services._dns-sd._udp.local", ["_matter", "_tcp", "local"])
            return [reply(types, from: ip(5))]
        }
        _ = await scan(.full)

        let queries = network.udpSent.filter(isGroupQuery)
        let first = queries.filter { $0.bytes[$0.bytes.count - 2] == 0x80 }
        let second = queries.filter { $0.bytes[$0.bytes.count - 2] == 0x00 }
        // 22 типа по 10 вопросов в пакете, повтор — с новым типом.
        #expect(first.count == 3 && second.count == 3)
        let start = try #require(first.first?.at)
        #expect(second.allSatisfy { $0.at - start >= 1.2 })
        #expect(String(decoding: try #require(second.last).bytes, as: UTF8.self).contains("_matter"))
        // Каждый найденный узел получает обратный запрос на свой порт 5353.
        #expect(Set(network.udpSent.filter { $0.port == Mdns.port && $0.to != Mdns.group }.map(\.to)) == [ip(1), ip(5)])
    }

    /// Ответ mDNS подтверждает старую запись: узел найден, хотя на ICMP молчит.
    @Test func mdnsAnswerConfirmsStaleEntry() async {
        network.hosts = [ip(1): .init(mac: 1)]
        network.table[ip(70)] = ArpEntry(address: ip(70), mac: mac(70), confirmedAt: FakeNetwork.epoch - 600)
        network.udpReply = { [self] packet in
            guard packet.to == ip(70), packet.port == Mdns.port else {
                guard isGroupQuery(packet) else { return [] }
                var m = DnsBytes()
                m.header(answers: 1)
                m.a("speaker.local", ip(70))
                return [reply(m, from: ip(70))]
            }
            return []
        }
        let quick = await scan(.quick)
        #expect(!quick.contains(.found(ip(70), mac(70))))
        let full = await scan(.full)
        #expect(full.contains(.found(ip(70), mac(70))))
    }

    @Test func cancelDuringMdns() async {
        network.hosts = [ip(1): .init(mac: 1)]
        let current = Mutex<ScanSession?>(nil)
        let cancelledAt = Mutex<TimeInterval?>(nil)
        network.onTick = { [network] time in
            guard cancelledAt.withLock({ $0 }) == nil, network.udpSent.contains(where: { $0.to == Mdns.group }) else { return }
            // Виртуальный скан быстрее настоящего: ждём, пока тест получит объект сеанса.
            while true {
                if let session = current.withLock({ $0 }) {
                    cancelledAt.withLock { $0 = time }
                    return session.cancel()
                }
                usleep(100)
            }
        }
        let session = engine.start(on: interface(), mode: .full)
        current.withLock { $0 = session }
        var events: [ScanEvent] = []
        for await event in session.events { events.append(event) }

        #expect(events.last == .finished(.cancelled))
        #expect(!stages(events).contains(.netbios))
        #expect(network.now - (cancelledAt.withLock { $0 } ?? 0) < 0.1)
    }

    // MARK: - NetBIOS

    private func nbstatReply(to packet: UdpPacket, from source: IPv4Address, port: UInt16 = 137, idDelta: UInt16 = 0) -> UdpReply {
        var m = DnsBytes()
        m.header(id: (UInt16(packet.bytes[0]) << 8 | UInt16(packet.bytes[1])) &+ idDelta, answers: 1)
        m.u8(32)
        for _ in 0..<32 { m.u8(UInt8(ascii: "A")) }
        m.u8(0)
        m.u16(0x21)
        m.u16(1)
        m.u32(0)
        let at = m.count
        m.u16(0)
        m.u8(2)
        for (name, flags) in [("HOME-PC", UInt16(0x0400)), ("WORKGROUP", 0x8400)] {
            m.bytes += Array(name.utf8) + Array(repeating: UInt8(ascii: " "), count: 15 - name.utf8.count)
            m.u8(0)
            m.u16(flags)
        }
        m.fixLength(at)
        return UdpReply(datagram: Datagram(address: source, port: port, bytes: m.bytes))
    }

    @Test func netbiosNamesAndForeignReplies() async {
        network.hosts = [ip(1): .init(mac: 1), ip(5): .init(mac: 5), ip(6): .init(mac: 6)]
        network.udpReply = { [self] packet in
            guard packet.port == NetbiosStatus.port else { return [] }
            switch packet.to {
            case ip(5): return [nbstatReply(to: packet, from: ip(5))]
            // Чужой порт, чужой номер и чужой адрес не принимаются.
            case ip(6): return [
                nbstatReply(to: packet, from: ip(6), port: 138),
                nbstatReply(to: packet, from: ip(6), idDelta: 1),
                nbstatReply(to: packet, from: ip(7)),
            ]
            default: return []
            }
        }
        let events = await scan(.full)
        let netbios = infos(events).filter { $0.info.source == .netbios }
        #expect(netbios.map(\.address) == [ip(5)])
        #expect(netbios.first?.info == .netbios(name: "HOME-PC", workgroup: "WORKGROUP"))
        #expect(stages(events).suffix(5) == [.reverseDNS, .mdns, .netbios, .ssdp, .wsd])
    }

    // MARK: - Повторы и пробуждение

    @Test func fullScanRetriesThreeTimesAndWakesKnown() async throws {
        network.hosts = [ip(1): .init(mac: 1)]
        let events = await scan(.full, known: [ip(9), ip(1), ip(34), IPv4Address("10.0.0.1")!])

        // Три повтора, каждый — отдельный этап.
        let retryStarts = events.enumerated().compactMap { index, event -> Int? in
            guard case let .progress(p) = event, case .discoveryRetry = p.stage else { return nil }
            guard case let .progress(previous) = events[..<index].last(where: { if case .progress = $0 { true } else { false } })
            else { return nil }
            return previous.stage == p.stage ? nil : index
        }
        #expect(retryStarts.count == 3)
        #expect(stages(events).prefix(6) == [.discovery, .discoveryRetry(pass: 1, passes: 3), .discoveryRetry(pass: 2, passes: 3),
                                              .discoveryRetry(pass: 3, passes: 3), .wake, .rtt])
        // Четыре прохода и пять раундов пробуждения; свой и чужой адреса не будятся.
        #expect(network.discoveries.count { $0 == ip(9) } == 9)
        #expect(!network.discoveries.contains(IPv4Address("10.0.0.1")!))
    }

    @Test func wakeIsSkippedWhenAllKnownAreFound() async {
        network.hosts = [ip(1): .init(mac: 1)]
        let events = await scan(.full, known: [ip(1)])
        #expect(!stages(events).contains(.wake))
    }
}
