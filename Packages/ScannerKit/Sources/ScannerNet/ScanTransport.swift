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
