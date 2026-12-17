import Foundation
import ScannerCore

/// Куда идёт ответ HTTP: разбор XML или заголовков.
protocol HttpSink {
    var isComplete: Bool { get }
    mutating func feed(_ bytes: some Sequence<UInt8>)
}

extension XmlExtractor: HttpSink {}
extension HttpHead: HttpSink {}

/// Один ограниченный HTTP/1.0-запрос к узлу сети. Ответ не хранится, а сразу идёт в разборщик.
/// Перенос `nodemcu/src/http_fetch.cpp`: пределы по времени соединения, общему времени и байтам.
final class HttpFetch<Sink: HttpSink> {
    /// Номер записи в таблице этапа.
    let entry: Int
    private(set) var sink: Sink
    private let connection: any TcpConnection
    private var unsent: ArraySlice<UInt8>
    private let startedAt: TimeInterval
    private var connected = false
    private var bytes = 0

    init?(entry: Int, url: HttpURL, request: [UInt8], sink: Sink, transport: any ScanTransport) {
        guard let connection = transport.connectTCP(to: url.address, port: url.port) else { return nil }
        self.entry = entry
        self.connection = connection
        self.sink = sink
        unsent = request[...]
        startedAt = transport.now
    }

    /// `true`, когда запрос закончен: ответ прочитан, превышен предел или ошибка.
    func step(now: TimeInterval) -> Bool {
        let elapsed = now - startedAt
        if !connected {
            switch connection.connectState() {
            case .pending: return elapsed > ScanTiming.httpConnect
            case .refused, .failed: return true
            case .connected: connected = true
            }
        }
        if !unsent.isEmpty {
            guard let sent = connection.send(unsent) else { return true }
            unsent = unsent.dropFirst(sent)
        }
        while true {
            switch connection.receive() {
            case let .data(chunk):
                let taken = chunk.prefix(ScanTiming.httpMaxBytes - bytes)
                bytes += taken.count
                sink.feed(taken)
                if sink.isComplete || bytes >= ScanTiming.httpMaxBytes { return true }
            case .pending:
                return elapsed > ScanTiming.httpTotal
            case .closed, .failed:
                return true
            }
        }
    }

    /// GET без тела или POST с телом. HTTP/1.0: без chunked, соединение закрывает сервер.
    static func request(_ url: HttpURL, body: String? = nil, contentType: String? = nil) -> [UInt8] {
        var text = "\(body == nil ? "GET" : "POST") \(url.path) HTTP/1.0\r\n"
            + "Host: \(url.address):\(url.port)\r\n"
            + "User-Agent: network-scanner-macos\r\nAccept: */*\r\nConnection: close\r\n"
        if let body {
            text += "Content-Type: \(contentType ?? "text/xml")\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        } else {
            text += "\r\n"
        }
        return Array(text.utf8)
    }
}

extension NetworkScan {
    /// Узел, у которого есть что запросить по HTTP.
    struct DiscoveryEntry {
        let address: IPv4Address
        var url: String
        /// SSDP: LOCATION корневого устройства. WSD: адрес конечной точки (EPR) для `wsa:To`.
        var extra: String
    }

    // MARK: - SSDP

    /// M-SEARCH `ssdp:all` и сбор ответов 3 с. Описание берётся только с того же узла, который ответил:
    /// чужие адреса не запрашиваются.
    func ssdp() async throws -> [DiscoveryEntry] {
        // Сокет не открылся — этап пропускается, как в прошивке.
        guard let channel = try? transport.openUDP(mdnsGroup: false) else { return [] }
        let search = Ssdp.mSearch(st: "ssdp:all", mx: 2)
        var entries: [DiscoveryEntry] = []
        var roots: Set<IPv4Address> = []
        let started = transport.now
        var repeated = false
        progress(.ssdp, 0, 0, force: true)
        _ = channel.send(search, to: Ssdp.group, port: Ssdp.port)

        while true {
            try tick()
            for datagram in channel.receive() {
                guard accepts(datagram.address), let response = Ssdp.Response(datagram.bytes) else { continue }
                heard(from: datagram.address)
                let fits = response.location.utf8.count < ScanTiming.locationCapacity
                if fits, HttpURL(response.location)?.address == datagram.address {
                    let isRoot = response.st.lowercased() == "upnp:rootdevice"
                    if let index = entries.firstIndex(where: { $0.address == datagram.address }) {
                        if isRoot, roots.insert(datagram.address).inserted { entries[index].url = response.location }
                    } else if entries.count < ScanTiming.discoveryMaxHosts {
                        entries.append(DiscoveryEntry(address: datagram.address, url: response.location, extra: ""))
                        if isRoot { roots.insert(datagram.address) }
                    }
                }
                if !response.server.isEmpty { report(.ssdp(server: response.server), about: datagram.address) }
            }
            let elapsed = transport.now - started
            if !repeated, elapsed >= ScanTiming.ssdpRepeat {
                repeated = true // UDP теряется: M-SEARCH повторяется
                _ = channel.send(search, to: Ssdp.group, port: Ssdp.port)
            }
            progress(.ssdp, 0, 0)
            if elapsed >= ScanTiming.ssdpCollect { return entries }
            await transport.sleep(ScanTiming.step)
        }
    }

