import Foundation

/// Подписи сервисов открытых портов (`service_rules.json`): по HTTP/TLS-ответу (продукт) и по номеру.
/// Перенос `data/ServiceRules.kt`. Только локальные правила; это предположение, а не доказательство.
public struct ServiceRules: Sendable {
    public struct RuleSet: Decodable, Sendable {
        public let version: Int
        public let ports: [String: String]
        public let products: [ProductRule]

        private enum CodingKeys: String, CodingKey { case version, ports, products }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            ports = try container.decodeIfPresent([String: String].self, forKey: .ports) ?? [:]
            products = try container.decodeIfPresent([ProductRule].self, forKey: .products) ?? []
        }
    }

    /// `match` — регулярное выражение без учёта регистра по Server, title, realm, CN и O сертификата.
    public struct ProductRule: Decodable, Sendable {
        public let match: String
        public let label: String
    }

    public let rules: RuleSet
    private let products: [Product]

    /// `NSRegularExpression` неизменяем после создания.
    private struct Product: @unchecked Sendable {
        let regex: NSRegularExpression
        let label: String
    }

    public init(json: Data) throws {
        rules = try JSONDecoder().decode(RuleSet.self, from: json)
        products = try rules.products.map {
            Product(regex: try NSRegularExpression(pattern: $0.match, options: .caseInsensitive), label: $0.label)
        }
    }

    public static let standard: ServiceRules = {
        guard let url = Bundle.module.url(forResource: "service_rules", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let rules = try? ServiceRules(json: data)
        else { preconditionFailure("service_rules.json не найден или испорчен") }
        return rules
    }()

    /// Сервис порта: продукт по ответу, иначе подпись по номеру, иначе предположение прошивки.
    public func label(port: UInt16, guess: String?, details: PortDetails?) -> String? {
        details.flatMap(product) ?? rules.ports[String(port)] ?? guess ?? PortTable.find(port)?.guess
    }

    public func product(_ details: PortDetails) -> String? {
        let texts = details.texts
        return products.first { rule in
            texts.contains { rule.regex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
        }?.label
    }
}
