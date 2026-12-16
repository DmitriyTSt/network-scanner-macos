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
