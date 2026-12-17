// Записи истории. Таблицы и поля — как в `data/Entities.kt` Android-проекта, время — миллисекунды Unix.
// У записи, которой ещё нет в базе, `id` равен 0.

/// Сеть, которую сканировали хотя бы раз.
public struct NetworkRecord: Hashable, Sendable, Identifiable, Codable {
    public enum Kind: String, Hashable, Sendable, Codable {
        case wifi, ethernet, other
    }

    public var id: Int64
    public var ssid: String?
    /// «192.168.1.0/24»
    public var subnet: String
    /// Последний известный шлюз.
    public var gateway: IPv4Address?
    public var gatewayMac: MacAddress?
    /// Имя, которое дал пользователь. Сканы его не меняют.
    public var userName: String?
    /// Как Mac был подключён к сети в последнем скане.
    public var kind: Kind

    public init(
        id: Int64 = 0, ssid: String? = nil, subnet: String, gateway: IPv4Address? = nil,
        gatewayMac: MacAddress? = nil, userName: String? = nil, kind: Kind = .wifi
    ) {
        self.id = id
        self.ssid = ssid
        self.subnet = subnet
        self.gateway = gateway
        self.gatewayMac = gatewayMac
        self.userName = userName
        self.kind = kind
    }
}

/// Устройство внутри одной сети. Имя, тип и заметку меняет только пользователь.
public struct DeviceRecord: Hashable, Sendable, Identifiable, Codable {
    public var id: Int64
    public var networkId: Int64
    public var currentIp: IPv4Address
    /// Последний наблюдавшийся MAC; все известные — в таблице `device_mac`.
    public var mac: MacAddress?
    public var userName: String?
    /// `DeviceType.rawValue`.
    public var userType: String?
    public var note: String?
    public var firstSeenAt: Int64
    public var lastSeenAt: Int64
    /// Скан, в котором устройство увидели впервые: основа метки «new».
    public var firstScanId: Int64

    public init(
        id: Int64 = 0, networkId: Int64, currentIp: IPv4Address, mac: MacAddress?, userName: String? = nil,
        userType: String? = nil, note: String? = nil, firstSeenAt: Int64, lastSeenAt: Int64, firstScanId: Int64
    ) {
        self.id = id
        self.networkId = networkId
        self.currentIp = currentIp
        self.mac = mac
        self.userName = userName
        self.userType = userType
        self.note = note
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
        self.firstScanId = firstScanId
    }
}

public struct ScanRecord: Hashable, Sendable, Identifiable, Codable {
    public enum Mode: String, Hashable, Sendable, Codable {
        case quick = "QUICK", full = "FULL"
    }

    public enum Status: String, Hashable, Sendable, Codable {
        case running = "RUNNING", done = "DONE", cancelled = "CANCELLED", failed = "FAILED"

        /// Скан не завершился полностью: отсутствие устройства в нём ничего не доказывает.
        public var isPartial: Bool { self == .cancelled || self == .failed }
    }

    public var id: Int64
    public var networkId: Int64
    public var requestId: String
    public var startedAt: Int64
    public var finishedAt: Int64?
    public var status: Status
    public var failureCode: String?
    public var mode: Mode

    public init(
        id: Int64 = 0, networkId: Int64, requestId: String, startedAt: Int64, finishedAt: Int64? = nil,
        status: Status, failureCode: String? = nil, mode: Mode = .quick
    ) {
        self.id = id
        self.networkId = networkId
        self.requestId = requestId
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.status = status
        self.failureCode = failureCode
        self.mode = mode
    }
}

/// Устройство найдено в скане с данным IP. У узла с проводом и Wi-Fi на один скан приходится несколько записей.
public struct ObservationRecord: Hashable, Sendable, Codable {
    public var scanId: Int64
    public var deviceId: Int64
    public var ip: IPv4Address
    public var mac: MacAddress?
    public var rttMs: Double?
    public var at: Int64

    public init(scanId: Int64, deviceId: Int64, ip: IPv4Address, mac: MacAddress?, rttMs: Double?, at: Int64) {
        self.scanId = scanId
        self.deviceId = deviceId
        self.ip = ip
        self.mac = mac
        self.rttMs = rttMs
        self.at = at
    }
}

/// Период, когда устройство наблюдалось с данным IP.
public struct IpHistoryRecord: Hashable, Sendable, Identifiable, Codable {
    public var id: Int64
    public var deviceId: Int64
    public var ip: IPv4Address
    public var firstSeenAt: Int64
    public var lastSeenAt: Int64

    public init(id: Int64, deviceId: Int64, ip: IPv4Address, firstSeenAt: Int64, lastSeenAt: Int64) {
        self.id = id
        self.deviceId = deviceId
        self.ip = ip
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
    }
}

/// Сетевое имя устройства из одного источника. Значения разных источников хранятся параллельно.
public struct DeviceNameRecord: Hashable, Sendable, Codable {
    public var deviceId: Int64
    /// `InfoSource.rawValue`.
    public var source: String
    /// `NameKind.rawValue`.
    public var kind: String
    public var value: String
    public var firstSeenAt: Int64
    public var lastSeenAt: Int64

    public init(deviceId: Int64, source: String, kind: String, value: String, firstSeenAt: Int64, lastSeenAt: Int64) {
        self.deviceId = deviceId
        self.source = source
        self.kind = kind
        self.value = value
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
    }
}

/// Сервис DNS-SD: тип, имя экземпляра, порт.
public struct DeviceServiceRecord: Hashable, Sendable, Codable {
    public var deviceId: Int64
    public var source: String
    public var type: String
    public var name: String
    public var port: Int?
    public var lastSeenAt: Int64

    public init(deviceId: Int64, source: String, type: String, name: String, port: Int?, lastSeenAt: Int64) {
        self.deviceId = deviceId
        self.source = source
        self.type = type
        self.name = name
        self.port = port
        self.lastSeenAt = lastSeenAt
    }
}

/// Атрибут (производитель, модель, рабочая группа): последнее значение на источник.
public struct DeviceAttrRecord: Hashable, Sendable, Codable {
    public var deviceId: Int64
    public var source: String
    /// `AttrKey.rawValue`.
    public var key: String
    public var value: String
    public var lastSeenAt: Int64

    public init(deviceId: Int64, source: String, key: String, value: String, lastSeenAt: Int64) {
        self.deviceId = deviceId
        self.source = source
        self.key = key
        self.value = value
        self.lastSeenAt = lastSeenAt
    }
}
