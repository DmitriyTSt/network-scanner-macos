import Darwin
import ScannerCore

/// Доступ приложения к локальной сети.
///
/// При запрете обычный `sendto` сообщает об успехе, хотя пакет не уходит. Отказ виден только на подключённом
/// UDP-сокете: `EPIPE`. Пока открыт системный диалог, признак тот же, что и при отказе (docs/scanning.md §4.2).
public enum LocalNetworkAccess {
    /// Отправляет одну датаграмму шлюзу. Первый вызов показывает системный диалог.
    public static func isAllowed(on interface: NetworkInterface) -> Bool {
        let index = if_nametoindex(interface.name)
        guard index != 0, let subnet = interface.subnet,
              let socket = try? Socket(type: SOCK_DGRAM, interfaceIndex: index)
        else { return true }
        let target = interface.gateway.flatMap { subnet.contains($0) ? $0 : nil } ?? subnet.host(at: 0)
        let error = socket.connect(to: target, port: discardPort)
        return (error == 0 ? socket.send([0]) : error) != EPIPE
    }

    /// Порт 9 (discard): ответ не ожидается, отказ порта подтверждает присутствие узла.
    static let discardPort: UInt16 = 9
}
