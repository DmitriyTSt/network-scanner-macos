/// Событие скана сети. Последним всегда приходит ровно одно `finished`.
public enum ScanEvent: Hashable, Sendable {
    /// Проверки пройдены, скан начался. При ошибке до начала этого события нет.
    /// Интерфейс дополнен MAC шлюза, если его удалось узнать.
    case started(NetworkInterface)
    case found(IPv4Address, MacAddress)
    /// MAC неизвестен, если узел ответил раньше, чем нашёлся по ARP.
    case info(IPv4Address, MacAddress?, DeviceInfo)
    case progress(ScanProgress)
    case finished(ScanOutcome)
}

/// Сведения об уже найденном узле, по одному случаю на источник.
public enum DeviceInfo: Hashable, Sendable {
    /// Время ответа на ICMP echo, мс.
    case icmp(rtt: Double)
    /// Имя из PTR-записи DNS-сервера сети, как есть: «tv.lan.».
    case dns(hostname: String)
    case mdns(MdnsInfo)
    /// Имя компьютера и рабочая группа из NBSTAT.
    case netbios(name: String?, workgroup: String?)
    /// Заголовок SERVER ответа SSDP.
    case ssdp(server: String)
    /// Поля описания устройства UPnP.
    case upnp(UpnpInfo)
    /// Типы из ProbeMatch или метаданные из WS-Transfer Get.
    case wsd(WsdInfo)
}

/// Описание устройства UPnP: первые непустые элементы документа по LOCATION.
public struct UpnpInfo: Hashable, Sendable {
    public var friendlyName: String?
    public var manufacturer: String?
    public var model: String?
    public var modelNumber: String?
    public var modelDescription: String?
    public var deviceType: String?

    public init(
        friendlyName: String? = nil, manufacturer: String? = nil, model: String? = nil, modelNumber: String? = nil,
        modelDescription: String? = nil, deviceType: String? = nil
    ) {
        self.friendlyName = friendlyName
        self.manufacturer = manufacturer
        self.model = model
        self.modelNumber = modelNumber
        self.modelDescription = modelDescription
        self.deviceType = deviceType
    }

    var fields: [String?] { [friendlyName, manufacturer, model, modelNumber, modelDescription, deviceType] }
    public var isEmpty: Bool { fields.allSatisfy { $0 == nil } }
}

/// Что узел сообщил по WS-Discovery: типы из ProbeMatch либо метаданные из WS-Transfer Get.
public struct WsdInfo: Hashable, Sendable {
    /// «wsdp:Device pub:Computer» по отдельности.
    public var types: [String]
    public var friendlyName: String?
    public var manufacturer: String?
    public var model: String?
    /// Windows: «DESKTOP-AB12/Workgroup:WORKGROUP».
    public var computer: String?

    public init(
        types: [String] = [], friendlyName: String? = nil, manufacturer: String? = nil, model: String? = nil,
        computer: String? = nil
    ) {
        self.types = types
        self.friendlyName = friendlyName
        self.manufacturer = manufacturer
        self.model = model
        self.computer = computer
    }

    var fields: [String?] { [friendlyName, manufacturer, model, computer] }
    public var isEmpty: Bool { types.isEmpty && fields.allSatisfy { $0 == nil } }
}

/// Что узел сообщил о себе по mDNS/DNS-SD. Перенос полей `device_info` из `nodemcu/src/enricher.cpp`.
public struct MdnsInfo: Hashable, Sendable {
    public struct Service: Hashable, Sendable {
        /// «_airplay._tcp»
        public let type: String
        /// Имя экземпляра, может быть пустым.
        public let name: String
        /// Известен из SRV-записи.
        public let port: UInt16?

        public init(type: String, name: String, port: UInt16?) {
            self.type = type
            self.name = name
            self.port = port
        }
    }

    public struct Txt: Hashable, Sendable {
        public let key: String
        public let value: String

        public init(key: String, value: String) {
            self.key = key
            self.value = value
        }
    }

    /// Имя хоста как в записи: «lr-tv.local».
    public var hostname: String?
    public var txt: [Txt]
    public var services: [Service]

    public init(hostname: String? = nil, txt: [Txt] = [], services: [Service] = []) {
        self.hostname = hostname
        self.txt = txt
        self.services = services
    }

    public var isEmpty: Bool { hostname == nil && txt.isEmpty && services.isEmpty }
}

public struct ScanProgress: Hashable, Sendable {
    public enum Stage: Hashable, Sendable {
        case discovery
        /// Повтор по ненайденным. В полном скане проходов три.
        case discoveryRetry(pass: Int, passes: Int)
        /// Запросы известным по истории устройствам, которые не нашлись.
        case wake
        case rtt
        case reverseDNS, mdns, netbios
        case ssdp
        /// Загрузка описаний по LOCATION.
        case upnp
        /// Probe и WS-Transfer Get.
        case wsd
    }

    public let stage: Stage
    public let completed: Int
    /// 0 — сколько осталось, неизвестно.
    public let total: Int

    public init(stage: Stage, completed: Int, total: Int) {
        self.stage = stage
        self.completed = completed
        self.total = total
    }
}

public enum ScanOutcome: Hashable, Sendable {
    case done, cancelled
    case failed(ScanFailure)
}

/// Причины незавершённого скана (docs/scanning.md §9).
public enum ScanFailure: String, Error, Hashable, Sendable {
    case noNetwork = "NO_NETWORK"
    case localNetworkDenied = "LOCAL_NETWORK_DENIED"
    case networkLost = "NETWORK_LOST"
    /// Узел не ответил перед сканом портов.
    case hostUnreachable = "HOST_UNREACHABLE"
    case subnetTooLarge = "SUBNET_TOO_LARGE"
    case subnetUnsupported = "SUBNET_UNSUPPORTED"
    case internalError = "INTERNAL_ERROR"
}

/// Пределы размера подсети.
public enum ScanLimits {
    /// Если адресов больше, скан нужно подтвердить.
    public static let confirmationThreshold = 1024
    public static let maximumHosts = 4096

    /// `nil`, если интерфейс можно сканировать.
    public static func failure(for interface: NetworkInterface) -> ScanFailure? {
        guard interface.supportsARP else { return .noNetwork }
        guard let subnet = interface.subnet else { return .subnetUnsupported }
        return subnet.hostCount > maximumHosts ? .subnetTooLarge : nil
    }

    public static func needsConfirmation(for interface: NetworkInterface) -> Bool {
        guard failure(for: interface) == nil, let subnet = interface.subnet else { return false }
        return subnet.hostCount > confirmationThreshold
    }
}
