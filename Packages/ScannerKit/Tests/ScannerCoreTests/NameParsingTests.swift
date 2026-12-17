import Foundation
import ScannerCore
import Testing

/// Перенос `test_enrich.cpp` (DNS, NBSTAT) и разбор mDNS из `enricher.cpp`.
struct DnsMessageTests {
    @Test func queryAndReverseName() throws {
        #expect(DnsName.reverse(of: IPv4Address("192.168.1.50")!).text == "50.1.168.192.in-addr.arpa")
        #expect(DnsName("50.1.168.192.in-addr.arpa").reversedAddress == IPv4Address("192.168.1.50"))
        #expect(DnsName("_http._tcp.local").reversedAddress == nil)

        let query = try #require(DnsQuery.pointers([DnsName("_http._tcp.local")], id: 0x1234, isRecursive: true, asksUnicast: true))
        #expect(query.count == 12 + 18 + 4)
        #expect(query[0] == 0x12 && query[2] == 0x01) // RD
        #expect(query[5] == 1) // один вопрос
        #expect(query[12] == 5) // «_http»
        #expect(query[query.count - 2] == 0x80) // бит QU

        // Слишком длинная метка.
        #expect(DnsQuery.pointers([DnsName(labels: [String(repeating: "a", count: 64)])]) == nil)
    }

    /// PTR, SRV, TXT и A со сжатием, как в `test_dns_parse_mdns_response_with_compression`.
    private func compressedResponse() -> (bytes: [UInt8], lastRecord: Int) {
        var m = DnsBytes()
        m.header(answers: 3, additional: 1)
        let typeOffset = m.count
        m.label("_airplay")
        m.label("_tcp")
        let localOffset = m.count
        m.label("local")
        m.u8(0)
        var at = m.record(12)
        let instanceOffset = m.count
        m.label("Living Room.TV")
        m.pointer(typeOffset)
        m.fixLength(at)

        m.pointer(instanceOffset)
        at = m.record(33)
        m.u16(0)
        m.u16(0)
        m.u16(7000)
        let hostOffset = m.count
        m.label("lr-tv")
        m.pointer(localOffset)
        m.fixLength(at)

        m.pointer(instanceOffset)
        at = m.record(16)
        m.label("model=AppleTV11,1")
        m.u8(0) // пустая строка пропускается
        m.label("rpMd=x")
        m.fixLength(at)

        m.pointer(hostOffset)
        at = m.record(1)
        m.u32(IPv4Address("192.168.1.50")!.rawValue)
        m.fixLength(at)
        return (m.bytes, at)
    }

    @Test func parsesCompressedResponse() throws {
        let message = try #require(DnsMessage(compressedResponse().bytes))
        #expect(message.isResponse)
        #expect(message.records.count == 4)
        let records = message.records

        #expect(records[0].name.text == "_airplay._tcp.local")
        guard case let .pointer(instance) = records[0].data else { Issue.record("нет PTR"); return }
        // Точка внутри имени экземпляра — часть метки.
        #expect(instance.labels == ["Living Room.TV", "_airplay", "_tcp", "local"])

        guard case let .service(port, target) = records[1].data else { Issue.record("нет SRV"); return }
        #expect(port == 7000 && target.text == "lr-tv.local")

        guard case let .text(strings) = records[2].data else { Issue.record("нет TXT"); return }
        #expect(strings.map { String(decoding: $0, as: UTF8.self) } == ["model=AppleTV11,1", "rpMd=x"])

        #expect(records[3].name.text == "lr-tv.local")
        #expect(records[3].data == .address(IPv4Address("192.168.1.50")!))
    }

    /// Усечённый пакет: первые записи разбираются, дальше — остановка без выхода за границы.
    @Test func truncatedPacketKeepsEarlierRecords() throws {
        let (bytes, lastRecord) = compressedResponse()
        let message = try #require(DnsMessage(Array(bytes[..<(lastRecord - 4)])))
        #expect(message.records.count == 3)
        // Каждая длина от заголовка до конца: без падений.
        for length in 0..<bytes.count { _ = DnsMessage(Array(bytes[..<length])) }
    }

