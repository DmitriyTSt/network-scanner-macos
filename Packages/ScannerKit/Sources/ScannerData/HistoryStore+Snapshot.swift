import GRDB
import ScannerCore

/// Строка раздела «История».
public struct NetworkSummary: Hashable, Sendable, Identifiable {
    public let network: NetworkRecord
    public let deviceCount: Int
    public let lastScan: ScanRecord

    public var id: Int64 { network.id }
}

/// Устройство для показа: запись, производитель и статус относительно последнего скана.
public struct DeviceItem: Hashable, Sendable, Identifiable {
    public let device: DeviceRecord
    public let vendor: String?
    /// `nil`, если у сети ещё нет сканов.
    public let presence: HistoryMerger.Presence?
    /// IP из последнего скана, где устройство найдено. Первый — `device.currentIp`, остальные по возрастанию.
    public let ips: [IPv4Address]
    /// Сетевые имена, свежие первыми.
    public var names: [DeviceNameRecord] = []
    /// Сервисы по типу и имени.
    public var services: [DeviceServiceRecord] = []
    public var attrs: [DeviceAttrRecord] = []
    /// Имя из сетевых по правилам `NameChooser`.
    public var autoName: AutoName?
    /// Тип и модель по правилам `Recognizer`.
    public var recognition: Recognition?

    public var id: Int64 { device.id }

    /// Сколько ещё IP у устройства, кроме показываемого.
    public var extraIps: Int { ips.count - 1 }

    /// Найдено в последнем или идущем скане.
    public var isActive: Bool { presence == .found || presence == .new }

    /// Автоматический тип для значка: только при средней и высокой уверенности.
    public var confidentAutoType: DeviceType? { recognition?.confidentType }

    /// Тип пользователя, иначе уверенный автоматический.
    public var shownType: DeviceType? { device.deviceType ?? confidentAutoType }

    /// Имя пользователя, иначе автоматическое.
    public var shownName: String? { device.userName.flatMap { $0.isEmpty ? nil : $0 } ?? autoName?.value }

    /// Модель или производитель, которые устройство сообщило о себе.
    public func attr(_ key: AttrKey) -> String? {
        attrs.filter { $0.key == key.rawValue }.max { $0.lastSeenAt < $1.lastSeenAt }?.value
    }
}

public struct NetworkSnapshot: Hashable, Sendable {
    public let network: NetworkRecord
    public let lastScan: ScanRecord?
    /// Сначала найденные в последнем скане, внутри групп — по IP.
    public let items: [DeviceItem]

    public var foundCount: Int { items.count(where: \.isActive) }

    public func item(_ id: Int64?) -> DeviceItem? { items.first { $0.id == id } }

    /// Возможно, то же устройство под прежним случайным MAC.
    public func mergeSuggestion(for item: DeviceItem) -> DeviceItem? {
        guard let lastScan else { return nil }
        let suggestion = HistoryMerger.mergeSuggestion(
            for: item.device, among: items.map(\.device), lastScanId: lastScan.id,
            foundInLast: Set(items.filter(\.isActive).map(\.id))
        )
        return self.item(suggestion?.id)
    }

    /// С кем можно объединить, по возрастанию IP.
    public func mergeCandidates(for item: DeviceItem, seenTogether: Set<Int64>) -> [DeviceItem] {
        let ids = Set(
            HistoryMerger.mergeCandidates(for: item.device, among: items.map(\.device), seenTogether: seenTogether).map(\.id)
        )
        return items.filter { ids.contains($0.id) }
            .sorted { ($0.device.currentIp, $0.id) < ($1.device.currentIp, $1.id) }
    }
}

/// То, что нужно только открытой карточке.
public struct DeviceDetails: Hashable, Sendable {
    public let deviceId: Int64
    /// Периоды с одним IP склеены, новые сверху.
    public let ipHistory: [IpHistoryRecord]
    /// MAC устройства, кроме текущего: появляются после объединения.
    public let oldMacs: [MacAddress]
    /// Устройства, хотя бы раз найденные в одном скане с этим, включая его самого.
    public let seenTogether: Set<Int64>
    /// Время отклика, мс, из последнего скана, где устройство найдено.
    public let rtt: Double?
    /// Открытые порты по номеру.
    public let ports: [DevicePortRecord]
    public let lastPortScan: PortScanRecord?
}

