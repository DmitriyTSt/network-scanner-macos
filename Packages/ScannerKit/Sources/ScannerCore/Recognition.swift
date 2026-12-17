import Foundation

public enum Confidence: String, Codable, Comparable, CaseIterable, Hashable, Sendable {
    case low = "LOW"
    case medium = "MEDIUM"
    case high = "HIGH"

    private var rank: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
}

/// Итог распознавания: тип, модель и признаки, которые к нему привели. Перенос `Recognition` из `data/Recognition.kt`.
public struct Recognition: Hashable, Sendable {
    /// Имя `DeviceType`, как в файле правил.
    public let type: String?
    public let model: String?
    public let confidence: Confidence?
    public let reasons: [String]

    public init(type: String?, model: String?, confidence: Confidence?, reasons: [String]) {
        self.type = type
        self.model = model
        self.confidence = confidence
        self.reasons = reasons
    }

    public var deviceType: DeviceType? { type.flatMap(DeviceType.init) }

    /// Тип для значка: только при средней и высокой уверенности.
    public var confidentType: DeviceType? {
        guard let confidence, confidence >= .medium else { return nil }
        return deviceType
    }
}

/// Все сетевые наблюдения устройства: вход для распознавания.
public struct DeviceFacts: Sendable {
    public var vendor: String?
    public var randomMac: Bool
    public var isGateway: Bool
    public var names: [DeviceNameRecord]
    public var services: [DeviceServiceRecord]
    public var attrs: [DeviceAttrRecord]
    /// Открытые TCP-порты. Появятся на этапе 7.
    public var openPorts: Set<Int>
    /// Тексты HTTP- и TLS-проб: Server, title, realm, CN и O сертификата. Появятся на этапе 7.
    public var webTexts: [String]

    public init(
        vendor: String? = nil, randomMac: Bool = false, isGateway: Bool = false, names: [DeviceNameRecord] = [],
        services: [DeviceServiceRecord] = [], attrs: [DeviceAttrRecord] = [], openPorts: Set<Int> = [],
        webTexts: [String] = []
    ) {
        self.vendor = vendor
        self.randomMac = randomMac
        self.isGateway = isGateway
        self.names = names
        self.services = services
        self.attrs = attrs
        self.openPorts = openPorts
        self.webTexts = webTexts
    }

    func attrValues(_ key: AttrKey) -> [String] { attrs.filter { $0.key == key.rawValue }.map(\.value) }
}

/// Файл правил `recognition_rules.json`; версионируется отдельно от приложения.
public struct RuleSet: Codable, Sendable {
    public let version: Int
    public let rules: [Rule]
}

/// Правило срабатывает, если выполнены все заданные условия; внутри списка — любое значение.
/// Регулярные выражения не зависят от регистра и ищут вхождение.
public struct Rule: Codable, Hashable, Sendable {
    public let id: String
    public let type: String
    public let confidence: Confidence
    public let reason: String
    /// Модель, если правило её однозначно задаёт (например, «Raspberry Pi»).
    public let model: String?
    public let service: [String]?
    public let vendor: String?
    public let name: String?
    public let modelMatch: String?
    public let manufacturer: String?
    public let deviceType: String?
    public let wsdType: String?
    public let server: String?
    public let gateway: Bool?
    public let netbios: Bool?
    /// Открыт любой из портов (только подсказка: порт можно открыть на чём угодно).
    public let port: [Int]?
    /// Регулярное выражение по HTTP Server/title/realm и CN/O TLS-сертификата.
    public let http: String?

    var patterns: [String] { [vendor, name, modelMatch, manufacturer, deviceType, wsdType, server, http].compactMap(\.self) }
}

/// Распознавание по правилам. Перенос `Recognizer` из `data/Recognition.kt`.
public struct Recognizer: Sendable {
    public let rules: RuleSet
    private let compiled: [String: Pattern]

    /// Скомпилированное выражение. После создания не меняется, поэтому его можно читать из любого потока.
    private struct Pattern: @unchecked Sendable {
        let regex: NSRegularExpression?

        func matches(_ value: String) -> Bool {
            regex?.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
        }
    }