    /// Описания устройств UPnP по LOCATION.
    func upnp(_ entries: [DiscoveryEntry]) async throws {
        let tags = ["friendlyName", "manufacturer", "modelName", "modelNumber", "modelDescription", "deviceType"]
        try await fetchAll(entries, stage: .upnp, tags: tags) { entry in
            HttpURL(entry.url).map { ($0, HttpFetch<XmlExtractor>.request($0)) }
        } handle: { entry, x in
            let info = UpnpInfo(
                friendlyName: x.value(0), manufacturer: x.value(1), model: x.value(2), modelNumber: x.value(3),
                modelDescription: x.value(4), deviceType: x.value(5)
            )
            if !info.isEmpty { report(.upnp(info), about: entry.address) }
        }
    }

    // MARK: - WS-Discovery

    /// Probe на группу 239.255.255.250:3702 и сбор ProbeMatch 3 с.
    func wsd() async throws -> [DiscoveryEntry] {
        // Сокет не открылся — этап пропускается, как в прошивке.
        guard let channel = try? transport.openUDP(mdnsGroup: false) else { return [] }
        let probe = Array(Self.wsdProbe(messageId: UUID().uuidString.lowercased()).utf8)
        var entries: [DiscoveryEntry] = []
        let started = transport.now
        var repeated = false
        progress(.wsd, 0, 0, force: true)
        _ = channel.send(probe, to: Ssdp.group, port: ScanTiming.wsdPort)

        while true {
            try tick()
            for datagram in channel.receive() where accepts(datagram.address) {
                var x = XmlExtractor(tags: ["Types", "XAddrs", "Address"])
                x.feed(datagram.bytes)
                guard x.has(0) || x.has(1) else { continue } // не ProbeMatch
                heard(from: datagram.address)
                var index = entries.firstIndex { $0.address == datagram.address }
                if index == nil, entries.count < ScanTiming.discoveryMaxHosts {
                    entries.append(DiscoveryEntry(address: datagram.address, url: "", extra: ""))
                    index = entries.count - 1
                }
                if let index { Self.update(&entries[index], with: x) }
                if let types = x.value(0) {
                    let list = types.split(separator: " ").prefix(ScanTiming.wsdMaxTypes).map(String.init)
                    report(.wsd(WsdInfo(types: list)), about: datagram.address)
                }
            }
            let elapsed = transport.now - started
            if !repeated, elapsed >= ScanTiming.wsdRepeat {
                repeated = true // повтор Probe с тем же MessageID, как требует WS-Discovery
                _ = channel.send(probe, to: Ssdp.group, port: ScanTiming.wsdPort)
            }
            progress(.wsd, 0, 0)
            if elapsed >= ScanTiming.wsdCollect { return entries }
            await transport.sleep(ScanTiming.step)
        }
    }

    /// XAddrs — список через пробел: берётся первый адрес на том же узле. Если его нет (бывает имя или IPv6),
    /// Windows и wsdd публикуют метаданные по `http://<ip>:5357/<uuid>`.
    private static func update(_ entry: inout DiscoveryEntry, with x: XmlExtractor) {
        if entry.url.isEmpty, let list = x.value(1) {
            entry.url = list.split(separator: " ").map(String.init).first {
                HttpURL($0)?.address == entry.address && $0.utf8.count < ScanTiming.locationCapacity
            } ?? ""
        }
        if entry.extra.isEmpty, let address = x.value(2), address.utf8.count < ScanTiming.endpointCapacity {
            entry.extra = address
        }
        if entry.url.isEmpty, entry.extra.lowercased().hasPrefix("urn:uuid:") {
            entry.url = "http://\(entry.address):5357/\(entry.extra.dropFirst(9))"
        }
    }

