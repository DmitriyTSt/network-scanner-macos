import Darwin
import Foundation
import ScannerCore
import Synchronization

/// Настоящая сеть.
final class SystemScanTransport: ScanTransport {
    /// Подключённые сокеты живут до ответа. Предел открытых файлов у приложения — 256.
    private static let maxRefusalSockets = 64

    private let interface: NetworkInterface
    private let index: UInt32
    private let discovery: Socket
    private let icmp: IcmpSocket
    private var refusalSockets: [(address: IPv4Address, socket: Socket)] = []
    /// Интерфейс для Network.framework: TLS-пробы должны идти через него, а не через VPN.
    private let tlsInterface = TlsInterface()

    let reachableTime = ArpTable.reachableTime

    init(interface: NetworkInterface) throws {
        self.interface = interface
        index = if_nametoindex(interface.name)
        guard index != 0 else { throw ScanFailure.noNetwork }
        discovery = try Socket(type: SOCK_DGRAM, interfaceIndex: index)
        icmp = try IcmpSocket(interfaceIndex: index)
        tlsInterface.start(name: interface.name)
    }

    var now: TimeInterval { MonotonicTime.now }
    var wallClock: Int { Darwin.time(nil) }

    func sleep(_ seconds: TimeInterval) async {
        try? await Task.sleep(for: .seconds(seconds), tolerance: .zero)
    }

    func linkStatus() -> LinkStatus {
        let current = InterfaceReader.ipv4Addresses()
        guard current.contains(where: {
            $0.name == interface.name && $0.address == interface.address && $0.flags & IFF_UP != 0
        }) else { return .lost }
        return LocalNetworkAccess.isAllowed(on: interface) ? .ready : .denied
    }

    func ownAddresses() -> Set<IPv4Address> {
        Set(InterfaceReader.ipv4Addresses().map(\.address))
    }

    func arpEntries() throws -> [ArpEntry] {
        try ArpTable.read(interfaceIndex: index)
    }

    func sendDiscovery(to address: IPv4Address) -> SendResult {
        result(discovery.send([0], to: address, port: LocalNetworkAccess.discardPort))
    }

    func sendEcho(to address: IPv4Address, sequence: UInt16) -> SendResult {
        result(icmp.send(to: address, sequence: sequence))
    }

    func sendRefusalProbe(to address: IPv4Address) {
        refusalSockets.removeAll { $0.address == address }
        guard refusalSockets.count < Self.maxRefusalSockets,
              let socket = try? Socket(type: SOCK_DGRAM, interfaceIndex: index),
              socket.connect(to: address, port: LocalNetworkAccess.discardPort) == 0,
              socket.send([0]) == 0
        else { return }
        refusalSockets.append((address, socket))
    }

    func receiveEchoes() -> [EchoReply] { icmp.takeReplies() }

    func receiveRefusals() -> [IPv4Address] {
        var refused: [IPv4Address] = []
        refusalSockets.removeAll { address, socket in
            var byte: UInt8 = 0
            let received = recv(socket.descriptor, &byte, 1, 0)
            // Любой ответ узла подтверждает, что он в сети.
            guard received >= 0 || errno == ECONNREFUSED else { return false }
            refused.append(address)
            return true
        }
        return refused
    }

    func openUDP(mdnsGroup: Bool) throws -> any UdpChannel {
        let socket = try Socket(type: SOCK_DGRAM, interfaceIndex: index)
        socket.setReceiveBuffer(1 << 18)
        try socket.setMulticast(interfaceIndex: index, ttl: 255)
        if mdnsGroup {
            // Привязка к адресу группы, а не ко всем: адресные ответы системному mDNSResponder остаются ему.
            try socket.bind(to: Mdns.group, port: Mdns.port)
            try socket.join(Mdns.group, interfaceIndex: index)
        }
        return SystemUdpChannel(socket: socket)
    }

    func connectTCP(to address: IPv4Address, port: UInt16) -> (any TcpConnection)? {
        guard let socket = try? Socket(type: SOCK_STREAM, interfaceIndex: index) else { return nil }
        let error = socket.connect(to: address, port: port)
        guard error == 0 || error == EINPROGRESS else { return nil }
        return SystemTcpConnection(socket: socket)
    }

    func openPort(_ port: UInt16, at address: IPv4Address) -> PortAttempt {
        // Чаще всего сокет не открывается из-за предела открытых файлов: порт повторится позже.
        guard let socket = try? Socket(type: SOCK_STREAM, interfaceIndex: index) else { return .busy }
        socket.abortOnClose()
        switch socket.connect(to: address, port: port) {
        case 0, EINPROGRESS: return .connecting(SystemTcpConnection(socket: socket))
        case ECONNREFUSED: return .refused
        case ENOBUFS, EAGAIN, EINTR, EADDRNOTAVAIL, EMFILE, ENFILE: return .busy
        default: return .failed
        }
    }

