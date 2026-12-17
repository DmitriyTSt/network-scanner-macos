import Foundation
import ScannerCore
@testable import ScannerNet

/// Подставная сеть 192.168.1.0/24 с виртуальным временем. Ведёт себя как macOS по замерам docs/scanning.md §10:
/// на адрес со свежей записью новый ARP-запрос не уходит.
final class FakeNetwork: ScanTransport, @unchecked Sendable {
    struct Host {
        var mac: UInt8
        var answersARP = true
        var answersICMP = true
        var refusesUDP = false
    }

    static let epoch = 1_700_000_000

    var hosts: [IPv4Address: Host] = [:]
    var table: [IPv4Address: ArpEntry] = [:]
    var link: (TimeInterval) -> LinkStatus = { _ in .ready }
    var own: Set<IPv4Address> = []
    /// Вызывается на каждом шаге виртуального времени.
    var onTick: (TimeInterval) -> Void = { _ in }
    var sendResult: (TimeInterval) -> SendResult = { _ in .sent }
    var echoResult: (TimeInterval) -> SendResult = { _ in .sent }
    var readFails = false

    /// Сколько ждать ответа на echo с данным номером. `nil` — ответа не будет.
    var echoDelay: (UInt16) -> TimeInterval? = { _ in 0.004 }

    /// Ответы на UDP-запрос. `multicast` уходит слушателям группы mDNS, остальные — отправителю.
    var udpReply: (UdpPacket) -> [UdpReply] = { _ in [] }
    private(set) var udpSent: [UdpPacket] = []
    private var channels: [FakeUdpChannel] = []

    /// HTTP-серверы узлов. `nil` — соединение отклонено.
    var tcpServer: (IPv4Address, UInt16) -> FakeTcpServer? = { _, _ in nil }
    private(set) var tcpRequests: [(address: IPv4Address, port: UInt16, request: String)] = []
    fileprivate(set) var openTCP = 0
    private(set) var maxOpenTCP = 0

    /// Как отвечает порт узла на SYN.
    enum PortReply {
        case open, refused, silent, failed
    }

    /// Ответ порта; номер попытки — с единицы.
    var portReply: (IPv4Address, UInt16, Int) -> PortReply = { _, _, _ in .refused }
    var portDelay: TimeInterval = 0.004
    /// Нет свободных дескрипторов.
    var portBusy: (TimeInterval) -> Bool = { _ in false }
    private(set) var portAttempts: [UInt16: Int] = [:]
    fileprivate(set) var livePorts = 0
    private(set) var maxLivePorts = 0

    /// Сертификат порта. `nil` — рукопожатие не удалось.
    var tlsCertificate: (IPv4Address, UInt16) -> PortDetails? = { _, _ in nil }
    var tlsDelay: TimeInterval = 0.05
    private(set) var tlsStarted: [UInt16] = []
    fileprivate(set) var liveProbes = 0
    private(set) var maxLiveProbes = 0

    private(set) var echoes: [(sequence: UInt16, at: TimeInterval)] = []
    private(set) var discoveries: [IPv4Address] = []
    private(set) var now: TimeInterval = 0
    private var answers: [(at: TimeInterval, address: IPv4Address)] = []
    private var echoReplies: [EchoReply] = []
    private var refusals: [IPv4Address] = []

    var wallClock: Int { Self.epoch + Int(now) }
    let reachableTime = 120

    func sleep(_ seconds: TimeInterval) async {
        now += seconds
        onTick(now)
        await Task.yield()
    }

    /// Между сканами.
    func advance(_ seconds: TimeInterval) {
        now += seconds
        discoveries = []
    }

    func linkStatus() -> LinkStatus { link(now) }
    func ownAddresses() -> Set<IPv4Address> { own }

    func arpEntries() throws -> [ArpEntry] {
        if readFails { throw ArpTable.ReadError() }
        for answer in answers where answer.at <= now {
            guard let host = hosts[answer.address] else { continue }
            table[answer.address] = ArpEntry(address: answer.address, mac: mac(host.mac), confirmedAt: wallClock)
        }
        answers.removeAll { $0.at <= now }
        return Array(table.values)
    }

