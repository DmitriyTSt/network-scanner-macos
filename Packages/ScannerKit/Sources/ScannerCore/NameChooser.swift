/// Автоматическое имя устройства и его источник.
public struct AutoName: Hashable, Sendable {
    public let value: String
    public let source: String
    public let kind: String

    public init(value: String, source: String, kind: String) {
        self.value = value
        self.source = source
        self.kind = kind
    }
}

/// Выбор отображаемого имени из сетевых. Перенос `NameChooser` из `data/Recognition.kt`.
public enum NameChooser {
    /// Имя, которое устройство показывает людям (UPnP → WSD → TXT `fn`), затем имя хоста
    /// (mDNS → NetBIOS → имя компьютера WSD → DNS), затем имя экземпляра сервиса.
    /// Внутри одного уровня — более свежее наблюдение.
    private static let order: [(NameKind, InfoSource)] = [
        (.friendly, .upnp),
        (.friendly, .wsd),
        (.friendly, .mdns),
        (.hostname, .mdns),
        (.netbios, .netbios),
        (.computer, .wsd),
        (.hostname, .dns),
        (.service, .mdns),
    ]

    /// Имена по умолчанию, которые ничего не говорят об устройстве: уступают любым другим.
    private static let generic: Set<String> = [
        "android", "iphone", "ipad", "samsung", "macbookpro", "macbook", "localhost", "espressif", "esp", "linux",
    ]

    private static func isGeneric(_ value: String) -> Bool {
        var value = value.lowercased()
        while let last = value.last, last.isNumber || last == "-" { value.removeLast() }
        return generic.contains(value)
    }

    /// Машинный идентификатор вместо имени: подряд 16 и больше шестнадцатеричных символов, дефисы UUID не считаются.
    /// Например, Home Assistant анонсирует `_home-assistant._tcp` с целью SRV `<uuid>.local`.
    /// MAC вида `dc:a6:32:…` сюда не попадает: двоеточия разрывают серию.
    static func isOpaque(_ value: String) -> Bool {
        var run = 0
        for character in value.lowercased() where character != "-" {
            run = character.isHexDigit && character.isASCII ? run + 1 : 0
            if run >= 16 { return true }
        }
        return false
    }

    /// Сначала конкретные человекочитаемые имена, затем общие («Android»), в последнюю очередь UUID и хэши.
    public static func pick(_ names: [DeviceNameRecord], attrs: [DeviceAttrRecord] = []) -> AutoName? {
        let readable = names.filter { !isOpaque($0.value) }
        let specific = readable.filter { !isGeneric($0.value) }
        return pickOrdered(specific, attrs) ?? pickOrdered(readable, attrs) ?? pickOrdered(names, attrs)
    }

    /// friendlyName UPnP-медиасервера (DLNA-программа на ПК или NAS) называет сервис, а не устройство,
    /// поэтому идёт после имён хоста.
    private static func pickOrdered(_ names: [DeviceNameRecord], _ attrs: [DeviceAttrRecord]) -> AutoName? {
        guard !names.isEmpty else { return nil }
        let isMediaServer = attrs.contains {
            $0.source == InfoSource.upnp.rawValue && $0.key == AttrKey.deviceType.rawValue
                && $0.value.lowercased().contains("mediaserver")
        }
        var order = order
        if isMediaServer {
            order.removeAll { $0 == (.friendly, .upnp) }
            order.insert((.friendly, .upnp), at: order.firstIndex { $0 == (.service, .mdns) }!)
        }
        for (kind, source) in order {
            let best = names.filter { $0.kind == kind.rawValue && $0.source == source.rawValue }
                .max { $0.lastSeenAt < $1.lastSeenAt }
            if let best { return AutoName(best) }
        }
        return names.max { $0.lastSeenAt < $1.lastSeenAt }.map(AutoName.init)
    }
}

extension AutoName {
    init(_ name: DeviceNameRecord) {
        self.init(value: name.value, source: name.source, kind: name.kind)
    }
}