extension HistoryStore {
    /// Все сети, начиная с той, которую сканировали последней. Новое значение приходит при каждом изменении.
    public func networks() -> some AsyncSequence<[NetworkSummary], any Error> {
        ValueObservation.tracking(Self.fetchSummaries).removeDuplicates().values(in: writer)
    }

    /// Сеть и её устройства. `nil`, если сеть удалена.
    public func snapshots(of networkId: Int64) -> some AsyncSequence<NetworkSnapshot?, any Error> {
        ValueObservation.tracking { try Self.fetchContents($0, networkId: networkId) }
            .removeDuplicates()
            .map { [vendors] in $0?.snapshot(vendors: vendors) }
            .values(in: writer)
    }

    /// Сведения для карточки. `nil`, если устройства больше нет: удалено или объединено с другим.
    public func details(of deviceId: Int64) -> some AsyncSequence<DeviceDetails?, any Error> {
        ValueObservation.tracking { try Self.fetchDetails($0, deviceId: deviceId) }.removeDuplicates().values(in: writer)
    }

    static func fetchDetails(_ db: Database, deviceId: Int64) throws -> DeviceDetails? {
        guard let device = try device(db, id: deviceId) else { return nil }
        let periods = try IpHistoryRecord.fetchAll(
            db, sql: "SELECT * FROM ip_history WHERE deviceId = ?", arguments: [deviceId]
        )
        let macs = try MacAddress.fetchAll(
            db, sql: "SELECT mac FROM device_mac WHERE deviceId = ? ORDER BY mac", arguments: [deviceId]
        )
        // Адресов в скане может быть несколько: показываемый важнее.
        let rtt = try Optional<Double>.fetchOne(db, sql: """
            SELECT rttMs FROM observation WHERE deviceId = ? ORDER BY scanId DESC, ip = ? DESC LIMIT 1
            """, arguments: [deviceId, device.currentIp])
        return DeviceDetails(
            deviceId: deviceId,
            ipHistory: HistoryMerger.collapseIpHistory(periods),
            oldMacs: macs.filter { $0 != device.mac },
            seenTogether: try seenTogether(db, deviceId: deviceId),
            rtt: rtt ?? nil,
            ports: try ports(db, deviceId: deviceId),
            lastPortScan: try lastPortScan(db, deviceId: deviceId)
        )
    }

