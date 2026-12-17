import Foundation


/// Источник сетевых сведений. Значения хранятся в базе, как в Android-проекте.
public enum InfoSource: String, CaseIterable, Hashable, Sendable {
    case dns, mdns, netbios, ssdp, upnp, wsd
}

/// Виды сетевых имён (колонка `device_name.kind`).
public enum NameKind: String, Hashable, Sendable {
    /// Имя, которое устройство само показывает людям: UPnP/WSD friendlyName, TXT `fn`.
    case friendly
    /// Имя хоста: DNS PTR, mDNS `.local`.
    case hostname
    /// Имя NetBIOS (Windows/Samba).
    case netbios
    /// Имя компьютера Windows из WS-Discovery.
    case computer
    /// Имя экземпляра сервиса DNS-SD («Living Room»).
    case service
}

/// Ключи атрибутов (`device_attr.key`), общие для разных источников.
public enum AttrKey: String, CaseIterable, Hashable, Sendable {
    case manufacturer
    case model
    case modelNumber = "model_number"
    case modelDescription = "model_description"
    case deviceType = "device_type"
    case server
    case workgroup
    case wsdTypes = "wsd_types"
}

/// Имена, сервисы и атрибуты из одного наблюдения.
public struct Enrichment: Hashable, Sendable {
    public struct Name: Hashable, Sendable {
        public let kind: NameKind
        public let value: String
    }

    public struct Service: Hashable, Sendable {
        public let type: String
        public let name: String
        public let port: Int?
    }

    public struct Attr: Hashable, Sendable {
        public let key: AttrKey
        public let value: String
    }

    public var names: [Name] = []
    public var services: [Service] = []
    public var attrs: [Attr] = []

    public var isEmpty: Bool { names.isEmpty && services.isEmpty && attrs.isEmpty }
}

extension DeviceInfo {
    /// `nil` у ICMP: это не сведения об устройстве.
    public var source: InfoSource? {
        switch self {
        case .icmp: nil
        case .dns: .dns
        case .mdns: .mdns
        case .netbios: .netbios
        }
    }
}

/// Сведения от устройства → нормализованные имена, сервисы и атрибуты. Перенос `data/Enrichment.kt`:
/// пустые и мусорные значения отбрасываются.
public enum EnrichmentParser {
    private static let localSuffixes = [".local", ".lan", ".home", ".localdomain", ".home.arpa", ".internal"]
    private static let junkNames: Set<String> = ["localhost", "unknown", "(none)", "none"]

    public static func parse(_ info: DeviceInfo) -> Enrichment {
        var result = Enrichment()
        func name(_ kind: NameKind, _ raw: String?) {
            guard let value = kind == .hostname ? hostname(raw) : clean(raw),
                  !junkNames.contains(value.lowercased()), !isIpLike(value)
            else { return }
            result.names.append(.init(kind: kind, value: value))
        }
        func attr(_ key: AttrKey, _ raw: String?) {
            if let value = clean(raw) { result.attrs.append(.init(key: key, value: value)) }
        }

        switch info {
        case .icmp:
            break
        case let .dns(hostname):
            name(.hostname, hostname)
        case let .mdns(mdns):
            name(.hostname, mdns.hostname)
            for service in mdns.services {
                guard let type = clean(service.type) else { continue }
                let instance = clean(service.name) ?? ""
                result.services.append(.init(type: type, name: instance, port: service.port.map(Int.init)))
                if !instance.isEmpty { name(.service, instance) }
            }
            for entry in mdns.txt {
                switch entry.key.lowercased() {
                case "fn":
                    name(.friendly, entry.value)
                case "md":
                    // У AirPlay `md` — список метаданных («0,1,2»), а не модель.
                    if entry.value.contains(where: \.isLetter) { attr(.model, entry.value) }
                case "model", "rpmd", "ty", "usb_mdl", "product":
                    attr(.model, entry.value.trimmingCharacters(in: ["(", ")"]))
                case "manufacturer", "usb_mfg":
                    attr(.manufacturer, entry.value)
                default:
                    break
                }
            }
        case let .netbios(computer, workgroup):
            name(.netbios, computer)
            attr(.workgroup, workgroup)
        }
        result.names = result.names.uniqued()
        result.services = result.services.uniqued()
        result.attrs = result.attrs.uniqued()
        return result
    }

    /// Имя хоста без завершающей точки и локальных суффиксов: «lr-tv.local.» → «lr-tv».
    public static func hostname(_ raw: String?) -> String? {
        guard var value = clean(raw) else { return nil }
        while value.hasSuffix(".") { value.removeLast() }
        if let suffix = localSuffixes.first(where: { value.count > $0.count && value.lowercased().hasSuffix($0) }) {
            value.removeLast(suffix.count)
        }
        return value.allSatisfy(\.isWhitespace) ? nil : value
    }

    /// Пробелы схлопнуты, по краям убраны, пустое — `nil`.
    static func clean(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return value.isEmpty ? nil : value
    }

    /// «192.168.0.5» или «192-168-0-5»: адрес вместо имени.
    private static func isIpLike(_ value: String) -> Bool {
        let parts = value.replacing("-", with: ".").split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
    }
}

extension Array where Element: Hashable {
    /// Без повторов, в исходном порядке.
    func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}