    @Test func rejectsPointerLoopsAndForwardPointers() throws {
        var loop = DnsBytes()
        loop.header(answers: 1)
        loop.pointer(12) // имя указывает само на себя
        _ = loop.record(1)
        #expect(try #require(DnsMessage(loop.bytes)).records.isEmpty)

        var forward = DnsBytes()
        forward.header(answers: 1)
        forward.pointer(40)
        _ = forward.record(1)
        for _ in 0..<40 { forward.u8(0) }
        #expect(try #require(DnsMessage(forward.bytes)).records.isEmpty)
    }

    @Test func controlCharactersAndBadUtf8AreReplaced() throws {
        var m = DnsBytes()
        m.header(answers: 1)
        m.u8(4)
        m.bytes += [UInt8(ascii: "a"), 0x07, 0xFF, UInt8(ascii: "b")]
        m.u8(0)
        let at = m.record(1)
        m.u32(1)
        m.fixLength(at)
        let message = try #require(DnsMessage(m.bytes))
        #expect(message.records.first?.name.text == "a \u{FFFD}b")
    }

    @Test func queriesAreNotResponses() throws {
        let query = try #require(DnsQuery.pointers([DnsName("_http._tcp.local")]))
        #expect(try #require(DnsMessage(query)).isResponse == false)
        #expect(DnsMessage([0, 1, 2]) == nil)
    }
}

struct NetbiosStatusTests {
    private func response(id: UInt16 = 0xBEEF, entries: [(String, UInt8, UInt16)]) -> [UInt8] {
        var m = DnsBytes()
        m.header(id: id, answers: 1)
        m.u8(32)
        for _ in 0..<32 { m.u8(UInt8(ascii: "A")) }
        m.u8(0)
        m.u16(0x21)
        m.u16(1)
        m.u32(0)
        let at = m.count
        m.u16(0)
        m.u8(UInt8(entries.count))
        for (name, suffix, flags) in entries {
            let padded = Array(name.utf8) + Array(repeating: UInt8(ascii: " "), count: 15 - name.utf8.count)
            m.bytes += padded
            m.u8(suffix)
            m.u16(flags)
        }
        for _ in 0..<6 { m.u8(0x11) }
        m.fixLength(at)
        return m.bytes
    }

    @Test func queryAndParse() throws {
        let query = NetbiosStatus.query(id: 0xBEEF)
        #expect(query.count == 50)
        #expect(query[12] == 32 && query[13] == UInt8(ascii: "C") && query[14] == UInt8(ascii: "K") && query[47] == 0x21)
        #expect(NetbiosStatus.id(of: query) == 0xBEEF)

        let bytes = response(entries: [
            ("WORKGROUP", 0x00, 0x8400),
            ("DESKTOP-AB12", 0x20, 0x0400), // сервер — не имя компьютера
            ("DESKTOP-AB12", 0x00, 0x0400),
        ])
        let status = try #require(NetbiosStatus.parse(bytes))
        #expect(status.name == "DESKTOP-AB12")
        #expect(status.workgroup == "WORKGROUP")
        // Обрезанный ответ не читается за границей.
        #expect(NetbiosStatus.parse(Array(bytes[..<40])) == nil)
        for length in 0..<bytes.count { _ = NetbiosStatus.parse(Array(bytes[..<length])) }
    }

    @Test func emptyAnswerAndQueryAreIgnored() {
        #expect(NetbiosStatus.parse(response(entries: [])) == nil)
        #expect(NetbiosStatus.parse(NetbiosStatus.query(id: 1)) == nil)
        // Только рабочая группа — тоже сведения.
        #expect(NetbiosStatus.parse(response(entries: [("HOME", 0x00, 0x8000)]))?.workgroup == "HOME")
    }
}

struct MdnsObservationsTests {
    private let subnet = IPv4Subnet(address: IPv4Address("192.168.1.34")!, mask: IPv4Mask(rawValue: 0xFFFF_FF00)!)!
    private func ip(_ last: Int) -> IPv4Address { IPv4Address("192.168.1.\(last)")! }

    private func parse(_ bytes: DnsBytes, from source: Int) throws -> MdnsObservations.Result {
        let message = try #require(DnsMessage(bytes.bytes))
        return MdnsObservations.parse(message, from: ip(source)) { subnet.contains($0) && $0 != ip(34) }
    }

