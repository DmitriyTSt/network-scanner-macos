/// Запись ARP-таблицы системы.
public struct ArpEntry: Hashable, Sendable {
    public let address: IPv4Address
    /// `nil`, пока узел не ответил на ARP-запрос.
    public let mac: MacAddress?
    /// Когда узел последний раз подтвердил адрес, секунды Unix. `nil` у постоянных записей: их возраст неизвестен.
    public let confirmedAt: Int?

    public init(address: IPv4Address, mac: MacAddress?, confirmedAt: Int?) {
        self.address = address
        self.mac = mac
        self.confirmedAt = confirmedAt
    }
}

/// Решает, говорит ли запись ARP-таблицы о том, что узел сейчас в сети (docs/scanning.md §4.1).
public struct ArpFreshness: Sendable {
    public enum Verdict: Hashable, Sendable {
        /// Узел ответил на ARP во время скана.
        case confirmed
        /// Подтверждена до скана, но недавно: новый ARP-запрос система ещё не отправляет.
        case recent
        /// Старая, незавершённая или постоянная: о присутствии узла не говорит.
        case stale
    }

    /// Срок записи система отдаёт с точностью до секунды, и он сам собой сдвигается на ±1 с.
    private static let jitter = 2

    private let scanStart: Int
    private let recentWindow: Int
    private let before: [IPv4Address: ArpEntry]

    /// - Parameters:
    ///   - snapshot: таблица до начала скана.
    ///   - scanStart: время начала скана, секунды Unix.
    ///   - reachableTime: `net.link.ether.inet.arp_llreach_base`. Система берёт случайный срок до полутора таких.
    public init(snapshot: [ArpEntry], scanStart: Int, reachableTime: Int) {
        before = Dictionary(snapshot.map { ($0.address, $0) }, uniquingKeysWith: { first, _ in first })
        self.scanStart = scanStart
        recentWindow = reachableTime * 3 / 2
    }

    public func verdict(for entry: ArpEntry, now: Int) -> Verdict {
        guard let mac = entry.mac, let confirmedAt = entry.confirmedAt else { return .stale }
        if confirmedAt >= scanStart - Self.jitter {
            guard let old = before[entry.address], old.mac == mac, let oldConfirmedAt = old.confirmedAt else { return .confirmed }
            if confirmedAt > oldConfirmedAt + Self.jitter { return .confirmed }
        }
        return now - confirmedAt <= recentWindow + Self.jitter ? .recent : .stale
    }
}