    func sendDiscovery(to address: IPv4Address) -> SendResult {
        let result = sendResult(now)
        guard result == .sent else { return result }
        discoveries.append(address)
        resolve(address)
        return .sent
    }

    func sendEcho(to address: IPv4Address, sequence: UInt16) -> SendResult {
        let result = echoResult(now)
        guard result == .sent else { return result }
        echoes.append((sequence, now))
        resolve(address)
        if hosts[address]?.answersICMP == true, let delay = echoDelay(sequence) {
            echoReplies.append(EchoReply(address: address, sequence: sequence, receivedAt: now + delay))
        }
        // Чужой ответ с нашим номером: адрес не совпадает.
        echoReplies.append(EchoReply(address: IPv4Address("192.168.1.250")!, sequence: sequence, receivedAt: now))
        return .sent
    }

    func sendRefusalProbe(to address: IPv4Address) {
        if hosts[address]?.refusesUDP == true { refusals.append(address) }
    }

    func receiveEchoes() -> [EchoReply] {
        // Короткая задержка меньше шага скана и отдаётся сразу, длинная — когда придёт время.
        let ready = echoReplies.filter { $0.receivedAt <= now + 0.005 }
        echoReplies.removeAll { $0.receivedAt <= now + 0.005 }
        return ready
    }

    func receiveRefusals() -> [IPv4Address] {
        defer { refusals = [] }
        return refusals
    }

    func openUDP(mdnsGroup: Bool) throws -> any UdpChannel {
        let channel = FakeUdpChannel(network: self, isGroup: mdnsGroup)
        channels.append(channel)
        return channel
    }

    func connectTCP(to address: IPv4Address, port: UInt16) -> (any TcpConnection)? {
        guard let server = tcpServer(address, port) else { return nil }
        openTCP += 1
        maxOpenTCP = max(maxOpenTCP, openTCP)
        probeStarted()
        return FakeTcpConnection(network: self, address: address, port: port, server: server)
    }

    func openPort(_ port: UInt16, at address: IPv4Address) -> PortAttempt {
        if portBusy(now) { return .busy }
        let attempt = portAttempts[port, default: 0] + 1
        portAttempts[port] = attempt
        livePorts += 1
        maxLivePorts = max(maxLivePorts, livePorts)
        return .connecting(FakePortConnection(network: self, reply: portReply(address, port, attempt), at: now + portDelay))
    }

    func startTLS(to address: IPv4Address, port: UInt16) -> (any TlsProbe)? {
        tlsStarted.append(port)
        probeStarted()
        return FakeTlsProbe(network: self, certificate: tlsCertificate(address, port), at: now + tlsDelay)
    }

    private func probeStarted() {
        liveProbes += 1
        maxLiveProbes = max(maxLiveProbes, liveProbes)
    }

    fileprivate func received(_ request: [UInt8], at address: IPv4Address, port: UInt16) {
        tcpRequests.append((address, port, String(decoding: request, as: UTF8.self)))
    }

    /// Пакет, который сам приходит в группу mDNS, без запроса.
    func announce(_ datagram: Datagram, at time: TimeInterval) {
        for channel in channels where channel.isGroup { channel.pending.append((time, datagram)) }
    }

    fileprivate func send(_ packet: UdpPacket, from channel: FakeUdpChannel) -> SendResult {
        let result = sendResult(now)
        guard result == .sent else { return result }
        udpSent.append(packet)
        for reply in udpReply(packet) {
            let targets = reply.multicast ? channels.filter(\.isGroup) : [channel]
            for target in targets { target.pending.append((now + reply.delay, reply.datagram)) }
        }
        return .sent
    }

    private func resolve(_ address: IPv4Address) {
        if let confirmedAt = table[address]?.confirmedAt, wallClock - confirmedAt < reachableTime { return }
        if hosts[address]?.answersARP == true { answers.append((now + 0.05, address)) }
    }
}

struct UdpPacket {
    let to: IPv4Address
    let port: UInt16
    let bytes: [UInt8]
    let at: TimeInterval
}

