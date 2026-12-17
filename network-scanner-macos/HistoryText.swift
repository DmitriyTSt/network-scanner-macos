import Foundation
import ScannerCore
import ScannerData

/// Тексты истории.
extension NetworkRecord {
    /// Своё имя → SSID → «Ethernet · 192.168.1.0/24».
    var title: String { userName ?? ssid ?? defaultTitle }

    /// Название, если пользователь его не менял.
    var automaticTitle: String { ssid ?? defaultTitle }

    private var defaultTitle: String { "\(kindTitle) · \(subnet)" }

    var symbolName: String {
        switch kind {
        case .wifi: "wifi"
        case .ethernet: "cable.connector"
        case .other: "network"
        }
    }

    private var kindTitle: String {
        switch kind {
        case .wifi: "Wi-Fi"
        case .ethernet: "Ethernet"
        case .other: String(localized: "Сеть")
        }
    }
}

extension NetworkSummary {
    /// «192.168.1.0/24 · устройств: 12»
    var countText: String {
        let count = String(localized: "устройств: \(deviceCount)")
        // Подсеть уже может быть в имени.
        return network.userName == nil && network.ssid == nil ? count : "\(network.subnet) · \(count)"
    }

    /// «17.12 14:32 (неполный)»
    var timeText: String {
        lastScan.status.isPartial ? String(localized: "\(lastScan.timeText) (неполный)") : lastScan.timeText
    }
}

enum HistoryTime {
    private static let shortFormat = makeFormat("dd.MM HH:mm")
    private static let fullFormat = makeFormat("dd.MM.yyyy HH:mm")

    /// Дата и время: «19.11 14:32», с годом — если не текущий.
    /// - Parameter time: миллисекунды Unix.
    static func text(_ time: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(time) / 1000)
        let sameYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        return (sameYear ? shortFormat : fullFormat).string(from: date)
    }

    private static func makeFormat(_ pattern: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = pattern
        return formatter
    }
}

extension ScanRecord {
    var timeText: String { HistoryTime.text(startedAt) }

    var hint: String {
        status.isPartial
            ? String(localized: "Отсутствие устройства в неполном списке не означает, что оно отключено.")
            : String(localized: "Отсутствие устройства в списке не означает, что оно выключено: спящие устройства и сети с изоляцией клиентов (AP isolation) могут не отвечать.")
    }
}

extension NetworkSnapshot {
    /// «Последний скан: 19.11 14:32 · устройств: 12»
    var subtitle: String {
        guard let lastScan else { return String(localized: "Сеть ещё не сканировалась") }
        if lastScan.mode == .full {
            return lastScan.status.isPartial
                ? String(localized: "Последний полный скан: \(lastScan.timeText) · устройств: \(foundCount) (неполный)")
                : String(localized: "Последний полный скан: \(lastScan.timeText) · устройств: \(foundCount)")
        }
        return lastScan.status.isPartial
            ? String(localized: "Последний скан: \(lastScan.timeText) · устройств: \(foundCount) (неполный)")
            : String(localized: "Последний скан: \(lastScan.timeText) · устройств: \(foundCount)")
    }
}

extension AppModel.HistoryProblem {
    var text: String {
        switch self {
        case .unavailable: String(localized: "История недоступна. Результаты этого запуска не сохранятся.")
        case .writeFailed: String(localized: "Не удалось записать изменения в историю. Часть результатов может не сохраниться.")
        }
    }
}