    @Test func servicesTxtAndHostname() throws {
        var m = DnsBytes()
        m.header(answers: 5)
        m.ptr("_airplay._tcp.local", ["Living Room", "_airplay", "_tcp", "local"])
        m.srv(["Living Room", "_airplay", "_tcp", "local"], port: 7000, target: "lr-tv.local")
        m.txt(["Living Room", "_airplay", "_tcp", "local"], ["model=AppleTV11,1", "deviceid=xx", "fn= Гостиная ", "md="])
        m.ptr("_smb._tcp.local", ["lr-tv", "_smb", "_tcp", "local"])
        m.a("lr-tv.local", ip(50))

        let result = try parse(m, from: 50)
        #expect(result.infos.count == 1)
        let info = try #require(result.infos.first)
        #expect(info.address == ip(50))
        #expect(info.info.hostname == "lr-tv.local")
        #expect(info.info.services == [
            .init(type: "_airplay._tcp", name: "Living Room", port: 7000),
            .init(type: "_smb._tcp", name: "lr-tv", port: nil),
        ])
        #expect(info.info.txt == [.init(key: "model", value: "AppleTV11,1"), .init(key: "fn", value: "Гостиная")])
    }

    /// Bonjour Sleep Proxy отвечает за спящий узел: сервис принадлежит адресу из A-записи цели SRV.
    @Test func sleepProxyAnswersForSleepingHost() throws {
        var m = DnsBytes()
        m.header(answers: 3)
        m.srv(["Mac", "_smb", "_tcp", "local"], port: 445, target: "sleepy.local")
        m.txt(["Mac", "_smb", "_tcp", "local"], ["model=MacBookPro16,1"])
        m.a("sleepy.local", ip(60))

        let result = try parse(m, from: 2)
        #expect(result.infos.map(\.address) == [ip(60)])
        #expect(result.infos.first?.info.services.first?.port == 445)
        #expect(result.infos.first?.info.txt.first?.value == "MacBookPro16,1")
    }

    @Test func reversePointerNamesHost() throws {
        var m = DnsBytes()
        m.header(answers: 1)
        m.ptr("70.1.168.192.in-addr.arpa", ["printer", "local"])
        let result = try parse(m, from: 70)
        #expect(result.infos.first?.address == ip(70))
        #expect(result.infos.first?.info.hostname == "printer.local")
    }

    @Test func serviceTypesSubtypesAndForeignAddresses() throws {
        var m = DnsBytes()
        m.header(answers: 4)
        m.ptr("_services._dns-sd._udp.local", ["_matter", "_tcp", "local"])
        m.ptr("_printer._sub._http._tcp.local", ["X", "_printer", "_sub", "_http", "_tcp", "local"])
        m.a("other.local", IPv4Address("10.0.0.5")!) // чужая подсеть
        m.a("self.local", ip(34)) // сам Mac
        let result = try parse(m, from: 80)
        #expect(result.types.map(\.text) == ["_matter._tcp.local"])
        #expect(result.infos.isEmpty)
    }

    @Test func queriesAreIgnored() throws {
        let query = try #require(DnsQuery.pointers([DnsName("_http._tcp.local")]))
        let message = try #require(DnsMessage(query))
        #expect(MdnsObservations.parse(message, from: ip(5)) { _ in true }.infos.isEmpty)
    }

    @Test func deduplicatorPassesOnlyNovelParts() {
        var deduplicator = InfoDeduplicator()
        let first = MdnsInfo(hostname: "tv.local", services: [.init(type: "_airplay._tcp", name: "TV", port: nil)])
        #expect(deduplicator.novel(.mdns(first), at: ip(5)) == .mdns(first))
        #expect(deduplicator.novel(.mdns(first), at: ip(5)) == nil)
        // Порт из SRV — новое наблюдение, имя хоста — уже нет.
        let second = MdnsInfo(hostname: "tv.local", services: [.init(type: "_airplay._tcp", name: "TV", port: 7000)])
        #expect(deduplicator.novel(.mdns(second), at: ip(5)) == .mdns(MdnsInfo(services: second.services)))
        #expect(deduplicator.novel(.mdns(first), at: ip(6)) == .mdns(first))
        #expect(deduplicator.novel(.dns(hostname: "tv.lan."), at: ip(5)) != nil)
        #expect(deduplicator.novel(.dns(hostname: "tv.lan."), at: ip(5)) == nil)
        #expect(deduplicator.novel(.icmp(rtt: 1), at: ip(5)) != nil)
    }
}
