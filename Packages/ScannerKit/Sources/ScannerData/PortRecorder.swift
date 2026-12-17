import Foundation
import OSLog
import ScannerCore

/// Пишет скан портов в историю сразу по каждому событию: при потере сети найденные порты остаются.
/// Порт удаляется только завершённым сканом, который его проверял и не нашёл открытым. Перенос `data/PortRecorder.kt`.
public actor PortRecorder {
    private static let log = Logger(subsystem: "ScannerKit", category: "history")

    private let store: HistoryStore
    private let deviceId: Int64
    private let profile: PortProfile
    private let now: @Sendable () -> Int64
    private var scanId: Int64?
    private var started = false
    private var open: Set<Int> = []
    private var counts: PortCounts?

    public init(store: HistoryStore, deviceId: Int64, profile: PortProfile, now: @escaping @Sendable () -> Int64 = { .now }) {
        self.store = store
        self.deviceId = deviceId
        self.profile = profile
        self.now = now
    }

    /// Запись о начале. Делается сама перед первым событием. Устройство могли объединить с другим —
    /// тогда скан не записывается.
    public func start() async throws {
        guard !started else { return }
        started = true
        try await logged {
            scanId = try await store.startPortScan(
                deviceId: deviceId, requestId: UUID().uuidString, profile: profile, now: now()
            )
        }
    }

    /// Ошибка не мешает записать следующие события.
    public func record(_ event: PortEvent) async throws {
        try await start()
        try await logged { try await write(event) }
    }

    private func write(_ event: PortEvent) async throws {
        guard let scanId else { return }
        switch event {
        case let .progress(progress):
            counts = progress.counts
        case let .open(port, guess):
            open.insert(Int(port))
            try await store.recordOpenPort(deviceId: deviceId, port: Int(port), guess: guess, now: now())
        case let .info(port, details):
            try await store.recordPortDetails(deviceId: deviceId, port: Int(port), details: details, now: now())
        case .error:
            break
        case let .finished(outcome):
            let (status, code): (ScanRecord.Status, String?) = switch outcome {
            case .done: (.done, nil)
            case .cancelled: (.cancelled, nil)
            case let .failed(failure): (.failed, failure.rawValue)
            }
            // Как на Android: у прерванного скана известно только, сколько портов проверено.
            try await store.finishPortScan(
                scanId, deviceId: deviceId, status: status, counts: status == .failed ? nil : counts,
                checked: counts?.checked, failureCode: code, profile: profile, open: open, now: now()
            )
            self.scanId = nil
        }
    }

    private func logged(_ work: () async throws -> Void) async throws {
        do {
            try await work()
        } catch {
            // Только тип ошибки: в тексте могут оказаться адреса.
            Self.log.error("Запись портов не удалась: \(String(describing: type(of: error)), privacy: .public)")
            throw error
        }
    }
}
