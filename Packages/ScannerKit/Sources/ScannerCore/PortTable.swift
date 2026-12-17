/// Набор «популярные порты» и предположения о сервисе по номеру. Перенос `nodemcu/lib/netcore/src/port_table.cpp`:
/// тест сверяет список с файлом прошивки, менять его нужно в обоих проектах, увеличивая версию.
public enum PortTable {
    public static let version = 1

    /// Какую безопасную пробу сервиса делать на открытом порту.
    public enum Probe: Sendable {
        case none, http, tls
    }

    public struct Entry: Hashable, Sendable {
        public let port: UInt16
        public let probe: Probe
        /// `service_guess` прошивки, ASCII.
        public let guess: String

        init(_ port: UInt16, _ probe: Probe, _ guess: String) {
            self.port = port
            self.probe = probe
            self.guess = guess
        }
    }

    /// По возрастанию порта.
    public static let popular: [Entry] = [
        .init(21, .none, "ftp"),
        .init(22, .none, "ssh"),
        .init(23, .none, "telnet"),
        .init(25, .none, "smtp"),
        .init(53, .none, "domain"),
        .init(80, .http, "http"),
        .init(81, .http, "http-alt"),
        .init(88, .none, "kerberos"),
        .init(110, .none, "pop3"),
        .init(111, .none, "rpcbind"),
        .init(135, .none, "msrpc"),
        .init(139, .none, "netbios-ssn"),
        .init(143, .none, "imap"),
        .init(389, .none, "ldap"),
        .init(427, .none, "svrloc"),
        .init(443, .tls, "https"),
        .init(445, .none, "microsoft-ds"),
        .init(465, .tls, "smtps"),
        .init(515, .none, "printer"),
        .init(548, .none, "afp"),
        .init(554, .none, "rtsp"),
        .init(587, .none, "submission"),
        .init(631, .http, "ipp"),
        .init(636, .tls, "ldaps"),
        .init(853, .tls, "domain-s"),
        .init(873, .none, "rsync"),
        .init(993, .tls, "imaps"),
        .init(995, .tls, "pop3s"),
        .init(1080, .none, "socks"),
        .init(1194, .none, "openvpn"),
        .init(1400, .http, "sonos"),
        .init(1433, .none, "ms-sql"),
        .init(1521, .none, "oracle"),
        .init(1723, .none, "pptp"),
        .init(1883, .none, "mqtt"),
        .init(2020, .http, "onvif"),
        .init(2049, .none, "nfs"),
        .init(2375, .http, "docker"),
        .init(2376, .tls, "docker-tls"),
        .init(2869, .http, "upnp-event"),
        .init(3000, .http, "http-alt"),
        .init(3128, .none, "http-proxy"),
        .init(3283, .none, "apple-ard"),
        .init(3306, .none, "mysql"),
        .init(3389, .none, "rdp"),
        .init(3689, .http, "daap"),
        .init(4443, .tls, "https-alt"),
        .init(5000, .http, "http-alt"),
        .init(5001, .tls, "https-alt"),
        .init(5009, .none, "airport-admin"),
        .init(5060, .none, "sip"),
        .init(5222, .none, "xmpp"),
        .init(5357, .http, "wsdapi"),
        .init(5432, .none, "postgresql"),
        .init(5555, .none, "adb"),
        .init(5601, .http, "kibana"),
        .init(5900, .none, "vnc"),
        .init(5901, .none, "vnc-1"),
        .init(5985, .http, "winrm"),
        .init(5986, .tls, "winrm-tls"),
        .init(6379, .none, "redis"),
        .init(6443, .tls, "kubernetes"),
        .init(6466, .none, "androidtv-remote"),
        .init(6467, .none, "androidtv-pair"),
        .init(6668, .none, "tuya"),
        .init(7000, .http, "airplay"),
        .init(7547, .http, "tr-069"),
        .init(7680, .none, "win-delivery"),
        .init(8000, .http, "http-alt"),
        .init(8001, .http, "http-alt"),
        .init(8002, .tls, "https-alt"),
        .init(8008, .http, "http-alt"),
        .init(8009, .tls, "googlecast"),
        .init(8060, .http, "roku"),
        .init(8080, .http, "http-proxy"),
        .init(8081, .http, "http-alt"),
        .init(8083, .http, "http-alt"),
        .init(8086, .http, "influxdb"),
        .init(8088, .http, "http-alt"),
        .init(8123, .http, "home-assistant"),
        .init(8200, .http, "dlna"),
        .init(8291, .none, "winbox"),
        .init(8443, .tls, "https-alt"),
        .init(8554, .none, "rtsp-alt"),
        .init(8843, .tls, "https-alt"),
        .init(8880, .http, "http-alt"),
        .init(8883, .tls, "mqtts"),
        .init(8888, .http, "http-alt"),
        .init(9000, .http, "http-alt"),
        .init(9001, .http, "http-alt"),
        .init(9080, .http, "http-alt"),
        .init(9090, .http, "http-alt"),
        .init(9091, .http, "transmission"),
        .init(9100, .none, "jetdirect"),
        .init(9200, .http, "elasticsearch"),
        .init(9443, .tls, "https-alt"),
        .init(10000, .tls, "webmin"),
        .init(11211, .none, "memcached"),
        .init(27017, .none, "mongodb"),
        .init(32400, .http, "plex"),
        .init(34567, .none, "dvr"),
        .init(37777, .none, "dahua"),
        .init(49152, .http, "upnp"),
        .init(49153, .http, "upnp"),
        .init(62078, .none, "iphone-sync"),
    ]

    public static let popularPorts: [UInt16] = popular.map(\.port)

    private static let byPort: [UInt16: Entry] = Dictionary(uniqueKeysWithValues: popular.map { ($0.port, $0) })

    /// `nil` — порта нет в таблице.
    public static func find(_ port: UInt16) -> Entry? { byPort[port] }
}

/// Какие порты проверять.
public enum PortProfile: Hashable, Sendable {
    case popular
    /// Включительно, 1 ≤ from ≤ to ≤ 65535.
    case range(from: UInt16, to: UInt16)
    case all

    public static let lowestPort: UInt16 = 1
    public static let highestPort: UInt16 = 65535

    /// `nil`, если диапазон неверный.
    public static func range(_ from: Int, _ to: Int) -> PortProfile? {
        guard (1...65535).contains(from), (1...65535).contains(to), from <= to else { return nil }
        return .range(from: UInt16(from), to: UInt16(to))
    }

    public var total: Int {
        switch self {
        case .popular: PortTable.popular.count
        case let .range(from, to): to >= from ? Int(to) - Int(from) + 1 : 0
        case .all: 65535
        }
    }

    /// Порт с номером `index` по порядку проверки, `index < total`.
    public func port(at index: Int) -> UInt16 {
        switch self {
        case .popular: PortTable.popular[index].port
        case let .range(from, _): UInt16(Int(from) + index)
        case .all: UInt16(1 + index)
        }
    }

    /// Проверяет ли профиль этот порт.
    public func covers(_ port: UInt16) -> Bool {
        switch self {
        case .popular: PortTable.find(port) != nil
        case let .range(from, to): (from...to).contains(port)
        case .all: port >= Self.lowestPort
        }
    }
}
