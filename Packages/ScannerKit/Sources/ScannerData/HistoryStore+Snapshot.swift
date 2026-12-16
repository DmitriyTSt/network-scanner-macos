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

    public var id: Int64 { device.id }

    /// Сколько ещё IP у устройства, кроме показываемого.
    public var extraIps: Int { ips.count - 1 }

    /// Найдено в последнем или идущем скане.
    public var isActive: Bool { presence == .found || presence == .new }

    /// Имя, которое дал пользователь. Автоматические имена появятся на этапе 5.
    public var shownName: String? { device.userName.flatMap { $0.isEmpty ? nil : $0 } }
}

public struct NetworkSnapshot: Hashable, Sendable {
    public let network: NetworkRecord
    public let lastScan: ScanRecord?
    /// Сначала найденные в последнем скане, внутри групп — по IP.
    public let items: [DeviceItem]

    public var foundCount: Int { items.count(where: \.isActive) }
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
            ips: Dictionary(grouping: ips, by: { $0["deviceId"] }).mapValues { $0.map { $0["ip"] } }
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

    func snapshot(vendors: OuiDatabase) -> NetworkSnapshot {
        let items = devices.map { device in
            DeviceItem(
                device: device,
                vendor: vendors.vendor(of: device.mac),
                presence: lastScan.map {
                    HistoryMerger.presence(
                        of: device, lastScan: $0, foundInLast: found.contains(device.id), lastScanIsFirst: scanCount <= 1
                    )
                },
                ips: HistoryMerger.currentIps(of: device, observed: ips[device.id] ?? [])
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
