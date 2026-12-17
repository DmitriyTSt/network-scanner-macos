import Foundation
import GRDB
import ScannerCore

/// История сетей в SQLite: запись сканов и действия пользователя. Чтение — в `HistoryStore+Snapshot.swift`.
///
/// Запросы и порядок вставки перенесены из `HistoryDao` (`data/Daos.kt`).
public final class HistoryStore: Sendable {
    let writer: any DatabaseWriter
    let vendors: OuiDatabase

    /// Открывает или создаёт базу. Сканы, не законченные прошлым запуском, помечает прерванными.
    public convenience init(url: URL, now: Int64 = .now) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try self.init(writer: DatabasePool(path: url.path(percentEncoded: false), configuration: HistoryDatabase.configuration), now: now)
    }

    /// База в памяти: живёт до закрытия приложения.
    public static func inMemory() throws -> HistoryStore {
        try HistoryStore(writer: DatabaseQueue(configuration: HistoryDatabase.configuration), now: .now)
    }

    init(writer: any DatabaseWriter, vendors: OuiDatabase = .standard, now: Int64) throws {
        self.writer = writer
        self.vendors = vendors
        try HistoryDatabase.migrator.migrate(writer)
        try writer.write { db in
            try db.execute(
                sql: """
                    UPDATE scan SET status = 'FAILED', finishedAt = ?, failureCode = 'INTERRUPTED'
                    WHERE status = 'RUNNING'
                    """,
                arguments: [now]
            )
            try db.execute(
                sql: """
                    UPDATE port_scan SET status = 'FAILED', finishedAt = ?, failureCode = 'INTERRUPTED'
                    WHERE status = 'RUNNING'
                    """,
                arguments: [now]
            )
        }
    }

    // MARK: - Сети

    /// Пустое имя возвращает название по умолчанию.
    public func renameNetwork(_ id: Int64, to name: String) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try await writer.write { db in
            try db.execute(
                sql: "UPDATE network SET userName = ? WHERE id = ?",
                arguments: [name.isEmpty ? nil : name, id]
            )
        }
    }

    /// Вместе с сетью удаляются её устройства, сканы и наблюдения.
    public func deleteNetwork(_ id: Int64) async throws {
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM network WHERE id = ?", arguments: [id])
        }
    }

    /// Название стало известно после скана, например с разрешением геолокации. Уже известное не меняет.
    public func setMissingSSID(_ ssid: String, network id: Int64) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE network SET ssid = ? WHERE id = ? AND ssid IS NULL", arguments: [ssid, id])
        }
    }

    private static func matchNetwork(_ db: Database, _ identity: NetworkIdentity) throws -> NetworkRecord? {
        let known = try NetworkRecord.fetchAll(db, sql: """
            SELECT n.* FROM network n WHERE n.subnet = ?
            ORDER BY (SELECT MAX(s.startedAt) FROM scan s WHERE s.networkId = n.id) DESC, n.id DESC
            """, arguments: [identity.subnet])
        return NetworkMatcher.match(identity, in: known)
    }

    /// Находит сеть или заводит новую и обновляет то, что о ней теперь известно.
    private func ensureNetwork(_ db: Database, _ interface: NetworkInterface, _ identity: NetworkIdentity) throws -> Int64 {
        guard let network = try Self.matchNetwork(db, identity) else {
            try db.execute(
                sql: "INSERT INTO network (ssid, subnet, gateway, gatewayMac, kind) VALUES (?, ?, ?, ?, ?)",
                arguments: [identity.ssid, identity.subnet, interface.gateway, identity.gatewayMac, interface.recordKind]
            )
            return db.lastInsertedRowID
        }
        try db.execute(
            sql: """
                UPDATE network SET ssid = COALESCE(?, ssid), gateway = COALESCE(?, gateway),
                    gatewayMac = COALESCE(?, gatewayMac), kind = ?
                WHERE id = ?
                """,
            arguments: [identity.ssid, interface.gateway, identity.gatewayMac, interface.recordKind, network.id]
        )
        return network.id
    }

    // MARK: - Действия с устройством

    /// Имя, тип и заметка. Пустая строка означает «не задано».
    public func saveUserFields(of deviceId: Int64, name: String?, type: DeviceType?, note: String?) async throws {
        func cleaned(_ text: String?) -> String? {
            let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }
        try await writer.write { [name = cleaned(name), note = cleaned(note)] db in
            try db.execute(
                sql: "UPDATE device SET userName = ?, userType = ?, note = ? WHERE id = ?",
                arguments: [name, type?.rawValue, note, deviceId]
            )
        }
    }

    /// Объединяет две записи и возвращает номер оставшейся.
    ///
    /// `nil`, если объединять нельзя: записи уже нет, или оба устройства встретились в одном скане.
    /// Второе проверяется здесь, а не только в списке выбора: скан мог найти их, пока пользователь решал.
    public func merge(_ aId: Int64, _ bId: Int64) async throws -> Int64? {
        try await writer.write { db in
            guard aId != bId, let a = try Self.device(db, id: aId), let b = try Self.device(db, id: bId),
                  a.networkId == b.networkId, try !Self.seenTogether(db, deviceId: aId).contains(bId)
            else { return nil }
            let (keep, gone) = HistoryMerger.merge(a, b)
            try Self.moveAll(db, from: gone.id, to: keep.id)
            try db.execute(sql: "DELETE FROM device WHERE id = ?", arguments: [gone.id])
            try db.execute(
                sql: """
                    UPDATE device SET currentIp = ?, mac = ?, userName = ?, userType = ?, note = ?,
                        firstSeenAt = ?, lastSeenAt = ?
                    WHERE id = ?
                    """,
                arguments: [
                    keep.currentIp, keep.mac, keep.userName, keep.userType, keep.note,
                    keep.firstSeenAt, keep.lastSeenAt, keep.id,
                ]
            )
            return keep.id
        }
    }

    static func device(_ db: Database, id: Int64) throws -> DeviceRecord? {
        try DeviceRecord.fetchOne(db, sql: "SELECT * FROM device WHERE id = ?", arguments: [id])
    }

    /// Устройства, хотя бы раз найденные в одном скане с этим, включая его самого.
    static func seenTogether(_ db: Database, deviceId: Int64) throws -> Set<Int64> {
        try Int64.fetchSet(db, sql: """
            SELECT DISTINCT o2.deviceId FROM observation o1 JOIN observation o2 ON o2.scanId = o1.scanId
            WHERE o1.deviceId = ?
            """, arguments: [deviceId])
    }

    // MARK: - Сканы

    func startScan(
        on interface: NetworkInterface, identity: NetworkIdentity, requestId: String, mode: ScanRecord.Mode, now: Int64
    ) async throws -> (scanId: Int64, networkId: Int64) {
        try await writer.write { db in
            let networkId = try self.ensureNetwork(db, interface, identity)
            try db.execute(
                sql: "INSERT INTO scan (networkId, requestId, startedAt, status, mode) VALUES (?, ?, ?, ?, ?)",
                arguments: [networkId, requestId, now, ScanRecord.Status.running, mode]
            )
            return (db.lastInsertedRowID, networkId)
        }
    }

    func finishScan(_ id: Int64, status: ScanRecord.Status, failureCode: String?, now: Int64) async throws {
        try await writer.write { db in
            try db.execute(
                sql: "UPDATE scan SET status = ?, finishedAt = ?, failureCode = ? WHERE id = ?",
                arguments: [status, now, failureCode, id]
            )
        }
    }

    // MARK: - Наблюдения

    /// Наблюдение устройства в скане. Поиск по MAC, включая прежние после объединения, без MAC — по IP.
    /// Возвращает номер устройства.
    @discardableResult
    func recordFound(
        networkId: Int64, scanId: Int64, mac: MacAddress?, ip: IPv4Address, rttMs: Double?, now: Int64
    ) async throws -> Int64 {
        try await writer.write { db in
            try Self.recordFound(db, networkId: networkId, scanId: scanId, mac: mac, ip: ip, rttMs: rttMs, now: now)
        }
    }

    private static func recordFound(
        _ db: Database, networkId: Int64, scanId: Int64, mac: MacAddress?, ip: IPv4Address, rttMs: Double?, now: Int64
    ) throws -> Int64 {
        let existing = if let mac {
            try deviceByMac(db, networkId: networkId, scanId: scanId, mac: mac, ip: ip)
        } else {
            // Без MAC (имя пришло раньше ARP): сначала устройство без MAC, затем найденное с этим IP
            // в этом скане (второй IP узла не равен currentIp), затем любое с этим IP.
            try macLessDevice(db, networkId: networkId, ip: ip)
                ?? observedDevice(db, scanId: scanId, ip: ip)
                ?? deviceByIp(db, networkId: networkId, ip: ip)
        }

        let deviceId: Int64
        if let existing {
            deviceId = existing.id
            let inScan = try observedIps(db, scanId: scanId, deviceId: deviceId)
            // Несколько IP в одном скане (провод и Wi-Fi): показывается меньший.
            let shownIp = (inScan + [ip]).min()!
            try update(db, HistoryMerger.seen(existing, mac: mac, ip: shownIp, now: now))
            let reference = try referenceScan(db, deviceId: deviceId, before: scanId, ip: ip)
            let inReference = try reference.map { try observedIps(db, scanId: $0, deviceId: deviceId) } ?? []
            if HistoryMerger.extendsIpPeriod(ip, inScan: inScan, inReference: inReference),
               let period = try lastIpPeriod(db, deviceId: deviceId, ip: ip) {
                try db.execute(sql: "UPDATE ip_history SET lastSeenAt = ? WHERE id = ?", arguments: [now, period])
            } else {
                try insertIpPeriod(db, deviceId: deviceId, ip: ip, now: now)
            }
        } else {
            deviceId = try insert(
                db, HistoryMerger.newDevice(networkId: networkId, scanId: scanId, mac: mac, ip: ip, now: now)
            )
            if let mac { try insertMac(db, networkId: networkId, mac: mac, deviceId: deviceId) }
            try insertIpPeriod(db, deviceId: deviceId, ip: ip, now: now)
        }

        // Повторное наблюдение дополняет первое: время остаётся от первого.
        try db.execute(
            sql: """
                INSERT INTO observation (scanId, deviceId, ip, mac, rttMs, at) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT (scanId, deviceId, ip) DO UPDATE SET
                    mac = COALESCE(excluded.mac, mac), rttMs = COALESCE(excluded.rttMs, rttMs)
                """,
            arguments: [scanId, deviceId, ip, mac, rttMs, now]
        )
        return deviceId
    }

    /// Сведения от устройства одной транзакцией вместе с наблюдением. Перенос `HistoryDao.recordInfo`.
    /// Возвращает номер устройства.
    @discardableResult
    func recordInfo(
        networkId: Int64, scanId: Int64, mac: MacAddress?, ip: IPv4Address, source: InfoSource, _ enrichment: Enrichment,
        now: Int64
    ) async throws -> Int64 {
        try await writer.write { db in
            let deviceId = try Self.recordFound(
                db, networkId: networkId, scanId: scanId, mac: mac, ip: ip, rttMs: nil, now: now
            )
            for name in enrichment.names {
                try db.execute(sql: """
                    INSERT INTO device_name (deviceId, source, kind, value, firstSeenAt, lastSeenAt) VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT (deviceId, source, value) DO UPDATE SET lastSeenAt = excluded.lastSeenAt, kind = excluded.kind
                    """, arguments: [deviceId, source.rawValue, name.kind.rawValue, name.value, now, now])
            }
            for service in enrichment.services {
                // Без порта (только PTR) известный порт не затирается.
                try db.execute(sql: """
                    INSERT INTO device_service (deviceId, source, type, name, port, lastSeenAt) VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT (deviceId, source, type, name) DO UPDATE SET
                        port = COALESCE(excluded.port, port), lastSeenAt = excluded.lastSeenAt
                    """, arguments: [deviceId, source.rawValue, service.type, service.name, service.port, now])
            }
            for attr in enrichment.attrs {
                try db.execute(sql: """
                    INSERT OR REPLACE INTO device_attr (deviceId, source, key, value, lastSeenAt) VALUES (?, ?, ?, ?, ?)
                    """, arguments: [deviceId, source.rawValue, attr.key.rawValue, attr.value, now])
            }
            return deviceId
        }
    }

    /// Адреса известных устройств сети интерфейса для пробуждения в полном скане, самые свежие сначала.
    /// Перенос `HistoryRepository.hints`. Короткий запрос по индексу, поэтому синхронный: скан начинается без задержки.
    public func knownAddresses(for interface: NetworkInterface, limit: Int) throws -> [IPv4Address] {
        guard let identity = interface.networkIdentity else { return [] }
        return try writer.read { db in
            guard let network = try Self.matchNetwork(db, identity) else { return [] }
            return try IPv4Address.fetchAll(db, sql: """
                SELECT currentIp FROM device WHERE networkId = ? ORDER BY lastSeenAt DESC, id DESC LIMIT ?
                """, arguments: [network.id, limit])
        }
    }

    private static func deviceByMac(
        _ db: Database, networkId: Int64, scanId: Int64, mac: MacAddress, ip: IPv4Address
    ) throws -> DeviceRecord? {
        let existing = try DeviceRecord.fetchOne(db, sql: """
            SELECT d.* FROM device d JOIN device_mac m ON m.deviceId = d.id WHERE m.networkId = ? AND m.mac = ?
            """, arguments: [networkId, mac])
        // Запись без MAC с этим IP, заведённая в этом же скане по ответу на multicast раньше ARP.
        guard let orphan = try macLessDevice(db, networkId: networkId, ip: ip) else { return existing }
        let seen = try !observedIps(db, scanId: scanId, deviceId: orphan.id).isEmpty

        switch HistoryMerger.orphanAction(byMacId: existing?.id, orphanId: orphan.id, orphanSeenInScan: seen) {
        case .none:
            return existing
        case .adopt:
            try insertMac(db, networkId: networkId, mac: mac, deviceId: orphan.id)
            return orphan
        case .absorb:
            guard let existing else { return nil }
            try moveAll(db, from: orphan.id, to: existing.id)
            try db.execute(sql: "DELETE FROM device WHERE id = ?", arguments: [orphan.id])
            return existing
        }
    }

    private static func macLessDevice(_ db: Database, networkId: Int64, ip: IPv4Address) throws -> DeviceRecord? {
        try DeviceRecord.fetchOne(
            db, sql: "SELECT * FROM device WHERE networkId = ? AND mac IS NULL AND currentIp = ? LIMIT 1",
            arguments: [networkId, ip]
        )
    }

    /// Устройство, уже найденное в этом скане с данным IP.
    private static func observedDevice(_ db: Database, scanId: Int64, ip: IPv4Address) throws -> DeviceRecord? {
        try DeviceRecord.fetchOne(db, sql: """
            SELECT d.* FROM device d JOIN observation o ON o.deviceId = d.id WHERE o.scanId = ? AND o.ip = ? LIMIT 1
            """, arguments: [scanId, ip])
    }

    private static func deviceByIp(_ db: Database, networkId: Int64, ip: IPv4Address) throws -> DeviceRecord? {
        try DeviceRecord.fetchOne(db, sql: """
            SELECT * FROM device WHERE networkId = ? AND currentIp = ? ORDER BY lastSeenAt DESC, id DESC LIMIT 1
            """, arguments: [networkId, ip])
    }

    private static func observedIps(_ db: Database, scanId: Int64, deviceId: Int64) throws -> [IPv4Address] {
        try IPv4Address.fetchAll(
            db, sql: "SELECT ip FROM observation WHERE scanId = ? AND deviceId = ?", arguments: [scanId, deviceId]
        )
    }

    /// Прошлый скан, с которым сравнивается `ip` для истории: последний, где устройство найдено с этим IP
    /// или найдено в полностью завершённом скане. Неполный скан без этого IP ничего не доказывает.
    private static func referenceScan(
        _ db: Database, deviceId: Int64, before scanId: Int64, ip: IPv4Address
    ) throws -> Int64? {
        try Int64.fetchOne(db, sql: """
            SELECT MAX(o.scanId) FROM observation o JOIN scan s ON s.id = o.scanId
            WHERE o.deviceId = ? AND o.scanId < ? AND (o.ip = ? OR s.status = 'DONE')
            """, arguments: [deviceId, scanId, ip])
    }

    private static func lastIpPeriod(_ db: Database, deviceId: Int64, ip: IPv4Address) throws -> Int64? {
        try Int64.fetchOne(db, sql: """
            SELECT id FROM ip_history WHERE deviceId = ? AND ip = ? ORDER BY lastSeenAt DESC, id DESC LIMIT 1
            """, arguments: [deviceId, ip])
    }

    private static func insertIpPeriod(_ db: Database, deviceId: Int64, ip: IPv4Address, now: Int64) throws {
        try db.execute(
            sql: "INSERT INTO ip_history (deviceId, ip, firstSeenAt, lastSeenAt) VALUES (?, ?, ?, ?)",
            arguments: [deviceId, ip, now, now]
        )
    }

    private static func insertMac(_ db: Database, networkId: Int64, mac: MacAddress, deviceId: Int64) throws {
        try db.execute(
            sql: "INSERT OR IGNORE INTO device_mac (networkId, mac, deviceId) VALUES (?, ?, ?)",
            arguments: [networkId, mac, deviceId]
        )
    }

    private static func insert(_ db: Database, _ device: DeviceRecord) throws -> Int64 {
        try db.execute(
            sql: """
                INSERT INTO device (networkId, currentIp, mac, userName, userType, note, firstSeenAt, lastSeenAt, firstScanId)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                device.networkId, device.currentIp, device.mac, device.userName, device.userType, device.note,
                device.firstSeenAt, device.lastSeenAt, device.firstScanId,
            ]
        )
        return db.lastInsertedRowID
    }

    /// Только сетевые поля: имя, тип и заметку скан не трогает.
    private static func update(_ db: Database, _ device: DeviceRecord) throws {
        try db.execute(
            sql: "UPDATE device SET currentIp = ?, mac = ?, lastSeenAt = ? WHERE id = ?",
            arguments: [device.currentIp, device.mac, device.lastSeenAt, device.id]
        )
    }

    /// Совпавшие наблюдения остаются у удаляемой записи и уходят каскадом.
    private static func moveAll(_ db: Database, from: Int64, to: Int64) throws {
        for sql in [
            "UPDATE OR IGNORE observation SET deviceId = ? WHERE deviceId = ?",
            "UPDATE ip_history SET deviceId = ? WHERE deviceId = ?",
            "UPDATE device_mac SET deviceId = ? WHERE deviceId = ?",
            "UPDATE OR IGNORE device_name SET deviceId = ? WHERE deviceId = ?",
            "UPDATE OR IGNORE device_service SET deviceId = ? WHERE deviceId = ?",
            "UPDATE OR IGNORE device_attr SET deviceId = ? WHERE deviceId = ?",
            "UPDATE OR IGNORE device_port SET deviceId = ? WHERE deviceId = ?",
            "UPDATE port_scan SET deviceId = ? WHERE deviceId = ?",
        ] {
            try db.execute(sql: sql, arguments: [to, from])
        }
    }
}

extension NetworkInterface {
    var recordKind: NetworkRecord.Kind {
        switch kind {
        case .wifi: .wifi
        case .ethernet: .ethernet
        case .bridge, .vpn, .other: .other
        }
    }
}

extension Int64 {
    /// Текущее время, миллисекунды Unix.
    public static var now: Int64 { Int64(Date.now.timeIntervalSince1970 * 1000) }
}
