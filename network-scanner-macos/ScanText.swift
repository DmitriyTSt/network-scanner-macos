import Foundation
import ScannerCore

/// Тексты о ходе и итоге скана и ping.
extension ScanState {
    /// «ARP-обнаружение: 120 из 254 · найдено: 4», «Найдено устройств: 12».
    var subtitle: String {
        let count = foundCount
        switch status {
        case .running:
            if cancelRequested { return String(localized: "Отмена…") }
            guard let progress else { return String(localized: "Сканирование…") }
            // У mDNS нет счётчика: ответы приходят сами.
            guard progress.total > 0 else { return String(localized: "\(progress.stage.title) · найдено: \(count)") }
            return String(localized: "\(progress.stage.title): \(progress.completed) из \(progress.total) · найдено: \(count)")
        case .finished(.done): return String(localized: "Найдено устройств: \(count)")
        case .finished(.cancelled): return String(localized: "Отменено: \(count) уст. (неполный)")
        case .finished(.failed): return String(localized: "Прервано: \(count) уст. (неполный)")
        }
    }
}

extension ScanProgress.Stage {
    var title: String {
        switch self {
        case .discovery: String(localized: "ARP-обнаружение")
        case let .discoveryRetry(pass, passes) where passes > 1:
            String(localized: "Повторный ARP (проход \(pass) из \(passes))")
        case .discoveryRetry: String(localized: "Повторный ARP")
        case .wake: String(localized: "Проверка известных устройств")
        case .rtt: String(localized: "ICMP: время отклика")
        case .reverseDNS: String(localized: "Имена DNS")
        case .mdns: String(localized: "mDNS/Bonjour")
        case .netbios: String(localized: "NetBIOS")
        case .ssdp: String(localized: "SSDP")
        case .upnp: String(localized: "Описания UPnP")
        case .wsd: String(localized: "WS-Discovery")
        }
    }
}

extension ScanFailure {
    var text: String {
        switch self {
        case .noNetwork: String(localized: "Нет подходящей сети.")
        case .localNetworkDenied: String(localized: "Нет доступа к локальной сети.")
        case .networkLost: String(localized: "Соединение с сетью потеряно.")
        case .hostUnreachable: String(localized: "Устройство не ответило: оно выключено, спит или сменило адрес.")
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

extension AppModel.Operation {
    /// «Идёт другая операция: ping 192.168.1.5»
    var busyTitle: String {
        switch self {
        case let .scan(network): String(localized: "Идёт другая операция: сканирование сети «\(network)»")
        case let .ping(address): String(localized: "Идёт другая операция: ping \(address.description)")
        case let .ports(address): String(localized: "Идёт другая операция: скан портов \(address.description)")
        }
    }

    var busyText: String { String(localized: "\(busyTitle). Дождитесь завершения или отмените.") }
}

extension PingSample {
    /// «#1: 4,2 мс», «#2: нет ответа»
    var text: String {
        if let rtt { String(localized: "#\(number): \(rtt.millisecondsText)") } else { String(localized: "#\(number): нет ответа") }
    }
}

extension PingSummary {
    /// «Ответов: 3/4 · потери: 25%»
    var text: String { String(localized: "Ответов: \(received)/\(sent) · потери: \(lossPercent)%") }
}

extension Double {
    /// «4,2 мс»
    var millisecondsText: String {
        String(localized: "\(formatted(.number.precision(.fractionLength(1)))) мс")
    }
}
