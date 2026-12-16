import Foundation
import ScannerCore
import Synchronization

/// Быстрый скан подсети. Один движок живёт всё время работы приложения: он помнит, какие узлы умеют отвечать.
public final class ScanEngine: Sendable {
    private let responders = ResponderMemory()
    private let makeTransport: @Sendable (NetworkInterface) throws -> any ScanTransport

    public convenience init() {
        self.init { try SystemScanTransport(interface: $0) }
    }

    init(makeTransport: @escaping @Sendable (NetworkInterface) throws -> any ScanTransport) {
        self.makeTransport = makeTransport
    }

    /// Начинает скан. Правило «одна операция за раз» соблюдает вызывающий.
    public func start(on interface: NetworkInterface) -> ScanSession {
        ScanSession { [responders, makeTransport] emit in
            if let failure = ScanLimits.failure(for: interface) { throw failure }
            let scan = QuickScan(
                interface: interface,
                transport: try makeTransport(interface),
                responders: responders,
                emit: emit
            )
            try await scan.run()
        }
    }
}

/// Идущий скан.
///
/// Отменяется сама работа, а не чтение событий: если отменить задачу, читающую `AsyncStream`,
/// поток закроется раньше, чем придёт завершающее событие.
public final class ScanSession: Sendable {
    public let events: AsyncStream<ScanEvent>

    private let task: Task<Void, Never>
    private let interruption: Interruption

    private final class Interruption: Sendable {
        let failure = Mutex<ScanFailure?>(nil)
    }

    init(_ work: @escaping @Sendable (_ emit: @escaping (ScanEvent) -> Void) async throws -> Void) {
        let (events, continuation) = AsyncStream<ScanEvent>.makeStream()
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
            continuation.yield(.finished(outcome))
            continuation.finish()
        }
    }

    public func cancel() { task.cancel() }

    /// Прерывает скан по внешней причине: сон Mac, смена сети.
    public func interrupt(_ failure: ScanFailure) {
        interruption.failure.withLock { $0 = $0 ?? failure }
        task.cancel()
    }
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
