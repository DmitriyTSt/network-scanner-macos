/// Событие скана портов. Последним всегда приходит ровно одно `finished`.
/// Перенос `port_result`, `port_info` и `progress` из `docs/protocol.md` §9 Android-проекта.
public enum PortEvent: Hashable, Sendable {
    case progress(PortProgress)
    case open(port: UInt16, guess: String?)
    /// Соединение не удалось по другой причине, чем отказ или тайм-аут.
    case error(port: UInt16)
    case info(port: UInt16, PortDetails)
    case finished(ScanOutcome)
}

public struct PortProgress: Hashable, Sendable {
    public enum Stage: Hashable, Sendable {
        /// Проверка портов.
        case ports
        /// HTTP- и TLS-пробы открытых портов.
        case probes
    }

    public let stage: Stage
    public let completed: Int
    public let total: Int
    /// Итог проверки портов на этот момент.
    public let counts: PortCounts

    public init(stage: Stage, completed: Int, total: Int, counts: PortCounts) {
        self.stage = stage
        self.completed = completed
        self.total = total
        self.counts = counts
    }
}

/// Счётчики проверки портов. «Не ответили» — нет ответа за 0,6 с, это не доказательство фильтрации.
public struct PortCounts: Hashable, Sendable {
    public var open = 0
    public var closed = 0
    public var timeouts = 0
    public var errors = 0

    public init(open: Int = 0, closed: Int = 0, timeouts: Int = 0, errors: Int = 0) {
        self.open = open
        self.closed = closed
        self.timeouts = timeouts
        self.errors = errors
    }

    public var checked: Int { open + closed + timeouts + errors }
}
