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

    // MARK: - Объединение

    /// Объединение двух записей одного физического устройства (смена случайного MAC).
    /// Остаётся более старая, то есть раньше впервые увиденная. Её пользовательские поля важнее,
    /// пустые дополняются из второй. Текущие IP и MAC берутся у записи, увиденной позже.
    public static func merge(_ a: DeviceRecord, _ b: DeviceRecord) -> (keep: DeviceRecord, gone: DeviceRecord) {
        precondition(a.networkId == b.networkId, "Устройства разных сетей")
        let (older, gone) = (a.firstSeenAt, a.id) <= (b.firstSeenAt, b.id) ? (a, b) : (b, a)
        let latest = gone.lastSeenAt > older.lastSeenAt ? gone : older
        var keep = older
        keep.currentIp = latest.currentIp
        keep.mac = latest.mac ?? older.mac ?? gone.mac
        keep.userName = nonBlank(older.userName) ?? nonBlank(gone.userName)
        keep.userType = older.userType ?? gone.userType
        keep.note = nonBlank(older.note) ?? nonBlank(gone.note)
        keep.firstSeenAt = min(older.firstSeenAt, gone.firstSeenAt)
        keep.lastSeenAt = max(older.lastSeenAt, gone.lastSeenAt)
        return (keep, gone)
    }

    /// Подсказка «возможно, это то же устройство»: у `device` случайный MAC и оно впервые появилось
    /// в последнем скане, а другое устройство со случайным MAC и тем же IP в этом скане не найдено.
    /// Только подсказка: объединяет пользователь.
    public static func mergeSuggestion(
        for device: DeviceRecord, among devices: [DeviceRecord], lastScanId: Int64, foundInLast: Set<Int64>
    ) -> DeviceRecord? {
        guard device.mac?.isRandom == true, device.firstScanId == lastScanId, foundInLast.contains(device.id) else {
            return nil
        }
        return devices
            .filter {
                $0.id != device.id && !foundInLast.contains($0.id) && $0.currentIp == device.currentIp
                    && $0.mac?.isRandom == true
            }
            .max { $0.lastSeenAt < $1.lastSeenAt }
    }

    /// С кем можно объединить: устройства сети, ни разу не встречавшиеся в одном скане с `device`.
    public static func mergeCandidates(
        for device: DeviceRecord, among devices: [DeviceRecord], seenTogether: Set<Int64>
    ) -> [DeviceRecord] {
        devices.filter { $0.id != device.id && !seenTogether.contains($0.id) }
    }

    /// Подряд идущие периоды с одним IP склеиваются: после объединения записей они дублируются.
    /// Новые сверху. A → B → A остаётся тремя строками.
    public static func collapseIpHistory(_ periods: [IpHistoryRecord]) -> [IpHistoryRecord] {
        var result: [IpHistoryRecord] = []
        for period in periods.sorted(by: { ($0.firstSeenAt, $0.id) < ($1.firstSeenAt, $1.id) }) {
            if let last = result.last, last.ip == period.ip {
                result[result.count - 1].lastSeenAt = max(last.lastSeenAt, period.lastSeenAt)
            } else {
                result.append(period)
            }
        }
        return result.reversed()
    }

    private static func nonBlank(_ text: String?) -> String? {
        text.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    }
}
