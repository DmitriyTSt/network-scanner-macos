import Foundation
import GRDB
import ScannerCore

/// Схема базы. Таблицы и колонки — как в Room v4 Android-проекта, отличия описаны в docs/architecture.md §5.
enum HistoryDatabase {
    static var configuration: Configuration {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        // Адреса и имена не должны попасть в журнал вместе с текстом ошибки.
        configuration.publicStatementArguments = false
        return configuration
    }

    /// Применённую миграцию менять нельзя: у пользователя уже есть история. Новые таблицы — новой миграцией.
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1-history") { db in
            try db.execute(sql: """
                CREATE TABLE network (
                    id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
                    ssid TEXT,
                    subnet TEXT NOT NULL,
                    gateway TEXT,
                    gatewayMac TEXT,
                    userName TEXT,
                    kind TEXT NOT NULL
                );
                CREATE INDEX index_network_subnet ON network (subnet);

                CREATE TABLE device (
                    id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
                    networkId INTEGER NOT NULL REFERENCES network(id) ON DELETE CASCADE,
                    currentIp TEXT NOT NULL,
                    mac TEXT,
                    userName TEXT,
                    userType TEXT,
                    note TEXT,
                    firstSeenAt INTEGER NOT NULL,
                    lastSeenAt INTEGER NOT NULL,
                    firstScanId INTEGER NOT NULL
                );
                CREATE INDEX index_device_networkId ON device (networkId);

                CREATE TABLE device_mac (
                    networkId INTEGER NOT NULL,
                    mac TEXT NOT NULL,
                    deviceId INTEGER NOT NULL REFERENCES device(id) ON DELETE CASCADE,
                    PRIMARY KEY (networkId, mac)
                );
                CREATE INDEX index_device_mac_deviceId ON device_mac (deviceId);

                CREATE TABLE scan (
                    id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
                    networkId INTEGER NOT NULL REFERENCES network(id) ON DELETE CASCADE,
                    requestId TEXT NOT NULL,
                    startedAt INTEGER NOT NULL,
                    finishedAt INTEGER,
                    status TEXT NOT NULL,
                    failureCode TEXT,
                    mode TEXT NOT NULL DEFAULT 'QUICK'
                );
                CREATE INDEX index_scan_networkId ON scan (networkId);

                CREATE TABLE observation (
                    scanId INTEGER NOT NULL REFERENCES scan(id) ON DELETE CASCADE,
                    deviceId INTEGER NOT NULL REFERENCES device(id) ON DELETE CASCADE,
                    ip TEXT NOT NULL,
                    mac TEXT,
                    rttMs REAL,
                    at INTEGER NOT NULL,
                    PRIMARY KEY (scanId, deviceId, ip)
                );
                CREATE INDEX index_observation_deviceId ON observation (deviceId);

                CREATE TABLE ip_history (
                    id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
                    deviceId INTEGER NOT NULL REFERENCES device(id) ON DELETE CASCADE,
                    ip TEXT NOT NULL,
                    firstSeenAt INTEGER NOT NULL,
                    lastSeenAt INTEGER NOT NULL
                );
                CREATE INDEX index_ip_history_deviceId ON ip_history (deviceId);
                """)
        }
        migrator.registerMigration("v2-names") { db in
            try db.execute(sql: """
                CREATE TABLE device_name (
                    deviceId INTEGER NOT NULL REFERENCES device(id) ON DELETE CASCADE,
                    source TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    value TEXT NOT NULL,
                    firstSeenAt INTEGER NOT NULL,
                    lastSeenAt INTEGER NOT NULL,
                    PRIMARY KEY (deviceId, source, value)
                );
                CREATE INDEX index_device_name_deviceId ON device_name (deviceId);

                CREATE TABLE device_service (
                    deviceId INTEGER NOT NULL REFERENCES device(id) ON DELETE CASCADE,
                    source TEXT NOT NULL,
                    type TEXT NOT NULL,
                    name TEXT NOT NULL,
                    port INTEGER,
                    lastSeenAt INTEGER NOT NULL,
                    PRIMARY KEY (deviceId, source, type, name)
                );
                CREATE INDEX index_device_service_deviceId ON device_service (deviceId);

                CREATE TABLE device_attr (
                    deviceId INTEGER NOT NULL REFERENCES device(id) ON DELETE CASCADE,
                    source TEXT NOT NULL,
                    key TEXT NOT NULL,
                    value TEXT NOT NULL,
                    lastSeenAt INTEGER NOT NULL,
                    PRIMARY KEY (deviceId, source, key)
                );
                CREATE INDEX index_device_attr_deviceId ON device_attr (deviceId);
                """)
        }
        migrator.registerMigration("v3-ports") { db in
            try db.execute(sql: """
                CREATE TABLE device_port (
                    deviceId INTEGER NOT NULL REFERENCES device(id) ON DELETE CASCADE,
                    port INTEGER NOT NULL,
                    serviceGuess TEXT,
                    firstSeenAt INTEGER NOT NULL,
                    lastSeenAt INTEGER NOT NULL,
                    httpStatus INTEGER,
                    httpServer TEXT,
                    httpTitle TEXT,
                    httpLocation TEXT,
                    httpRealm TEXT,
                    tlsSubject TEXT,
                    tlsOrg TEXT,
                    tlsIssuer TEXT,
                    tlsNotAfter TEXT,
                    tlsSan TEXT,
                    tlsSelfSigned INTEGER,
                    PRIMARY KEY (deviceId, port)
                );
                CREATE INDEX index_device_port_deviceId ON device_port (deviceId);

                CREATE TABLE port_scan (
                    id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
                    deviceId INTEGER NOT NULL REFERENCES device(id) ON DELETE CASCADE,
                    requestId TEXT NOT NULL,
                    startedAt INTEGER NOT NULL,
                    finishedAt INTEGER,
                    profile TEXT NOT NULL,
                    fromPort INTEGER NOT NULL,
                    toPort INTEGER NOT NULL,
                    status TEXT NOT NULL,
                    checked INTEGER,
                    openCount INTEGER,
                    closedCount INTEGER,
                    timeouts INTEGER,
                    errors INTEGER,
                    failureCode TEXT
                );
                CREATE INDEX index_port_scan_deviceId ON port_scan (deviceId);
                """)
        }
        return migrator
    }
}