struct UdpReply {
    var delay: TimeInterval = 0.02
    let datagram: Datagram
    var multicast = false
}

final class FakeUdpChannel: UdpChannel {
    unowned let network: FakeNetwork
    let isGroup: Bool
    var pending: [(at: TimeInterval, datagram: Datagram)] = []

    init(network: FakeNetwork, isGroup: Bool) {
        self.network = network
        self.isGroup = isGroup
    }

    func send(_ bytes: [UInt8], to address: IPv4Address, port: UInt16) -> SendResult {
        network.send(UdpPacket(to: address, port: port, bytes: bytes, at: network.now), from: self)
    }

    func receive() -> [Datagram] {
        let ready = pending.filter { $0.at <= network.now }.map(\.datagram)
        pending.removeAll { $0.at <= network.now }
        return ready
    }
}

struct FakeTcpServer {
    /// `nil` — соединение так и не установится.
    var connectDelay: TimeInterval? = 0.01
    var responseDelay: TimeInterval = 0.02
    /// Сколько байт отдаётся за одно чтение.
    var chunk = 4096
    /// Закрыть соединение после ответа.
    var closes = true
    var response: (String) -> [UInt8]
}

final class FakeTcpConnection: TcpConnection {
    unowned let network: FakeNetwork
    let address: IPv4Address
    let port: UInt16
    let server: FakeTcpServer
    private let openedAt: TimeInterval
    private var request: [UInt8] = []
    private var answer: [UInt8]?
    private var answeredAt: TimeInterval = 0

    init(network: FakeNetwork, address: IPv4Address, port: UInt16, server: FakeTcpServer) {
        self.network = network
        self.address = address
        self.port = port
        self.server = server
        openedAt = network.now
    }

    deinit {
        network.openTCP -= 1
        network.liveProbes -= 1
    }

    func connectState() -> ConnectState {
        guard let delay = server.connectDelay, network.now >= openedAt + delay else { return .pending }
        return .connected
    }

    func send(_ bytes: ArraySlice<UInt8>) -> Int? {
        request += bytes
        network.received(request, at: address, port: port)
        answer = server.response(String(decoding: request, as: UTF8.self))
        answeredAt = network.now + server.responseDelay
        return bytes.count
    }

    func receive() -> TcpRead {
        guard var answer, network.now >= answeredAt else { return .pending }
        if answer.isEmpty { return server.closes ? .closed : .pending }
        let chunk = Array(answer.prefix(server.chunk))
        answer.removeFirst(chunk.count)
        self.answer = answer
        return .data(chunk)
    }
}

/// Соединение проверки порта: ответ приходит в назначенное время.
final class FakePortConnection: TcpConnection {
    unowned let network: FakeNetwork
    let reply: FakeNetwork.PortReply
    let at: TimeInterval

    init(network: FakeNetwork, reply: FakeNetwork.PortReply, at: TimeInterval) {
        self.network = network
        self.reply = reply
        self.at = at
    }

    deinit { network.livePorts -= 1 }

    func connectState() -> ConnectState {
        guard network.now >= at else { return .pending }
        switch reply {
        case .open: return .connected
        case .refused: return .refused
        case .silent: return .pending
        case .failed: return .failed
        }
    }

    func send(_ bytes: ArraySlice<UInt8>) -> Int? { nil }
    func receive() -> TcpRead { .failed }
}

final class FakeTlsProbe: TlsProbe {
    unowned let network: FakeNetwork
    let certificate: PortDetails?
    let at: TimeInterval

    init(network: FakeNetwork, certificate: PortDetails?, at: TimeInterval) {
        self.network = network
        self.certificate = certificate
        self.at = at
    }

    deinit { network.liveProbes -= 1 }

    func result() -> PortDetails?? { network.now >= at ? .some(certificate) : nil }
}

func mac(_ last: UInt8) -> MacAddress { MacAddress(bytes: [0x00, 0x11, 0x22, 0x33, 0x44, last])! }
func ip(_ last: Int) -> IPv4Address { IPv4Address("192.168.1.\(last)")! }
