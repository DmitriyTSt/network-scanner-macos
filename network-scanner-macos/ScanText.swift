import Foundation
import ScannerCore

/// Тексты о ходе и итоге скана.
extension ScanState {
    /// «ARP-обнаружение: 120 из 254 · найдено: 4», «Найдено устройств: 12».
    var subtitle: String {
        let count = devices.count
        switch status {
        case .running:
            if cancelRequested { return String(localized: "Отмена…") }
            guard let progress else { return String(localized: "Сканирование…") }
            return String(localized: "\(progress.stage.title): \(progress.completed) из \(progress.total) · найдено: \(count)")
        case .finished(.done): return String(localized: "Найдено устройств: \(count)")
        case .finished(.cancelled): return String(localized: "Отменено: \(count) уст. (неполный)")
        case .finished(.failed): return String(localized: "Прервано: \(count) уст. (неполный)")
        }
    }

    var hint: String {
        isPartial
            ? String(localized: "Отсутствие устройства в неполном списке не означает, что оно отключено.")
            : String(localized: "Отсутствие устройства в списке не означает, что оно выключено: спящие устройства и сети с изоляцией клиентов (AP isolation) могут не отвечать.")
    }
}

extension ScanProgress.Stage {
    var title: String {
        switch self {
        case .discovery: String(localized: "ARP-обнаружение")
        case .discoveryRetry: String(localized: "Повторный ARP")
        case .rtt: String(localized: "ICMP: время отклика")
        }
    }
}

extension ScanFailure {
    var text: String {
        switch self {
        case .noNetwork: String(localized: "Нет подходящей сети.")
        case .localNetworkDenied: String(localized: "Нет доступа к локальной сети.")
        case .networkLost: String(localized: "Соединение с сетью потеряно.")
        case .subnetTooLarge: String(localized: "Подсеть слишком большая: сканируется не больше 4096 адресов.")
        case .subnetUnsupported: String(localized: "В подсети нет адресов для сканирования.")
        case .internalError: String(localized: "Внутренняя ошибка приложения.")
        }
    }
}

extension ScanOutcome {
    var noticeText: String {
        switch self {
        case .done: ""
        case .cancelled: String(localized: "Сканирование отменено. Список неполный.")
        case let .failed(failure): String(localized: "Сканирование прервано: \(failure.text)")
        }
    }
}