    static func fetchSummaries(_ db: Database) throws -> [NetworkSummary] {
        // У сети всегда есть скан: их записи появляются в одной транзакции.
        let networks = try NetworkRecord.fetchAll(db, sql: "SELECT * FROM network")
        return try networks.compactMap { network in
            guard let scan = try lastScan(db, networkId: network.id) else { return nil }
            let count = try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM device WHERE networkId = ?", arguments: [network.id]
            )
            return NetworkSummary(network: network, deviceCount: count ?? 0, lastScan: scan)
        }
        .sorted { ($0.lastScan.startedAt, $0.id) > ($1.lastScan.startedAt, $1.id) }
    }

    static func fetchContents(_ db: Database, networkId: Int64) throws -> NetworkContents? {
        guard let network = try NetworkRecord.fetchOne(
            db, sql: "SELECT * FROM network WHERE id = ?", arguments: [networkId]
        ) else { return nil }
        let lastScan = try lastScan(db, networkId: networkId)
        // Текущие IP: адреса из последнего скана, в котором устройство найдено.
        let ips = try Row.fetchAll(db, sql: """
            SELECT o.deviceId, o.ip FROM observation o JOIN device d ON d.id = o.deviceId
            WHERE d.networkId = ?
              AND o.scanId = (SELECT MAX(o2.scanId) FROM observation o2 WHERE o2.deviceId = o.deviceId)
            """, arguments: [networkId])
        func rows<Record: FetchableRecord>(_ table: String) throws -> [Int64: [Record]] {
            let rows = try Row.fetchAll(db, sql: """
                SELECT t.* FROM \(table) t JOIN device d ON d.id = t.deviceId WHERE d.networkId = ?
                """, arguments: [networkId])
            return try Dictionary(grouping: rows, by: { $0["deviceId"] as Int64 }).mapValues { try $0.map(Record.init(row:)) }
        }
        return NetworkContents(
            network: network,
            lastScan: lastScan,
            scanCount: try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM scan WHERE networkId = ?", arguments: [networkId]
            ) ?? 0,
            devices: try DeviceRecord.fetchAll(
                db, sql: "SELECT * FROM device WHERE networkId = ?", arguments: [networkId]
            ),
            found: try lastScan.map {
                try Int64.fetchSet(db, sql: "SELECT deviceId FROM observation WHERE scanId = ?", arguments: [$0.id])
            } ?? [],
            ips: Dictionary(grouping: ips, by: { $0["deviceId"] }).mapValues { $0.map { $0["ip"] } },
            names: try rows("device_name"),
            services: try rows("device_service"),
            attrs: try rows("device_attr"),
            ports: try rows("device_port")
        )
    }

    private static func lastScan(_ db: Database, networkId: Int64) throws -> ScanRecord? {
        try ScanRecord.fetchOne(
            db, sql: "SELECT * FROM scan WHERE networkId = ? ORDER BY startedAt DESC, id DESC LIMIT 1",
            arguments: [networkId]
        )
    }
}

/// Сеть, как она записана в базе.
struct NetworkContents: Equatable {
    let network: NetworkRecord
    let lastScan: ScanRecord?
    let scanCount: Int
    let devices: [DeviceRecord]
    let found: Set<Int64>
    let ips: [Int64: [IPv4Address]]
    let names: [Int64: [DeviceNameRecord]]
    let services: [Int64: [DeviceServiceRecord]]
    let attrs: [Int64: [DeviceAttrRecord]]
    let ports: [Int64: [DevicePortRecord]]

    func snapshot(vendors: OuiDatabase, recognizer: Recognizer = .standard) -> NetworkSnapshot {
        let items = devices.map { device in
            let names = (names[device.id] ?? []).sorted { ($0.lastSeenAt, $1.value) > ($1.lastSeenAt, $0.value) }
            let attrs = (attrs[device.id] ?? []).sorted { ($0.key, $0.source) < ($1.key, $1.source) }
            let services = (services[device.id] ?? []).sorted { ($0.type, $0.name) < ($1.type, $1.name) }
            let vendor = vendors.vendor(of: device.mac)
            let ports = (ports[device.id] ?? []).sorted { $0.port < $1.port }
            let facts = DeviceFacts(
                vendor: vendor,
                randomMac: device.mac?.isRandom == true,
                isGateway: network.gateway != nil && network.gateway == device.currentIp,
                names: names,
                services: services,
                attrs: attrs,
                openPorts: Set(ports.map(\.port)),
                webTexts: ports.flatMap(\.details.texts)
            )
            return DeviceItem(
                device: device,
                vendor: vendor,
                presence: lastScan.map {
                    HistoryMerger.presence(
                        of: device, lastScan: $0, foundInLast: found.contains(device.id), lastScanIsFirst: scanCount <= 1
                    )
                },
                ips: HistoryMerger.currentIps(of: device, observed: ips[device.id] ?? []),
                names: names,
                services: services,
                attrs: attrs,
                autoName: NameChooser.pick(names, attrs: attrs),
                recognition: recognizer.recognize(facts)
            )
        }
        return NetworkSnapshot(
            network: network,
            lastScan: lastScan,
            items: items.sorted {
                ($0.isActive ? 0 : 1, $0.device.currentIp, $0.id) < ($1.isActive ? 0 : 1, $1.device.currentIp, $1.id)
            }
        )
    }
}
