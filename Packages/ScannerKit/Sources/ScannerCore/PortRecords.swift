/// Открытый TCP-порт устройства. Строка живёт, пока порт не окажется закрытым в завершённом скане, который его
/// проверял. HTTP/TLS-поля — последнее наблюдение пробы. Колонки — как `DevicePortEntity` Android.
public struct DevicePortRecord: Hashable, Sendable, Codable, Identifiable {
    public var deviceId: Int64
    public var port: Int
    public var serviceGuess: String?
    public var firstSeenAt: Int64
    public var lastSeenAt: Int64
    public var httpStatus: Int?
    public var httpServer: String?
    public var httpTitle: String?
    public var httpLocation: String?
    public var httpRealm: String?
    public var tlsSubject: String?
    public var tlsOrg: String?
    public var tlsIssuer: String?
    public var tlsNotAfter: String?
    /// SAN через перевод строки.
    public var tlsSan: String?
    public var tlsSelfSigned: Bool?

    public var id: Int { port }

    public init(deviceId: Int64, port: Int, serviceGuess: String?, firstSeenAt: Int64, lastSeenAt: Int64) {
        self.deviceId = deviceId
        self.port = port
        self.serviceGuess = serviceGuess
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
    }

    public var details: PortDetails {
        PortDetails(
            httpStatus: httpStatus, httpServer: httpServer, httpTitle: httpTitle, httpLocation: httpLocation,
            httpRealm: httpRealm, tlsSubject: tlsSubject, tlsOrg: tlsOrg, tlsIssuer: tlsIssuer, tlsNotAfter: tlsNotAfter,
            tlsSan: tlsSan?.split(separator: "\n").map(String.init) ?? [], tlsSelfSigned: tlsSelfSigned
        )
    }

    /// Новое наблюдение дополняет прежнее: заменяется только часть его источника.
    public func withDetails(_ new: PortDetails) -> DevicePortRecord {
        let merged = details.merged(with: new)
        var copy = self
        copy.httpStatus = merged.httpStatus
        copy.httpServer = merged.httpServer
        copy.httpTitle = merged.httpTitle
        copy.httpLocation = merged.httpLocation
        copy.httpRealm = merged.httpRealm
        copy.tlsSubject = merged.tlsSubject
        copy.tlsOrg = merged.tlsOrg
        copy.tlsIssuer = merged.tlsIssuer
        copy.tlsNotAfter = merged.tlsNotAfter
        copy.tlsSan = merged.tlsSan.isEmpty ? nil : merged.tlsSan.joined(separator: "\n")
        copy.tlsSelfSigned = merged.tlsSelfSigned
        return copy
    }
}

/// Скан портов устройства: профиль, диапазон, итог и полнота. Колонки — как `PortScanEntity` Android.
public struct PortScanRecord: Hashable, Sendable, Codable, Identifiable {
    /// Как на Android: имя перечисления `PortProfile`.
    public enum Profile: String, Hashable, Sendable, Codable {
        case popular = "POPULAR", range = "RANGE", all = "ALL"
    }

    public var id: Int64
    public var deviceId: Int64
    public var requestId: String
    public var startedAt: Int64
    public var finishedAt: Int64?
    public var profile: Profile
    /// Для популярных — 0.
    public var fromPort: Int
    public var toPort: Int
    public var status: ScanRecord.Status
    public var checked: Int?
    public var openCount: Int?
    public var closedCount: Int?
    public var timeouts: Int?
    public var errors: Int?
    public var failureCode: String?

    public init(
        id: Int64, deviceId: Int64, requestId: String, startedAt: Int64, finishedAt: Int64? = nil, profile: Profile,
        fromPort: Int, toPort: Int, status: ScanRecord.Status, checked: Int? = nil, openCount: Int? = nil,
        closedCount: Int? = nil, timeouts: Int? = nil, errors: Int? = nil, failureCode: String? = nil
    ) {
        self.id = id
        self.deviceId = deviceId
        self.requestId = requestId
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.profile = profile
        self.fromPort = fromPort
        self.toPort = toPort
        self.status = status
        self.checked = checked
        self.openCount = openCount
        self.closedCount = closedCount
        self.timeouts = timeouts
        self.errors = errors
        self.failureCode = failureCode
    }

    /// Профиль, как его понимает скан.
    public var portProfile: PortProfile {
        switch profile {
        case .popular: .popular
        case .all: .all
        case .range: .range(from: UInt16(clamping: fromPort), to: UInt16(clamping: toPort))
        }
    }

    /// Сколько портов проверял бы скан целиком.
    public var total: Int { portProfile.total }
}

extension PortProfile {
    /// Профиль и диапазон для записи: у популярных 0–0, у всех 1–65535.
    public var record: (profile: PortScanRecord.Profile, from: Int, to: Int) {
        switch self {
        case .popular: (.popular, 0, 0)
        case let .range(from, to): (.range, Int(from), Int(to))
        case .all: (.all, 1, 65535)
        }
    }

    /// Порты истории, которые завершённый скан проверил и не нашёл открытыми (`PortRecorder.portsToRemove`).
    public func portsToRemove(known: [Int], open: Set<Int>) -> [Int] {
        known.filter { port in
            UInt16(exactly: port).map(covers) == true && !open.contains(port)
        }
    }
}
