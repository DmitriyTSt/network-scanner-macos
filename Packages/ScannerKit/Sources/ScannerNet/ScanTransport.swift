import Foundation
import ScannerCore

/// Всё, что скану нужно от системы: сеть, ARP-таблица и часы. В тестах подменяется.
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