    /// WS-Transfer Get: метаданные устройства, у Windows — имя компьютера (`pub:Computer`).
    func wsdGet(_ entries: [DiscoveryEntry]) async throws {
        let tags = ["FriendlyName", "Manufacturer", "ModelName", "Computer"]
        try await fetchAll(entries.filter { !$0.url.isEmpty }, stage: .wsd, tags: tags) { entry in
            HttpURL(entry.url).map { url in
                let body = Self.wsdGet(to: entry.extra.isEmpty ? entry.url : entry.extra, messageId: UUID().uuidString.lowercased())
                return (url, HttpFetch<XmlExtractor>.request(url, body: body, contentType: "application/soap+xml"))
            }
        } handle: { entry, x in
            let info = WsdInfo(friendlyName: x.value(0), manufacturer: x.value(1), model: x.value(2), computer: x.value(3))
            if !info.isEmpty { report(.wsd(info), about: entry.address) }
        }
    }

    static func wsdProbe(messageId: String) -> String {
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
            + "<soap:Envelope xmlns:soap=\"http://www.w3.org/2003/05/soap-envelope\" "
            + "xmlns:wsa=\"http://schemas.xmlsoap.org/ws/2004/08/addressing\" "
            + "xmlns:wsd=\"http://schemas.xmlsoap.org/ws/2005/04/discovery\">"
            + "<soap:Header><wsa:To>urn:schemas-xmlsoap-org:ws:2005:04:discovery</wsa:To>"
            + "<wsa:Action>http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</wsa:Action>"
            + "<wsa:MessageID>urn:uuid:\(messageId)</wsa:MessageID></soap:Header>"
            + "<soap:Body><wsd:Probe/></soap:Body></soap:Envelope>"
    }

    static func wsdGet(to endpoint: String, messageId: String) -> String {
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
            + "<soap:Envelope xmlns:soap=\"http://www.w3.org/2003/05/soap-envelope\" "
            + "xmlns:wsa=\"http://schemas.xmlsoap.org/ws/2004/08/addressing\">"
            + "<soap:Header><wsa:To>\(Self.escapeXML(endpoint))</wsa:To>"
            + "<wsa:Action>http://schemas.xmlsoap.org/ws/2004/09/transfer/Get</wsa:Action>"
            + "<wsa:MessageID>urn:uuid:\(messageId)</wsa:MessageID>"
            + "<wsa:ReplyTo><wsa:Address>http://schemas.xmlsoap.org/ws/2004/08/addressing/role/anonymous"
            + "</wsa:Address></wsa:ReplyTo></soap:Header><soap:Body/></soap:Envelope>"
    }

    /// Адрес пришёл от узла уже раскрытым: «&» в нём снова нужно экранировать.
    private static func escapeXML(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
    }

    // MARK: - Общее окно HTTP

    /// Запросы к записям таблицы, не больше `httpParallel` одновременно.
    private func fetchAll(
        _ entries: [DiscoveryEntry],
        stage: ScanProgress.Stage,
        tags: [String],
        request: (DiscoveryEntry) -> (HttpURL, [UInt8])?,
        handle: (DiscoveryEntry, XmlExtractor) -> Void
    ) async throws {
        guard !entries.isEmpty else { return }
        var next = 0
        var done = 0
        var active: [HttpFetch<XmlExtractor>] = []
        progress(stage, 0, entries.count, force: true)
        while true {
            try tick()
            while active.count < ScanTiming.httpParallel, next < entries.count {
                if let (url, bytes) = request(entries[next]),
                   let fetch = HttpFetch(
                       entry: next, url: url, request: bytes, sink: XmlExtractor(tags: tags), transport: transport
                   ) {
                    active.append(fetch)
                } else {
                    done += 1
                }
                next += 1
            }
            let now = transport.now
            active.removeAll { fetch in
                guard fetch.step(now: now) else { return false }
                done += 1
                handle(entries[fetch.entry], fetch.sink)
                return true
            }
            progress(stage, done, entries.count)
            if active.isEmpty, next >= entries.count { break }
            await transport.sleep(ScanTiming.step)
        }
        progress(stage, entries.count, entries.count, force: true)
    }
}
