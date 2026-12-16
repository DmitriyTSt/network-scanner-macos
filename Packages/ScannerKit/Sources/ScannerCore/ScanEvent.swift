/// Событие скана сети. Последним всегда приходит ровно одно `finished`.
public enum ScanEvent: Hashable, Sendable {
    /// Проверки пройдены, скан начался. При ошибке до начала этого события нет.
    /// Интерфейс дополнен MAC шлюза, если его удалось узнать.
    case started(NetworkInterface)
    case found(IPv4Address, MacAddress)
    case info(IPv4Address, MacAddress, DeviceInfo)
    case progress(ScanProgress)
    case finished(ScanOutcome)
}

/// Сведения об уже найденном узле, по одному случаю на источник.
public enum DeviceInfo: Hashable, Sendable {
    /// Время ответа на ICMP echo, мс.
    case icmp(rtt: Double)
}

public struct ScanProgress: Hashable, Sendable {
    public enum Stage: Hashable, Sendable {
        case discovery, discoveryRetry, rtt
    }

    public let stage: Stage
    public let completed: Int
    public let total: Int

    public init(stage: Stage, completed: Int, total: Int) {
        self.stage = stage
        self.completed = completed
        self.total = total
    }
}

public enum ScanOutcome: Hashable, Sendable {
    case done, cancelled
    case failed(ScanFailure)
}

/// Причины незавершённого скана (docs/scanning.md §9).
public enum ScanFailure: String, Error, Hashable, Sendable {
    case noNetwork = "NO_NETWORK"
    case localNetworkDenied = "LOCAL_NETWORK_DENIED"
    case networkLost = "NETWORK_LOST"
    case subnetTooLarge = "SUBNET_TOO_LARGE"
    case subnetUnsupported = "SUBNET_UNSUPPORTED"
    case internalError = "INTERNAL_ERROR"
}

/// Пределы размера подсети.
public enum ScanLimits {
    /// Если адресов больше, скан нужно подтвердить.
    public static let confirmationThreshold = 1024
    public static let maximumHosts = 4096

    /// `nil`, если интерфейс можно сканировать.
    public static func failure(for interface: NetworkInterface) -> ScanFailure? {
        guard interface.supportsARP else { return .noNetwork }
        guard let subnet = interface.subnet else { return .subnetUnsupported }
        return subnet.hostCount > maximumHosts ? .subnetTooLarge : nil
    }

    public static func needsConfirmation(for interface: NetworkInterface) -> Bool {
        guard failure(for: interface) == nil, let subnet = interface.subnet else { return false }
        return subnet.hostCount > confirmationThreshold
    }
}