// MARK: - Значения и записи

extension IPv4Address: DatabaseValueConvertible {
    public var databaseValue: DatabaseValue { description.databaseValue }

    public static func fromDatabaseValue(_ value: DatabaseValue) -> IPv4Address? {
        String.fromDatabaseValue(value).flatMap { IPv4Address($0) }
    }
}

extension MacAddress: DatabaseValueConvertible {
    public var databaseValue: DatabaseValue { description.databaseValue }

    public static func fromDatabaseValue(_ value: DatabaseValue) -> MacAddress? {
        String.fromDatabaseValue(value).flatMap { MacAddress($0) }
    }
}

extension NetworkRecord.Kind: DatabaseValueConvertible {}
extension ScanRecord.Mode: DatabaseValueConvertible {}
extension ScanRecord.Status: DatabaseValueConvertible {}

extension NetworkRecord: FetchableRecord {}
extension DeviceRecord: FetchableRecord {}
extension ScanRecord: FetchableRecord {}
extension ObservationRecord: FetchableRecord {}
extension IpHistoryRecord: FetchableRecord {}
extension DeviceNameRecord: FetchableRecord {}
extension DeviceServiceRecord: FetchableRecord {}
extension DeviceAttrRecord: FetchableRecord {}
extension PortScanRecord: FetchableRecord {}
extension PortScanRecord.Profile: DatabaseValueConvertible {}

extension DevicePortRecord: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "device_port"
}
