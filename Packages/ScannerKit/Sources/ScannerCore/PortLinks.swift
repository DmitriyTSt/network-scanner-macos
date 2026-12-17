/// Что сделать по клику на открытый порт. Перенос `data/PortLinks.kt`.
public enum PortAction: Hashable, Sendable {
    /// Веб-интерфейс: открыть в браузере.
    case web(url: String, address: String)
    /// Известный протокол со своей схемой (ssh://, smb://…): открыть приложением, если оно есть.
    case app(uri: String, scheme: String, address: String)
    /// Открыть нечем — скопировать адрес.
    case copy(address: String)

    /// `ip:port` — на случай, если открыть нечем.
    public var address: String {
        switch self {
        case let .web(_, address), let .app(_, _, address), let .copy(address): address
        }
    }
}

/// Как открыть порт: веб — по HTTP/TLS-ответу или номеру, известные протоколы — своей схемой, остальное —
/// копированием адреса. Только по собранным наблюдениям, без новых запросов.
public enum PortLinks {
    private static let httpPorts: Set<UInt16> = [80, 81, 591, 5000, 7080, 8000, 8008, 8080, 8081, 8088, 8090, 8096, 8123, 8888, 9000, 9091]
    private static let httpsPorts: Set<UInt16> = [443, 5001, 7443, 8443, 9443]

    private static let appSchemes: [UInt16: String] = [
        21: "ftp",
        22: "ssh",
        23: "telnet",
        139: "smb",
        445: "smb",
        554: "rtsp",
        8554: "rtsp",
        5900: "vnc",
        5901: "vnc",
    ]

    public static func action(ip: IPv4Address, port: UInt16, details: PortDetails?) -> PortAction {
        let details = details ?? PortDetails()
        let address = "\(ip):\(port)"
        let web = details.hasHttp || details.hasTls || httpPorts.contains(port) || httpsPorts.contains(port)
        // На известном порту другого протокола TLS-сертификат не делает его веб-интерфейсом.
        if let scheme = appSchemes[port], !details.hasHttp {
            let uri = switch scheme {
            case "smb": "smb://\(ip)/"
            case "rtsp": "rtsp://\(address)/"
            default: "\(scheme)://\(address)"
            }
            return .app(uri: uri, scheme: scheme, address: address)
        }
        if web {
            let https = details.hasTls || httpsPorts.contains(port)
            let host = port == (https ? 443 : 80) ? ip.description : address
            return .web(url: https ? "https://\(host)/" : "http://\(host)/", address: address)
        }
        return .copy(address: address)
    }
}
