import Foundation
import ScannerCore
import Synchronization

/// Скан подсети и ping. Один движок живёт всё время работы приложения: он помнит, какие узлы умеют отвечать.
public final class ScanEngine: Sendable {
    private let responders = ResponderMemory()
    private let makeTransport: @Sendable (NetworkInterface) throws -> any ScanTransport

    public convenience init() {
        // Окно скана портов держит сотню соединений, а приложению из Finder дано 256 дескрипторов.
        FileLimit.raise()
        self.init { try SystemScanTransport(interface: $0) }
    }

    init(makeTransport: @escaping @Sendable (NetworkInterface) throws -> any ScanTransport) {
        self.makeTransport = makeTransport
    }

    /// Начинает скан. Правило «одна операция за раз» соблюдает вызывающий.
    /// - Parameter known: адреса известных по истории устройств сети, свежие первыми. Полный скан будит
    ///   те из них, что не нашлись.
    public func start(on interface: NetworkInterface, mode: ScanRecord.Mode = .quick, known: [IPv4Address] = []) -> ScanSession {
        ScanSession(finished: ScanEvent.finished) { [responders, makeTransport] emit in
            if let failure = ScanLimits.failure(for: interface) { throw failure }
            let scan = NetworkScan(
                interface: interface,
                mode: mode,
                known: known,
                transport: try makeTransport(interface),
                responders: responders,
                emit: emit
            )
            try await scan.run()
        }
    }

    /// Начинает ping одного узла: 4 пакета с интервалом 1 с.
    public func startPing(to address: IPv4Address, on interface: NetworkInterface) -> PingSession {
        PingSession(finished: PingEvent.finished) { [makeTransport] emit in
            try await Ping(address: address, transport: try makeTransport(interface), emit: emit).run()
        }
    }

    /// Начинает скан TCP-портов одного узла.
    /// - Parameter mac: MAC узла из истории: по нему видно, умеет ли узел отвечать сам.
    public func startPorts(
        to address: IPv4Address, mac: MacAddress?, profile: PortProfile, on interface: NetworkInterface
    ) -> PortSession {
        PortSession(finished: PortEvent.finished) { [responders, makeTransport] emit in
            try await PortScan(
                address: address, mac: mac, profile: profile, transport: try makeTransport(interface),
                responders: responders, emit: emit
            ).run()
        }
    }
}

public typealias ScanSession = OperationSession<ScanEvent>
public typealias PingSession = OperationSession<PingEvent>
public typealias PortSession = OperationSession<PortEvent>

/// То, что можно остановить, не зная вида операции.
public protocol RunningOperation: AnyObject, Sendable {
    func cancel()
    /// Прерывает операцию по внешней причине: сон Mac, смена сети.
    func interrupt(_ failure: ScanFailure)
}

/// Идущая операция: скан или ping.
///
/// Отменяется сама работа, а не чтение событий: если отменить задачу, читающую `AsyncStream`,
/// поток закроется раньше, чем придёт завершающее событие.
public final class OperationSession<Event: Sendable>: RunningOperation {
    public let events: AsyncStream<Event>

    private let task: Task<Void, Never>
    private let interruption: Interruption

    init(
        finished: @escaping @Sendable (ScanOutcome) -> Event,
        _ work: @escaping @Sendable (_ emit: @escaping (Event) -> Void) async throws -> Void
    ) {
        let (events, continuation) = AsyncStream<Event>.makeStream()
        let interruption = Interruption()
        self.events = events
        self.interruption = interruption
        task = Task.detached(priority: .userInitiated) {
            let outcome: ScanOutcome
            do {
                try await work { continuation.yield($0) }
                outcome = .done
            } catch let failure as ScanFailure {
                outcome = .failed(failure)
            } catch is CancellationError {
                outcome = interruption.failure.withLock { $0 }.map(ScanOutcome.failed) ?? .cancelled
            } catch {
                outcome = .failed(.internalError)
            }
            continuation.yield(finished(outcome))
            continuation.finish()
        }
    }

    public func cancel() { task.cancel() }

    public func interrupt(_ failure: ScanFailure) {
        interruption.failure.withLock { $0 = $0 ?? failure }
        task.cancel()
    }
}

private final class Interruption: Sendable {
    let failure = Mutex<ScanFailure?>(nil)
}

/// Узлы, которые хоть раз ответили сами, а не только на ARP.
///
/// Ушедший узел до трёх минут неотличим по ARP-таблице от живого, который на всё остальное молчит.
/// Если узел раньше отвечал, а теперь молчит, он ушёл (docs/scanning.md §4.1).
final class ResponderMemory: Sendable {
    private let macs = Mutex<Set<MacAddress>>([])

    func insert(_ mac: MacAddress) { macs.withLock { _ = $0.insert(mac) } }
    func contains(_ mac: MacAddress) -> Bool { macs.withLock { $0.contains(mac) } }
}