    func startTLS(to address: IPv4Address, port: UInt16) -> (any TlsProbe)? {
        SystemTlsProbe(address: address, port: port, interface: tlsInterface.current, kind: interface.kind)
    }

    private func result(_ error: Int32) -> SendResult {
        Self.result(error)
    }

    static func result(_ error: Int32) -> SendResult {
        switch error {
        case 0: .sent
        case ENOBUFS, EAGAIN, EINTR: .busy
        default: .rejected
        }
    }
}

private final class SystemUdpChannel: UdpChannel {
    private let socket: Socket

    init(socket: Socket) {
        self.socket = socket
    }

    func send(_ bytes: [UInt8], to address: IPv4Address, port: UInt16) -> SendResult {
        SystemScanTransport.result(socket.send(bytes, to: address, port: port))
    }

    func receive() -> [Datagram] { socket.receiveAll() }
}

private final class SystemTcpConnection: TcpConnection {
    private let socket: Socket

    init(socket: Socket) {
        self.socket = socket
    }

    func connectState() -> ConnectState {
        var descriptor = pollfd(fd: socket.descriptor, events: Int16(POLLOUT), revents: 0)
        let ready = poll(&descriptor, 1, 0)
        if ready < 0 { return errno == EINTR ? .pending : .failed }
        if ready == 0 { return .pending }
        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(socket.descriptor, SOL_SOCKET, SO_ERROR, &error, &length) == 0 else { return .failed }
        switch error {
        case 0: return .connected
        case ECONNREFUSED: return .refused
        default: return .failed
        }
    }

    func send(_ bytes: ArraySlice<UInt8>) -> Int? {
        let sent = bytes.withUnsafeBytes { Darwin.send(socket.descriptor, $0.baseAddress, $0.count, 0) }
        if sent >= 0 { return sent }
        return errno == EAGAIN || errno == EINTR ? 0 : nil
    }

    func receive() -> TcpRead {
        var buffer = [UInt8](repeating: 0, count: 16384)
        let count = recv(socket.descriptor, &buffer, buffer.count, 0)
        if count > 0 { return .data(Array(buffer[..<count])) }
        if count == 0 { return .closed }
        return errno == EAGAIN || errno == EINTR ? .pending : .failed
    }
}

enum MonotonicTime {
    static var now: TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }
}

/// ICMP echo через datagram-сокет: прав не требует.
///
/// Ответы читаются на отдельной очереди сразу по приходе, иначе шаг скана исказил бы время отклика.
final class IcmpSocket {
    private let socket: Socket
    private let identifier = UInt16.random(in: 1...UInt16.max)
    private let inbox = Inbox()
    private let source: any DispatchSourceRead

    private final class Inbox: Sendable {
        let replies = Mutex<[EchoReply]>([])
    }

    init(interfaceIndex: UInt32) throws {
        let socket = try Socket(type: SOCK_DGRAM, protocol: IPPROTO_ICMP, interfaceIndex: interfaceIndex)
        self.socket = socket
        let queue = DispatchQueue(label: "ScannerKit.ICMP", qos: .userInteractive)
        source = DispatchSource.makeReadSource(fileDescriptor: socket.descriptor, queue: queue)
        let descriptor = socket.descriptor
        source.setEventHandler { [inbox, identifier] in
            Self.receive(from: descriptor, identifier: identifier, into: inbox)
        }
        // Дескриптор нельзя закрыть раньше, чем источник закончит с ним работать.
        let retained = Unmanaged.passRetained(socket)
        let address = UInt(bitPattern: retained.toOpaque())
        source.setCancelHandler {
            Unmanaged<Socket>.fromOpaque(UnsafeRawPointer(bitPattern: address)!).release()
        }
        source.activate()
    }

    deinit { source.cancel() }

    func send(to address: IPv4Address, sequence: UInt16) -> Int32 {
        socket.send(IcmpPacket.echoRequest(identifier: identifier, sequence: sequence), to: address, port: 0)
    }

    func takeReplies() -> [EchoReply] {
        inbox.replies.withLock { replies in
            defer { replies.removeAll() }
            return replies
        }
    }

    private static func receive(from descriptor: Int32, identifier: UInt16, into inbox: Inbox) {
        var buffer = [UInt8](repeating: 0, count: 1500)
        while true {
            var sender = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &sender) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(descriptor, &buffer, buffer.count, 0, $0, &length)
                }
            }
            guard count > 0 else { return }
            let receivedAt = MonotonicTime.now
            guard let sequence = IcmpPacket.echoReplySequence(in: buffer[..<count], identifier: identifier) else { continue }
            let address = IPv4Address(rawValue: UInt32(bigEndian: sender.sin_addr.s_addr))
            inbox.replies.withLock {
                $0.append(EchoReply(address: address, sequence: sequence, receivedAt: receivedAt))
            }
        }
    }
}
