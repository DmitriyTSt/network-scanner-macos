/// HTTP- и TLS-сведения об открытом порте. Перенос `data/PortDetails.kt`: строки уже нормализованы,
/// не длиннее 64 байт.
public struct PortDetails: Hashable, Sendable {
    public var httpStatus: Int?
    public var httpServer: String?
    public var httpTitle: String?
    public var httpLocation: String?
    public var httpRealm: String?
    public var tlsSubject: String?
    public var tlsOrg: String?
    public var tlsIssuer: String?
    /// «2036-11-17».
    public var tlsNotAfter: String?
    public var tlsSan: [String]
    public var tlsSelfSigned: Bool?

    public init(
        httpStatus: Int? = nil, httpServer: String? = nil, httpTitle: String? = nil, httpLocation: String? = nil,
        httpRealm: String? = nil, tlsSubject: String? = nil, tlsOrg: String? = nil, tlsIssuer: String? = nil,
        tlsNotAfter: String? = nil, tlsSan: [String] = [], tlsSelfSigned: Bool? = nil
    ) {
        self.httpStatus = httpStatus
        self.httpServer = httpServer
        self.httpTitle = httpTitle
        self.httpLocation = httpLocation
        self.httpRealm = httpRealm
        self.tlsSubject = tlsSubject
        self.tlsOrg = tlsOrg
        self.tlsIssuer = tlsIssuer
        self.tlsNotAfter = tlsNotAfter
        self.tlsSan = tlsSan
        self.tlsSelfSigned = tlsSelfSigned
    }

    /// Сколько имён из SAN хранить, как на Android.
    public static let maxSan = 4

    public var hasHttp: Bool { httpStatus != nil }
    public var hasTls: Bool { tlsSubject != nil || tlsOrg != nil || tlsIssuer != nil || !tlsSan.isEmpty }

    /// Тексты для распознавания и правил сервисов: Server, title, realm, CN и O сертификата.
    public var texts: [String] {
        [httpServer, httpTitle, httpRealm, tlsSubject, tlsOrg].compactMap(\.self)
    }

    /// Новое наблюдение дополняет прежнее: заменяется только часть своего источника.
    public func merged(with other: PortDetails) -> PortDetails {
        var result = self
        if let status = other.httpStatus { result.httpStatus = status }
        if other.hasHttp {
            result.httpServer = other.httpServer
            result.httpTitle = other.httpTitle
            result.httpLocation = other.httpLocation
            result.httpRealm = other.httpRealm
        }
        if other.hasTls {
            result.tlsSubject = other.tlsSubject
            result.tlsOrg = other.tlsOrg
            result.tlsIssuer = other.tlsIssuer
            result.tlsNotAfter = other.tlsNotAfter
            result.tlsSan = other.tlsSan
            result.tlsSelfSigned = other.tlsSelfSigned
        }
        return result
    }

    /// Сведения из ответа HTTP. `nil` — ответ не HTTP.
    public static func http(_ head: HttpHead) -> PortDetails? {
        guard head.isHttp else { return nil }
        return PortDetails(
            httpStatus: head.status, httpServer: text(head.server), httpTitle: text(head.title),
            httpLocation: text(head.location), httpRealm: text(head.realm)
        )
    }

    /// Сведения из сертификата. `nil` — в нём нет ни одного нужного поля.
    public static func tls(
        subject: String?, org: String?, issuer: String?, notAfter: String?, san: [String], selfSigned: Bool?
    ) -> PortDetails? {
        let details = PortDetails(
            tlsSubject: field(subject), tlsOrg: field(org), tlsIssuer: field(issuer), tlsNotAfter: field(notAfter),
            tlsSan: Array(san.compactMap(field).prefix(maxSan)), tlsSelfSigned: selfSigned
        )
        return details.hasTls ? details : nil
    }

    /// Поля сертификата нормализуются, как строки HTTP: прошивка делала так же.
    private static func field(_ value: String?) -> String? {
        text(value.map { HttpHead.field(Array($0.utf8)) })
    }

    /// Пустая строка — значения нет.
    static func text(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingSpacesAndTabs()
        return trimmed.isEmpty ? nil : trimmed
    }
}
