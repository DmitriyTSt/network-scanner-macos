/// Состояние идущего или последнего скана: складывается из событий по порядку.
public struct ScanState: Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case running
        case finished(ScanOutcome)
    }

    public struct Device: Hashable, Sendable, Identifiable {
        public let address: IPv4Address
        public let mac: MacAddress
        /// Время ответа на ICMP echo, мс. Молчание узла ошибкой не считается.
        public var rtt: Double?

        public var id: IPv4Address { address }
    }

    public let interface: NetworkInterface
    public private(set) var status = Status.running
    public private(set) var progress: ScanProgress?
    /// По возрастанию IP как числа.
    public private(set) var devices: [Device] = []
    public var cancelRequested = false

    public init(interface: NetworkInterface) {
        self.interface = interface
    }

    public var isRunning: Bool { status == .running }

    public var failure: ScanFailure? {
        if case let .finished(.failed(failure)) = status { failure } else { nil }
    }

    /// Отменён или прерван: отсутствие устройства в списке ни о чём не говорит.
    public var isPartial: Bool {
        switch status {
        case .running, .finished(.done): false
        case .finished(.cancelled), .finished(.failed): true
        }
    }

    public mutating func apply(_ event: ScanEvent) {
        guard isRunning else { return }
        switch event {
        case .started:
            break
        case let .found(address, mac):
            let index = devices.firstIndex { $0.address >= address } ?? devices.endIndex
            guard index == devices.endIndex || devices[index].address != address else { return }
            devices.insert(Device(address: address, mac: mac), at: index)
        case let .info(address, _, .icmp(rtt)):
            guard let index = devices.firstIndex(where: { $0.address == address }) else { return }
            devices[index].rtt = rtt
        case let .progress(progress):
            self.progress = progress
        case let .finished(outcome):
            status = .finished(outcome)
            progress = nil
        }
    }
}
