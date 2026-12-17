import Foundation
import OSLog
import ScannerCore

/// Пишет ход одного скана в историю сразу по каждому событию: при аварийном завершении найденное уже сохранено.
/// События нужно передавать строго по порядку.
public actor ScanRecorder {
    private static let log = Logger(subsystem: "ScannerKit", category: "history")

    private let store: HistoryStore
    private let mode: ScanRecord.Mode
    private let now: @Sendable () -> Int64
    private var active: (scanId: Int64, networkId: Int64)?

    public init(store: HistoryStore, mode: ScanRecord.Mode = .quick, now: @escaping @Sendable () -> Int64 = { .now }) {
        self.store = store
        self.mode = mode
        self.now = now
    }

    /// Сеть, к которой относится скан. `nil`, пока скан не начался.
    public var networkId: Int64? { active?.networkId }

    /// Ошибка не мешает записать следующие события.
    public func record(_ event: ScanEvent) async throws {
        do {
            try await write(event)
        } catch {
            // Только тип ошибки: в тексте могут оказаться адреса.
            Self.log.error("Запись в историю не удалась: \(String(describing: type(of: error)), privacy: .public), код \((error as NSError).code)")
            throw error
        }
    }

    private func write(_ event: ScanEvent) async throws {
        switch event {
        case let .started(interface):
            guard let identity = interface.networkIdentity else { return }
            active = try await store.startScan(
                on: interface, identity: identity, requestId: UUID().uuidString, mode: mode, now: now()
            )
        case let .found(ip, mac):
            try await found(ip, mac, rttMs: nil)
        case let .info(ip, mac, .icmp(rtt)):
            try await found(ip, mac, rttMs: rtt)
        case let .info(ip, mac, info):
            guard let active, let source = info.source else { return }
            let enrichment = EnrichmentParser.parse(info)
            guard !enrichment.isEmpty else { return }
            try await store.recordInfo(
                networkId: active.networkId, scanId: active.scanId, mac: mac, ip: ip, source: source, enrichment,
                now: now()
            )
        case .progress:
            break
        case let .finished(outcome):
            guard let active else { return }
            let (status, code): (ScanRecord.Status, String?) = switch outcome {
            case .done: (.done, nil)
            case .cancelled: (.cancelled, nil)
            case let .failed(failure): (.failed, failure.rawValue)
            }
            try await store.finishScan(active.scanId, status: status, failureCode: code, now: now())
        }
    }

    private func found(_ ip: IPv4Address, _ mac: MacAddress?, rttMs: Double?) async throws {
        guard let active else { return }
        try await store.recordFound(
            networkId: active.networkId, scanId: active.scanId, mac: mac, ip: ip, rttMs: rttMs, now: now()
        )
    }
}
