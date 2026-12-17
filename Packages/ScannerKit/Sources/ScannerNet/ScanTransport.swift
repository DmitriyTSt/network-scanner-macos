import Foundation
import ScannerCore

/// Всё, что скану и ping нужно от системы: сеть, ARP-таблица и часы. В тестах подменяется.
protocol ScanTransport: AnyObject {
    /// Монотонное время, секунды.
    var now: TimeInterval { get }
    /// Секунды Unix: в них система отдаёт сроки ARP-записей.
    var wallClock: Int { get }
    var reachableTime: Int { get }
    func sleep(_ seconds: TimeInterval) async

    func linkStatus() -> LinkStatus
    /// Адреса Mac на всех интерфейсах.
    func ownAddresses() -> Set<IPv4Address>
    func arpEntries() throws -> [ArpEntry]

    /// Датаграмма, ради которой система отправит ARP-запрос.
    func sendDiscovery(to address: IPv4Address) -> SendResult
    func sendEcho(to address: IPv4Address, sequence: UInt16) -> SendResult
    /// Датаграмма с подключённого сокета: закрытый порт узла ответит отказом.
    func sendRefusalProbe(to address: IPv4Address)

    func receiveEchoes() -> [EchoReply]
    func receiveRefusals() -> [IPv4Address]

    /// UDP-сокет на обычном порту для запросов DNS, mDNS и NetBIOS.
    /// - Parameter mdnsGroup: вместо этого слушать группу 224.0.0.251:5353 вместе с системой.
    func openUDP(mdnsGroup: Bool) throws -> any UdpChannel

    /// Неблокирующее TCP-соединение для описаний UPnP, WS-Transfer Get и HTTP-проб. `nil` — сокет не открылся
    /// или узел сразу отказал.
    func connectTCP(to address: IPv4Address, port: UInt16) -> (any TcpConnection)?

    /// Начало проверки порта. Соединение закрывается сбросом (RST), без TIME_WAIT.
    func openPort(_ port: UInt16, at address: IPv4Address) -> PortAttempt

    /// TLS-рукопожатие ради сертификата. Доверие не проверяется, соединение закрывается сразу после сертификата.
    /// `nil` — проба не началась.
    func startTLS(to address: IPv4Address, port: UInt16) -> (any TlsProbe)?
}

enum PortAttempt {
    case connecting(any TcpConnection)
    case refused
    /// Нет дескрипторов или буферов: порт нужно повторить позже.
    case busy
    case failed
}

enum ConnectState: Equatable {
    case pending
    case connected
    /// Узел ответил отказом (RST).
    case refused
    case failed
}

/// TLS-проба. Закрывается вместе с объектом.
protocol TlsProbe: AnyObject {
    /// `nil` — ещё идёт. Внутри — сведения сертификата или `nil`, если сертификата нет.
    func result() -> PortDetails??
}

/// TCP-соединение этапа. Закрывается вместе с объектом.
protocol TcpConnection: AnyObject {
    func connectState() -> ConnectState
    /// Сколько байт ушло. `nil` — ошибка.
    func send(_ bytes: ArraySlice<UInt8>) -> Int?
    func receive() -> TcpRead
}

enum TcpRead: Equatable {
    case data([UInt8])
    /// Пока ничего нет.
    case pending
    /// Узел закрыл соединение.
    case closed
    case failed
}

/// UDP-сокет этапа: отправка и накопленные ответы. Закрывается вместе с объектом.
protocol UdpChannel: AnyObject {
    func send(_ bytes: [UInt8], to address: IPv4Address, port: UInt16) -> SendResult
    func receive() -> [Datagram]
}

struct Datagram: Sendable {
    let address: IPv4Address
    let port: UInt16
    let bytes: [UInt8]
}

/// Адреса и порты mDNS.
enum Mdns {
    static let group = IPv4Address(rawValue: 0xE000_00FB) // 224.0.0.251
    static let port: UInt16 = 5353
}

extension ScanTransport {
    private static var accessAttempts: Int { 3 }

    /// Первое обращение к сети показывает системный диалог. До согласия операция не начинается:
    /// иначе скан закончился бы пустым списком.
    func checkAccess() async throws {
        for attempt in 1...Self.accessAttempts {
            try Task.checkCancellation()
            switch linkStatus() {
            case .ready: return
            case .lost: throw ScanFailure.networkLost
            case .denied where attempt == Self.accessAttempts: throw ScanFailure.localNetworkDenied
            case .denied: await sleep(0.3)
            }
        }
    }

    /// Доступ и соединение посреди операции.
    func checkLink() throws {
        switch linkStatus() {
        case .ready: break
        case .denied: throw ScanFailure.localNetworkDenied
        case .lost: throw ScanFailure.networkLost
        }
    }
}

enum LinkStatus {
    case ready
    case denied
    /// Интерфейс отключён или его адрес изменился.
    case lost
}

enum SendResult {
    case sent
    /// Очередь отправки заполнена: адрес нужно повторить.
    case busy
    /// Ошибка одного адреса, например узел недоступен. Скан продолжается.
    case rejected
}

struct EchoReply: Sendable {
    let address: IPv4Address
    let sequence: UInt16
    let receivedAt: TimeInterval
}
