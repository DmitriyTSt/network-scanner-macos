import Foundation
import ScannerCore
import Synchronization
import Testing
@testable import ScannerNet

/// SSDP, UPnP и WS-Discovery на подставной сети.
struct DiscoveryStagesTests {
    private let network = FakeNetwork()
    private let engine: ScanEngine

    init() {
        engine = ScanEngine { [network] _ in network }
    }

    private var interface: NetworkInterface {
        NetworkInterface(
            name: "en0", kind: .wifi, supportsARP: true, address: ip(34),
            mask: IPv4Mask(rawValue: 0xFFFF_FF00)!, gateway: ip(1), gatewayMAC: mac(1), dns: []
        )
    }

    private func scan(_ mode: ScanRecord.Mode = .full) async -> [ScanEvent] {
        var events: [ScanEvent] = []
        for await event in engine.start(on: interface, mode: mode).events { events.append(event) }
        return events
    }

    private func infos(_ events: [ScanEvent], at address: IPv4Address) -> [DeviceInfo] {
        events.compactMap {
            guard case let .info(from, _, info) = $0, from == address, info.source != nil else { return nil }
            return info
        }
    }

    private func isSearch(_ packet: UdpPacket) -> Bool { packet.to == Ssdp.group && packet.port == Ssdp.port }
    private func isProbe(_ packet: UdpPacket) -> Bool { packet.to == Ssdp.group && packet.port == 3702 }

    private func ssdpReply(from source: IPv4Address, location: String, st: String = "upnp:rootdevice", server: String? = nil) -> UdpReply {
        var text = "HTTP/1.1 200 OK\r\nLOCATION: \(location)\r\nST: \(st)\r\n"
        if let server { text += "SERVER: \(server)\r\n" }
        return UdpReply(datagram: Datagram(address: source, port: Ssdp.port, bytes: Array((text + "\r\n").utf8)))
    }

    private func http(_ body: String) -> [UInt8] {
        Array("HTTP/1.1 200 OK\r\nContent-Type: text/xml\r\n\r\n\(body)".utf8)
    }

    private static let description = """
        <?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0"><device>\
        <deviceType>urn:schemas-upnp-org:device:InternetGatewayDevice:1</deviceType>\
        <friendlyName>Роутер</friendlyName><manufacturer>Example Networks</manufacturer>\
        <modelName>Example Router</modelName><modelNumber>XR-100</modelNumber></device></root>
        """

    // MARK: - SSDP и UPnP

