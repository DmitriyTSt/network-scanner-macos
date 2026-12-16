/// Чистые правила истории: как наблюдение меняет устройство и какой статус показывать
/// относительно последнего скана. Перенос `data/HistoryMerger.kt`.
public enum HistoryMerger {
    public static func newDevice(
        networkId: Int64, scanId: Int64, mac: MacAddress?, ip: IPv4Address, now: Int64
    ) -> DeviceRecord {
        DeviceRecord(
            networkId: networkId, currentIp: ip, mac: mac, firstSeenAt: now, lastSeenAt: now, firstScanId: scanId
        )
    }

    /// Новое сетевое наблюдение. Пользовательские поля не меняются никогда.
    public static func seen(_ device: DeviceRecord, mac: MacAddress?, ip: IPv4Address, now: Int64) -> DeviceRecord {
        var device = device
        device.currentIp = ip
        device.mac = mac ?? device.mac
        device.lastSeenAt = max(device.lastSeenAt, now)
        return device
    }

    /// Продлить ли последний период `ip` в истории, а не открыть новый. Да — если этот IP уже был
    /// у устройства в этом скане или в опорном прошлом скане (`HistoryStore.referenceScan`).
    /// Одновременные IP (провод и Wi-Fi) так не создают строк, а настоящая смена A → B → A
    /// по-прежнему даёт три периода.
    public static func extendsIpPeriod(
        _ ip: IPv4Address, inScan: [IPv4Address], inReference: [IPv4Address]
    ) -> Bool {
        inScan.contains(ip) || inReference.contains(ip)
    }

    /// Что делать с записью без MAC, когда в этом же скане пришло наблюдение того же IP с MAC.
    /// Такую запись заводит узел, ответивший на multicast раньше, чем на ARP.
    public enum OrphanAction: Hashable, Sendable {
        case none
        /// Устройства с этим MAC нет: запись получает MAC.
        case adopt
        /// Устройство есть: запись вливается в него.
        case absorb
    }

    public static func orphanAction(byMacId: Int64?, orphanId: Int64?, orphanSeenInScan: Bool) -> OrphanAction {
        guard let orphanId, orphanSeenInScan else { return .none }
        guard let byMacId else { return .adopt }
        return byMacId == orphanId ? .none : .absorb
    }

    /// Статус устройства относительно последнего или идущего скана сети.
    public enum Presence: Hashable, Sendable {
        case found
        /// Увидено впервые в последнем скане. Первый скан сети никого новым не помечает.
        case new
        /// Скан идёт, устройство пока не найдено.
        case pending
        /// Скан завершён полностью, устройство не ответило.
        case notDetected
        /// Скан неполный: про отсутствие ничего сказать нельзя.
        case unchecked
    }

    public static func presence(
        of device: DeviceRecord, lastScan: ScanRecord, foundInLast: Bool, lastScanIsFirst: Bool
    ) -> Presence {
        if foundInLast { return device.firstScanId == lastScan.id && !lastScanIsFirst ? .new : .found }
        if lastScan.status == .running { return .pending }
        return lastScan.status.isPartial ? .unchecked : .notDetected
    }

    /// Текущие IP по возрастанию; показываемый `currentIp` всегда первый.
    public static func currentIps(of device: DeviceRecord, observed: [IPv4Address]) -> [IPv4Address] {
        [device.currentIp] + Set(observed).subtracting([device.currentIp]).sorted()
    }
}
