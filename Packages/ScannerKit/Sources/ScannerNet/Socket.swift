import Darwin
import ScannerCore

/// Неблокирующий IPv4-сокет, привязанный к интерфейсу. Без привязки пакеты могли бы уйти в VPN.
final class Socket {
    struct OpenError: Error {}

    let descriptor: Int32

    init(type: Int32, protocol proto: Int32 = 0, interfaceIndex: UInt32) throws {
        descriptor = socket(AF_INET, type, proto)
        guard descriptor >= 0 else { throw OpenError() }
        var index = interfaceIndex
        var on: Int32 = 1
        // Без SO_NOSIGPIPE запись при запрете локальной сети завершает процесс.
        guard setsockopt(descriptor, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size)) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0,
              fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0
        else { throw OpenError() } // дескриптор закроет deinit
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    /// - Returns: 0 или код ошибки.
    func send(_ bytes: [UInt8], to address: IPv4Address, port: UInt16) -> Int32 {
        withAddress(address, port: port) { pointer, length in
            sendto(descriptor, bytes, bytes.count, 0, pointer, length) < 0 ? errno : 0
        }
    }

    /// - Returns: 0 или код ошибки.
    func connect(to address: IPv4Address, port: UInt16) -> Int32 {
        withAddress(address, port: port) { pointer, length in
            Darwin.connect(descriptor, pointer, length) < 0 ? errno : 0
        }
    }

    /// Порт 5353 занят системой, поэтому сокет делит его с ней.
    func bind(to address: IPv4Address, port: UInt16) throws {
        var on: Int32 = 1
        guard setsockopt(descriptor, SOL_SOCKET, SO_REUSEPORT, &on, socklen_t(MemoryLayout<Int32>.size)) == 0,
              withAddress(address, port: port, { Darwin.bind(descriptor, $0, $1) }) == 0
        else { throw OpenError() }
    }

    /// Multicast уходит через интерфейс скана, а не через VPN.
    func setMulticast(interfaceIndex: UInt32, ttl: UInt8) throws {
        var request = ip_mreqn()
        request.imr_ifindex = Int32(interfaceIndex)
        var ttl = ttl
        guard setsockopt(descriptor, IPPROTO_IP, IP_MULTICAST_IF, &request, socklen_t(MemoryLayout<ip_mreqn>.size)) == 0,
              setsockopt(descriptor, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size)) == 0
        else { throw OpenError() }
    }

    func join(_ group: IPv4Address, interfaceIndex: UInt32) throws {
        var request = ip_mreqn()
        request.imr_multiaddr.s_addr = group.rawValue.bigEndian
        request.imr_ifindex = Int32(interfaceIndex)
        guard setsockopt(descriptor, IPPROTO_IP, IP_ADD_MEMBERSHIP, &request, socklen_t(MemoryLayout<ip_mreqn>.size)) == 0
        else { throw OpenError() }
    }

    /// Закрытие сбрасывает соединение (RST): после проверки порта не остаётся TIME_WAIT.
    func abortOnClose() {
        var value = linger(l_onoff: 1, l_linger: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_LINGER, &value, socklen_t(MemoryLayout<linger>.size))
    }

    /// Ответы приходят пачкой между шагами скана: буфер побольше, чтобы ни один не потерялся.
    func setReceiveBuffer(_ size: Int32) {
        var size = size
        setsockopt(descriptor, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Всё, что накопилось. Сокет неблокирующий.
    func receiveAll() -> [Datagram] {
        var datagrams: [Datagram] = []
        var buffer = [UInt8](repeating: 0, count: 9000)
        while true {
            var sender = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &sender) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(descriptor, &buffer, buffer.count, 0, $0, &length)
                }
            }
            guard count > 0 else { return datagrams }
            datagrams.append(Datagram(
                address: IPv4Address(rawValue: UInt32(bigEndian: sender.sin_addr.s_addr)),
                port: UInt16(bigEndian: sender.sin_port),
                bytes: Array(buffer[..<count])
            ))
        }
    }

    /// - Returns: 0 или код ошибки.
    func send(_ bytes: [UInt8]) -> Int32 {
        Darwin.send(descriptor, bytes, bytes.count, 0) < 0 ? errno : 0
    }

    private func withAddress<T>(_ address: IPv4Address, port: UInt16, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        var value = sockaddr_in()
        value.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        value.sin_family = sa_family_t(AF_INET)
        value.sin_port = port.bigEndian
        value.sin_addr.s_addr = address.rawValue.bigEndian
        return withUnsafePointer(to: value) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }
}
