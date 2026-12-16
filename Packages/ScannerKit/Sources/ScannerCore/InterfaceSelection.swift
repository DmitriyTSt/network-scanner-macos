/// Какой интерфейс сканировать по выбору пользователя.
public enum InterfaceSelection: Hashable, Sendable, Codable {
    case automatic
    /// Название хранится, чтобы назвать интерфейс, когда он отключён.
    case manual(name: String, title: String)

    public enum Resolution: Hashable, Sendable {
        case ready(NetworkInterface)
        /// Выбранный вручную интерфейс отключён. Сам собой выбор не меняется.
        case disconnected(name: String, title: String)
        case noNetwork
    }

    /// - Parameter interfaces: интерфейсы в порядке служб системы.
    public func resolve(in interfaces: [NetworkInterface]) -> Resolution {
        switch self {
        case .automatic:
            // Маршрут по умолчанию не подходит: при включённом VPN он указывает на туннель.
            let physical = interfaces.first { $0.supportsARP && ($0.kind == .wifi || $0.kind == .ethernet) }
            return physical.map(Resolution.ready) ?? .noNetwork
        case let .manual(name, title):
            let selected = interfaces.first { $0.supportsARP && $0.name == name }
            return selected.map(Resolution.ready) ?? .disconnected(name: name, title: title)
        }
    }
}
