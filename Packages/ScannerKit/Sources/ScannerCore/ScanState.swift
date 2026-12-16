/// Ход и итог скана: складывается из событий по порядку. Сами устройства показываются из истории.
public struct ScanState: Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case running
        case finished(ScanOutcome)
    }

    public private(set) var interface: NetworkInterface
    public private(set) var status = Status.running
    public private(set) var progress: ScanProgress?
    public var cancelRequested = false

    /// Несколько IP с одним MAC — одно устройство.
    private var found: Set<MacAddress> = []

    public init(interface: NetworkInterface) {
        self.interface = interface
    }

    public var isRunning: Bool { status == .running }

    public var foundCount: Int { found.count }

    public var failure: ScanFailure? {
        if case let .finished(.failed(failure)) = status { failure } else { nil }
    }

    public mutating func apply(_ event: ScanEvent) {
        guard isRunning else { return }
        switch event {
        case let .started(interface):
            self.interface = interface
        case let .found(_, mac), let .info(_, mac, _):
            found.insert(mac)
        case let .progress(progress):
            self.progress = progress
        case let .finished(outcome):
            status = .finished(outcome)
            progress = nil
        }
    }
}
