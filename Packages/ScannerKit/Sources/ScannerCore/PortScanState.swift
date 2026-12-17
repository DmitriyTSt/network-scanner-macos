import Foundation

/// Ход и итог скана портов: складывается из событий по порядку. Перенос `PortScanState` из `session/SessionState.kt`.
public struct PortScanState: Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case running
        case finished(ScanOutcome)
    }

    public struct OpenPort: Hashable, Sendable, Identifiable {
        public let port: UInt16
        public let guess: String?
        public var details: PortDetails?

        public var id: UInt16 { port }
    }

    public let deviceId: Int64
    public let address: IPv4Address
    public let profile: PortProfile
    public let startedAt: Date
    public private(set) var status = Status.running
    public private(set) var progress: PortProgress?
    /// По номеру порта.
    public private(set) var open: [OpenPort] = []
    public private(set) var errorPorts: [UInt16] = []
    public var cancelRequested = false

    public init(deviceId: Int64, address: IPv4Address, profile: PortProfile, startedAt: Date) {
        self.deviceId = deviceId
        self.address = address
        self.profile = profile
        self.startedAt = startedAt
    }

    public var isRunning: Bool { status == .running }

    public var counts: PortCounts? { progress?.counts }

    /// Проверено портов (без проб).
    public var checked: Int { progress?.counts.checked ?? 0 }

    public mutating func apply(_ event: PortEvent) {
        guard isRunning else { return }
        switch event {
        case let .progress(value):
            progress = value
        case let .open(port, guess):
            guard !open.contains(where: { $0.port == port }) else { return }
            open.append(OpenPort(port: port, guess: guess))
            open.sort { $0.port < $1.port }
        case let .error(port):
            if !errorPorts.contains(port) { errorPorts.append(port) }
        case let .info(port, details):
            guard let index = open.firstIndex(where: { $0.port == port }) else { return }
            open[index].details = open[index].details?.merged(with: details) ?? details
        case let .finished(outcome):
            status = .finished(outcome)
        }
    }

    /// Оценка оставшегося времени по фактической скорости, секунды. `nil` — пока данных мало (`portScanEtaMs`).
    public func remaining(at now: Date) -> TimeInterval? {
        guard isRunning, let progress, progress.stage == .ports else { return nil }
        let elapsed = now.timeIntervalSince(startedAt)
        let done = progress.completed
        guard done >= 40, elapsed >= 3, done < progress.total else { return nil }
        return elapsed * Double(progress.total - done) / Double(done)
    }

    /// Процент для плашки: проверка портов — до 100, пробы — без процента (`portScanPercent`).
    public var percent: Int? {
        guard let progress, progress.stage == .ports, progress.total > 0 else { return nil }
        return progress.completed * 100 / progress.total
    }
}
