import Foundation
import ScannerCore

/// Тексты для показа интерфейса и его сети.
extension NetworkInterface {
    /// «Wi-Fi», «USB 10/100/1000 LAN»; у виртуальных интерфейсов без названия — вид.
    var title: String {
        displayName ?? kindTitle
    }

    /// «Wi-Fi · en0»
    var titleWithName: String { "\(title) · \(name)" }

    /// «192.168.1.0/24»; если адресов узлов в подсети нет — «10.8.0.2/32».
    var subnetText: String {
        subnet?.description ?? "\(address)/\(mask.prefixLength)"
    }

    /// Имя сети: SSID, иначе «Wi-Fi · 192.168.1.0/24».
    var networkTitle: String {
        ssid ?? "\(kindTitle) · \(subnetText)"
    }

    /// Строка под именем сети: подсеть, а если она уже в имени — интерфейс.
    var networkSubtitle: String {
        ssid == nil ? titleWithName : subnetText
    }

    var symbolName: String {
        switch kind {
        case .wifi: "wifi"
        case .ethernet: "cable.connector"
        case .bridge: "rectangle.connected.to.line.below"
        case .vpn: "lock.shield"
        case .other: "network"
        }
    }

    private var kindTitle: String {
        switch kind {
        case .wifi: "Wi-Fi"
        case .ethernet: "Ethernet"
        case .bridge: String(localized: "Мост")
        case .vpn: "VPN"
        case .other: String(localized: "Сеть")
        }
    }

    /// Имя сети с учётом истории: своё → SSID → «Wi-Fi · 192.168.1.0/24».
    func networkTitle(in network: NetworkRecord?) -> String {
        network?.userName ?? ssid ?? network?.ssid ?? networkTitle
    }

    func networkSubtitle(in network: NetworkRecord?) -> String {
        networkTitle(in: network) == networkTitle && ssid == nil ? titleWithName : subnetText
    }
}