    public init(rules: RuleSet) {
        self.rules = rules
        var compiled: [String: Pattern] = [:]
        for pattern in rules.rules.flatMap(\.patterns) where compiled[pattern] == nil {
            compiled[pattern] = Pattern(regex: try? NSRegularExpression(pattern: pattern, options: .caseInsensitive))
        }
        self.compiled = compiled
    }

    public init(json: Data) throws {
        self.init(rules: try JSONDecoder().decode(RuleSet.self, from: json))
    }

    /// Правила из ресурсов пакета. Файл повреждён — правил нет, и тип не распознаётся.
    public static let standard: Recognizer = {
        guard let url = Bundle.module.url(forResource: "recognition_rules", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let recognizer = try? Recognizer(json: data)
        else { return Recognizer(rules: RuleSet(version: 0, rules: [])) }
        return recognizer
    }()

    private func matches(_ pattern: String, _ value: String) -> Bool { compiled[pattern]?.matches(value) == true }

    private func anyMatch(_ pattern: String?, _ values: [String]) -> Bool {
        guard let pattern else { return true }
        return values.contains { matches(pattern, $0) }
    }

    func matches(_ rule: Rule, _ facts: DeviceFacts) -> Bool {
        let types = Set(facts.services.map { $0.type.lowercased() })
        if let service = rule.service, !service.contains(where: { types.contains($0.lowercased()) }) { return false }
        if let vendor = rule.vendor, !(facts.vendor.map { matches(vendor, $0) } ?? false) { return false }
        guard anyMatch(rule.name, facts.names.map(\.value)),
              anyMatch(rule.modelMatch, facts.attrValues(.model) + facts.attrValues(.modelDescription)),
              anyMatch(rule.manufacturer, facts.attrValues(.manufacturer)),
              anyMatch(rule.deviceType, facts.attrValues(.deviceType)),
              anyMatch(rule.wsdType, facts.attrValues(.wsdTypes)),
              anyMatch(rule.server, facts.attrValues(.server))
        else { return false }
        if let gateway = rule.gateway, gateway != facts.isGateway { return false }
        if let netbios = rule.netbios, netbios != facts.names.contains(where: { $0.source == InfoSource.netbios.rawValue }) {
            return false
        }
        if let port = rule.port, !port.contains(where: facts.openPorts.contains) { return false }
        guard anyMatch(rule.http, facts.webTexts) else { return false }
        // Пустое правило ни с чем не совпадает.
        return !rule.patterns.isEmpty || rule.service != nil || rule.gateway != nil || rule.netbios != nil || rule.port != nil
    }

    /// Лучшее совпадение — наибольшая уверенность, затем порядок правил в файле. Признаки — причины всех
    /// сработавших правил того же типа. Модель — из правила или из наблюдений.
    public func recognize(_ facts: DeviceFacts) -> Recognition {
        let hits = rules.rules.filter { matches($0, facts) }
        // `max` при равенстве оставляет первый элемент, то есть более раннее правило.
        guard let best = hits.max(by: { $0.confidence < $1.confidence }) else {
            return Recognition(type: nil, model: observedModel(facts), confidence: nil, reasons: [])
        }
        let same = hits.filter { $0.type == best.type }
        let model = best.model ?? same.lazy.compactMap(\.model).first ?? observedModel(facts)
        return Recognition(type: best.type, model: model, confidence: best.confidence, reasons: same.map(\.reason).uniqued())
    }

    /// Модель из наблюдений: UPnP и WSD (с номером модели), затем TXT mDNS.
    private func observedModel(_ facts: DeviceFacts) -> String? {
        for source in [InfoSource.upnp, .wsd, .mdns] {
            guard let model = facts.attrs.first(where: { $0.source == source.rawValue && $0.key == AttrKey.model.rawValue })?.value
            else { continue }
            let number = facts.attrs.first {
                $0.source == source.rawValue && $0.key == AttrKey.modelNumber.rawValue
            }?.value
            // Номер модели нужен, только если «модель» — описание («ASUS Wireless Router» / «RT-AX58U»);
            // версии вида «1.0» или «AllShare1.0» к коду модели не приклеиваются.
            guard let number, model.range(of: number, options: .caseInsensitive) == nil,
                  number.range(of: model, options: .caseInsensitive) == nil
            else { return model }
            if model.contains(" "), number.contains(where: \.isLetter), number.contains(where: \.isNumber) { return number }
            return model
        }
        return nil
    }
}
