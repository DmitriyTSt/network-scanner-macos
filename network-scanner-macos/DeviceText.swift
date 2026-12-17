import Foundation
import ScannerCore
import ScannerData

/// Тексты и значки устройства.
extension DeviceType {
    var title: String {
        switch self {
        case .router: String(localized: "Роутер")
        case .phone: String(localized: "Телефон")
        case .laptop: String(localized: "Ноутбук")
        case .computer: String(localized: "Компьютер")
        case .tablet: String(localized: "Планшет")
        case .tv: String(localized: "Телевизор")
        case .printer: String(localized: "Принтер")
        case .camera: String(localized: "Камера")
        case .smartHome: String(localized: "Умный дом")
        case .console: String(localized: "Игровая консоль")
        case .nas: "NAS"
        case .other: String(localized: "Другое")
        }
    }

    var symbolName: String {
        switch self {
        case .router: "wifi.router"
        case .phone: "smartphone"
        case .laptop: "laptopcomputer"
        case .computer: "desktopcomputer"
        case .tablet: "ipad"
        case .tv: "tv"
        case .printer: "printer"
        case .camera: "web.camera"
        case .smartHome: "lightbulb"
        case .console: "gamecontroller"
        case .nas: "externaldrive.connected.to.line.below"
        case .other: "ellipsis.circle"
        }
    }

    /// Значок, когда тип не задан.
    static let unknownSymbolName = "questionmark.circle"
}

extension DeviceItem {
    /// Имя → производитель → «Неизвестное устройство».
    var title: String { shownName ?? vendor ?? String(localized: "Неизвестное устройство") }

    /// Имя с MAC: два «неизвестных» устройства иначе не различить.
    var titleWithMac: String { device.mac.map { "\(title) (\($0))" } ?? title }

    /// Тип пользователя, иначе автоматический при средней и высокой уверенности.
    var typeTitle: String { shownType?.title ?? String(localized: "Тип не задан") }

    var symbolName: String { shownType?.symbolName ?? DeviceType.unknownSymbolName }

    var hasRandomMac: Bool { device.mac?.isRandom == true }

    var macText: String {
        guard let mac = device.mac else { return String(localized: "MAC неизвестен") }
        return mac.isRandom ? "\(mac) (r)" : mac.description
    }

    var vendorText: String {
        vendor ?? (hasRandomMac
            ? String(localized: "не определяется (случайный MAC)")
            : String(localized: "неизвестен"))
    }
}

extension HistoryMerger.Presence {
    var text: String {
        switch self {
        case .found: String(localized: "Найдено в последнем скане")
        case .new: String(localized: "Новое: впервые найдено в последнем скане")
        case .pending: String(localized: "Пока не найдено в идущем скане")
        case .notDetected: String(localized: "Не обнаружено в последнем скане")
        case .unchecked: String(localized: "Не проверено: последний скан неполный")
        }
    }
}
