/// Событие ping. Последним всегда приходит ровно одно `finished`.
public enum PingEvent: Hashable, Sendable {
    case sample(PingSample)
    case finished(ScanOutcome)
}

/// Судьба одного пакета.
public struct PingSample: Hashable, Sendable, Identifiable {
    /// Номер пакета, с единицы.
    public let number: Int
    /// Время ответа, мс. `nil` — ответа нет.
    public let rtt: Double?

    public var id: Int { number }

    public init(number: Int, rtt: Double?) {
        self.number = number
        self.rtt = rtt
    }
}

public struct PingSummary: Hashable, Sendable {
    public let sent: Int
    public let received: Int

    /// Потери в процентах с округлением до целого, как в `ping_stats.cpp`.
    public var lossPercent: Int {
        guard sent > 0, received < sent else { return 0 }
        return ((sent - received) * 200 + sent) / (2 * sent)
    }

    public init(sent: Int, received: Int) {
        self.sent = sent
        self.received = received
    }
}

/// Ход и итог ping: складывается из событий по порядку.
public struct PingState: Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case running
        case finished(ScanOutcome)
    }

    public let deviceId: Int64
    public let address: IPv4Address
    public private(set) var status = Status.running
    public private(set) var samples: [PingSample] = []
    public var cancelRequested = false

    public init(deviceId: Int64, address: IPv4Address) {
        self.deviceId = deviceId
        self.address = address
    }

    public var isRunning: Bool { status == .running }

    /// Только у завершённого ping: по отменённому судить о потерях нельзя.
    public var summary: PingSummary? {
        guard status == .finished(.done) else { return nil }
        return PingSummary(sent: samples.count, received: samples.count { $0.rtt != nil })
    }

    public mutating func apply(_ event: PingEvent) {
        guard isRunning else { return }
        switch event {
        case let .sample(sample): samples.append(sample)
        case let .finished(outcome): status = .finished(outcome)
        }
    }
}
