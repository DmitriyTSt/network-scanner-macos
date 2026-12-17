/// Ход и итог скана: складывается из событий по порядку. Сами устройства показываются из истории.
public struct ScanState: Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case running
        case finished(ScanOutcome)
    }

    public private(set) var interface: NetworkInterface
    public let mode: ScanRecord.Mode
    public private(set) var status = Status.running
    public private(set) var progress: ScanProgress?
    public var cancelRequested = false

    /// Несколько IP с одним MAC — одно устройство. MAC неизвестен, если узел ответил раньше ARP.
    private var found: [IPv4Address: MacAddress?] = [:]

    public init(interface: NetworkInterface, mode: ScanRecord.Mode = .quick) {
        self.interface = interface
        self.mode = mode
    }

    public var isRunning: Bool { status == .running }

    public var foundCount: Int {
        Set(found.values.compactMap(\.self)).count + found.values.count { $0 == nil }
    }

    public var failure: ScanFailure? {
        if case let .finished(.failed(failure)) = status { failure } else { nil }
    }

    public mutating func apply(_ event: ScanEvent) {
        guard isRunning else { return }
        switch event {
        case let .started(interface):
            self.interface = interface
        case let .found(address, mac):
            found[address] = mac
        case let .info(address, mac, _):
            if let mac {
                found[address] = mac
            } else if found[address] == nil {
                found[address] = .some(nil)
            }
        case let .progress(progress):
            self.progress = progress
        case let .finished(outcome):
            status = .finished(outcome)
            progress = nil
        }
    }
}