    @Test func descriptionIsFetchedOnlyFromTheSameHost() async throws {
        network.hosts = [ip(1): .init(mac: 1), ip(20): .init(mac: 20)]
        network.udpReply = { [self] packet in
            guard isSearch(packet) else { return [] }
            return [
                ssdpReply(from: ip(1), location: "http://192.168.1.1:5000/rootDesc.xml", server: "Linux/5.4 UPnP/1.0 MiniUPnPd/2.2"),
                // Чужой адрес в LOCATION не запрашивается.
                ssdpReply(from: ip(20), location: "http://192.168.1.1:5000/other.xml", server: "Windows/10.0 UPnP/1.0"),
                // Ответ не из подсети не принимается.
                ssdpReply(from: IPv4Address("10.0.0.7")!, location: "http://10.0.0.7/d.xml"),
            ]
        }
        network.tcpServer = { [self] _, _ in FakeTcpServer { _ in http(Self.description) } }
        let events = await scan()

        #expect(events.last == .finished(.done))
        #expect(network.tcpRequests.map(\.address) == [ip(1)])
        let request = try #require(network.tcpRequests.first)
        #expect(request.port == 5000)
        #expect(request.request.hasPrefix("GET /rootDesc.xml HTTP/1.0\r\nHost: 192.168.1.1:5000\r\n"))
        #expect(infos(events, at: ip(1)).contains(.ssdp(server: "Linux/5.4 UPnP/1.0 MiniUPnPd/2.2")))
        #expect(infos(events, at: ip(1)).contains(.upnp(UpnpInfo(
            friendlyName: "Роутер", manufacturer: "Example Networks", model: "Example Router", modelNumber: "XR-100",
            deviceType: "urn:schemas-upnp-org:device:InternetGatewayDevice:1"
        ))))
        #expect(infos(events, at: ip(20)) == [.ssdp(server: "Windows/10.0 UPnP/1.0")])
        // Повтор M-SEARCH через 0,5 с не дублирует сведения.
        #expect(infos(events, at: ip(1)).count == 2)
        #expect(network.udpSent.filter(isSearch).count == 2)
    }

    @Test func rootDeviceReplacesLocation() async throws {
        network.hosts = [ip(1): .init(mac: 1)]
        network.udpReply = { [self] packet in
            guard isSearch(packet) else { return [] }
            return [
                ssdpReply(from: ip(1), location: "http://192.168.1.1/service.xml", st: "urn:schemas-upnp-org:service:WANIPConnection:1"),
                ssdpReply(from: ip(1), location: "http://192.168.1.1/root.xml"),
                ssdpReply(from: ip(1), location: "http://192.168.1.1/late.xml", st: "urn:x"),
            ]
        }
        network.tcpServer = { [self] _, _ in FakeTcpServer { _ in http(Self.description) } }
        _ = await scan()
        #expect(network.tcpRequests.count == 1)
        #expect(network.tcpRequests.first?.request.hasPrefix("GET /root.xml ") == true)
    }

    @Test func bodyIsLimitedTo32KB() async {
        network.hosts = [ip(1): .init(mac: 1)]
        network.udpReply = { [self] packet in
            isSearch(packet) ? [ssdpReply(from: ip(1), location: "http://192.168.1.1/d.xml")] : []
        }
        network.tcpServer = { [self] _, _ in
            FakeTcpServer(chunk: 1000, closes: false) { _ in
                http(String(repeating: " ", count: 33000) + "<friendlyName>Поздно</friendlyName>")
            }
        }
        let events = await scan()
        #expect(events.last == .finished(.done))
        #expect(infos(events, at: ip(1)).isEmpty)
    }

    @Test func silentServerIsAbandonedOnTime() async {
        network.hosts = [ip(1): .init(mac: 1)]
        network.udpReply = { [self] packet in
            isSearch(packet) ? [ssdpReply(from: ip(1), location: "http://192.168.1.1/d.xml")] : []
        }
        // Соединение не устанавливается: этап ждёт 1,5 с, а не вечно.
        network.tcpServer = { _, _ in FakeTcpServer(connectDelay: nil) { _ in [] } }
        let events = await scan()
        #expect(events.last == .finished(.done))
        #expect(network.tcpRequests.isEmpty)
    }

    @Test func atMost64HostsAndEightRequestsAtOnce() async {
        let responders = (2...90).map(ip)
        for address in responders { network.hosts[address] = .init(mac: UInt8(address.rawValue & 0xFF)) }
        network.udpReply = { [self] packet in
            guard isSearch(packet) else { return [] }
            return responders.map { ssdpReply(from: $0, location: "http://\($0)/d.xml") }
        }
        network.tcpServer = { [self] _, _ in FakeTcpServer(responseDelay: 0.2) { _ in http(Self.description) } }
        let events = await scan()
        #expect(events.last == .finished(.done))
        #expect(network.tcpRequests.count == 64)
        #expect(network.maxOpenTCP == 8)
        #expect(events.contains(.progress(ScanProgress(stage: .upnp, completed: 64, total: 64))))
    }

    @Test func cancelDuringUpnpKeepsFound() async {
        network.hosts = [ip(1): .init(mac: 1)]
        network.udpReply = { [self] packet in
            isSearch(packet) ? [ssdpReply(from: ip(1), location: "http://192.168.1.1/d.xml")] : []
        }
        network.tcpServer = { _, _ in FakeTcpServer(connectDelay: nil) { _ in [] } }
        let current = Mutex<ScanSession?>(nil)
        let cancelled = Mutex(false)
        network.onTick = { [network] _ in
            guard !cancelled.withLock({ $0 }), network.openTCP > 0 else { return }
            // Виртуальный скан быстрее настоящего: ждём, пока тест получит объект сеанса.
            while true {
                if let session = current.withLock({ $0 }) {
                    cancelled.withLock { $0 = true }
                    return session.cancel()
                }
                usleep(100)
            }
        }
        let session = engine.start(on: interface, mode: .full)
        current.withLock { $0 = session }
        var events: [ScanEvent] = []
        for await event in session.events { events.append(event) }

        #expect(events.last == .finished(.cancelled))
        #expect(events.contains(.found(ip(1), mac(1))))
        #expect(!network.udpSent.contains(where: isProbe))
    }

    @Test func quickScanSkipsDiscovery() async {
        network.hosts = [ip(1): .init(mac: 1)]
        _ = await scan(.quick)
        #expect(!network.udpSent.contains { isSearch($0) || isProbe($0) })
    }

    // MARK: - WS-Discovery

    private func probeMatch(from source: IPv4Address, types: String?, xaddrs: String?, address: String?) -> UdpReply {
        var body = "<?xml version=\"1.0\"?><soap:Envelope><soap:Body><wsd:ProbeMatches><wsd:ProbeMatch>"
        if let address { body += "<wsa:EndpointReference><wsa:Address>\(address)</wsa:Address></wsa:EndpointReference>" }
        if let types { body += "<wsd:Types>\(types)</wsd:Types>" }
        if let xaddrs { body += "<wsd:XAddrs>\(xaddrs)</wsd:XAddrs>" }
        body += "</wsd:ProbeMatch></wsd:ProbeMatches></soap:Body></soap:Envelope>"
        return UdpReply(datagram: Datagram(address: source, port: 3702, bytes: Array(body.utf8)))
    }

    @Test func wsdTypesAndMetadataWithFallbackAddress() async throws {
        network.hosts = [ip(30): .init(mac: 30), ip(40): .init(mac: 40)]
        network.udpReply = { [self] packet in
            guard isProbe(packet) else { return [] }
            return [
                // XAddrs только с IPv6: адрес метаданных — по EPR на порту 5357.
                probeMatch(from: ip(30), types: "wsdp:Device pub:Computer", xaddrs: "http://[fe80::1]:5357/x", address: "urn:uuid:abc-1"),
                // XAddrs на чужой узел и без uuid в EPR — запрашивать нечего.
                probeMatch(from: ip(40), types: "wscn:ScanDeviceType", xaddrs: "http://192.168.1.99/x", address: "urn:other"),
                // Не ProbeMatch.
                UdpReply(datagram: Datagram(address: ip(40), port: 3702, bytes: Array("<Hello/>".utf8))),
            ]
        }
        network.tcpServer = { [self] _, _ in
            FakeTcpServer { _ in
                http("<soap:Envelope><soap:Body><wsx:Metadata><pub:Computer>DESKTOP-AB12/Workgroup:HOME</pub:Computer>"
                    + "<wsdp:FriendlyName>Компьютер</wsdp:FriendlyName></wsx:Metadata></soap:Body></soap:Envelope>")
            }
        }
        let events = await scan()

        #expect(events.last == .finished(.done))
        let request = try #require(network.tcpRequests.first)
        #expect(network.tcpRequests.count == 1)
        #expect(request.address == ip(30) && request.port == 5357)
        #expect(request.request.hasPrefix("POST /abc-1 HTTP/1.0\r\n"))
        #expect(request.request.contains("Content-Type: application/soap+xml\r\n"))
        #expect(request.request.contains("<wsa:To>urn:uuid:abc-1</wsa:To>"))
        #expect(request.request.contains("transfer/Get"))
        #expect(infos(events, at: ip(30)) == [
            .wsd(WsdInfo(types: ["wsdp:Device", "pub:Computer"])),
            .wsd(WsdInfo(friendlyName: "Компьютер", computer: "DESKTOP-AB12/Workgroup:HOME")),
        ])
        #expect(infos(events, at: ip(40)) == [.wsd(WsdInfo(types: ["wscn:ScanDeviceType"]))])
        #expect(network.udpSent.filter(isProbe).count == 2)
    }

    @Test func wsdUsesXAddrOfTheSameHost() async {
        network.hosts = [ip(30): .init(mac: 30)]
        network.udpReply = { [self] packet in
            guard isProbe(packet) else { return [] }
            return [probeMatch(
                from: ip(30), types: "wsdp:Device wprt:PrintDeviceType",
                xaddrs: "http://[fe80::1]/a http://192.168.1.30:80/WebServices/Device", address: "urn:uuid:p-1"
            )]
        }
        network.tcpServer = { [self] _, _ in FakeTcpServer { _ in http("<ModelName>Example Printer</ModelName>") } }
        let events = await scan()
        #expect(network.tcpRequests.first?.request.hasPrefix("POST /WebServices/Device HTTP/1.0\r\n") == true)
        #expect(infos(events, at: ip(30)).contains(.wsd(WsdInfo(model: "Example Printer"))))
    }
}
