import Foundation
import GRDB
import ScannerCore

/// Открытые порты и сканы портов. Порядок записи — как `HistoryDao` Android.
extension HistoryStore {
    /// `nil`, если устройства уже нет (объединено с другим): тогда скан не записывается.
    func startPortScan(deviceId: Int64, requestId: String, profile: PortProfile, now: Int64) async throws -> Int64? {
        try await writer.write { db in
            guard try Self.device(db, id: deviceId) != nil else { return nil }
            let record = profile.record
            try db.execute(
                sql: """
                    INSERT INTO port_scan (deviceId, requestId, startedAt, profile, fromPort, toPort, status)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [deviceId, requestId, now, record.profile, record.from, record.to, ScanRecord.Status.running]
            )
            return db.lastInsertedRowID
        }
    }

    func recordOpenPort(deviceId: Int64, port: Int, guess: String?, now: Int64) async throws {
        try await writer.write { db in
            var row = try Self.port(db, deviceId: deviceId, port: port)
                ?? DevicePortRecord(deviceId: deviceId, port: port, serviceGuess: guess, firstSeenAt: now, lastSeenAt: now)
            row.serviceGuess = guess ?? row.serviceGuess
            row.lastSeenAt = now
            try row.insert(db, onConflict: .replace)
        }
    }

    func recordPortDetails(deviceId: Int64, port: Int, details: PortDetails, now: Int64) async throws {
        try await writer.write { db in
            var row = try Self.port(db, deviceId: deviceId, port: port)
                ?? DevicePortRecord(deviceId: deviceId, port: port, serviceGuess: nil, firstSeenAt: now, lastSeenAt: now)
            row = row.withDetails(details)
            row.lastSeenAt = now
            try row.insert(db, onConflict: .replace)
        }
    }

    /// Итог скана. Завершённый скан убирает проверенные порты, которые не открыты; отменённый и прерванный — нет.
    func finishPortScan(
        _ id: Int64, deviceId: Int64, status: ScanRecord.Status, counts: PortCounts?, checked: Int?,
        failureCode: String?, profile: PortProfile, open: Set<Int>, now: Int64
    ) async throws {
        try await writer.write { db in
            try db.execute(
                sql: """
                    UPDATE port_scan SET status = ?, finishedAt = ?, checked = ?, openCount = ?, closedCount = ?,
                        timeouts = ?, errors = ?, failureCode = ?
                    WHERE id = ?
                    """,
                arguments: [
                    status, now, checked, counts?.open, counts?.closed, counts?.timeouts, counts?.errors, failureCode, id,
                ]
            )
            guard status == .done else { return }
            let known = try Int.fetchAll(db, sql: "SELECT port FROM device_port WHERE deviceId = ?", arguments: [deviceId])
            let gone = profile.portsToRemove(known: known, open: open)
            guard !gone.isEmpty else { return }
            try db.execute(
                sql: "DELETE FROM device_port WHERE deviceId = ? AND port IN (\(databaseQuestionMarks(count: gone.count)))",
                arguments: StatementArguments([deviceId] + gone)
            )
        }
    }

    static func port(_ db: Database, deviceId: Int64, port: Int) throws -> DevicePortRecord? {
        try DevicePortRecord.fetchOne(
            db, sql: "SELECT * FROM device_port WHERE deviceId = ? AND port = ?", arguments: [deviceId, port]
        )
    }

    static func ports(_ db: Database, deviceId: Int64) throws -> [DevicePortRecord] {
        try DevicePortRecord.fetchAll(
            db, sql: "SELECT * FROM device_port WHERE deviceId = ? ORDER BY port", arguments: [deviceId]
        )
    }

    static func lastPortScan(_ db: Database, deviceId: Int64) throws -> PortScanRecord? {
        try PortScanRecord.fetchOne(
            db, sql: "SELECT * FROM port_scan WHERE deviceId = ? ORDER BY startedAt DESC, id DESC LIMIT 1",
            arguments: [deviceId]
        )
    }
}
