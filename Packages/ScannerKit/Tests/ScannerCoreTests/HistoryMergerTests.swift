import ScannerCore
import Testing

/// Перенос `HistoryMergerTest.kt`.
struct HistoryMergerTests {
    private let mac = MacAddress("aa:bb:cc:00:00:01")!

    private func ip(_ text: String) -> IPv4Address { IPv4Address(text)! }

    private func device(_ id: Int64, ip text: String = "192.168.1.10", firstScan: Int64 = 1) -> DeviceRecord {
        DeviceRecord(
            id: id, networkId: 1, currentIp: ip(text), mac: mac, userName: "Ноутбук", userType: "LAPTOP", note: "мой",
            firstSeenAt: 100, lastSeenAt: 100, firstScanId: firstScan
        )
    }

    private func scan(_ id: Int64, _ status: ScanRecord.Status) -> ScanRecord {
        ScanRecord(id: id, networkId: 1, requestId: "r\(id)", startedAt: id, status: status)
    }

    private func presence(_ device: DeviceRecord, _ scan: ScanRecord, found: Bool, first: Bool = false) -> HistoryMerger.Presence {
        HistoryMerger.presence(of: device, lastScan: scan, foundInLast: found, lastScanIsFirst: first)
    }

    @Test func seenUpdatesIpAndKeepsUserFields() {
        let updated = HistoryMerger.seen(device(1), mac: mac, ip: ip("192.168.1.20"), now: 500)
        var expected = device(1, ip: "192.168.1.20")
        expected.lastSeenAt = 500
        #expect(updated == expected)
    }

    @Test func seenWithoutMacKeepsKnownMac() {
        #expect(HistoryMerger.seen(device(1), mac: nil, ip: ip("192.168.1.10"), now: 200).mac == mac)
    }

    @Test func presenceRelativeToLastScan() {
        let done = scan(2, .done)
        #expect(presence(device(1), done, found: true) == .found)
        #expect(presence(device(2, firstScan: 2), done, found: true) == .new)
        #expect(presence(device(1), done, found: false) == .notDetected)
    }

    @Test func firstScanMarksNobodyAsNew() {
        #expect(presence(device(1), scan(1, .done), found: true, first: true) == .found)
    }

    @Test func partialScanDoesNotProveAbsence() {
        #expect(presence(device(1), scan(2, .cancelled), found: false) == .unchecked)
        #expect(presence(device(1), scan(2, .failed), found: false) == .unchecked)
        #expect(presence(device(1), scan(2, .running), found: false) == .pending)
    }

    @Test func newDeviceInPartialScanIsStillNew() {
        #expect(presence(device(3, firstScan: 2), scan(2, .cancelled), found: true) == .new)
    }

    @Test func orphanIsAdoptedOrAbsorbedOnlyWhenSeenInThisScan() {
        #expect(HistoryMerger.orphanAction(byMacId: nil, orphanId: 5, orphanSeenInScan: true) == .adopt)
        #expect(HistoryMerger.orphanAction(byMacId: 3, orphanId: 5, orphanSeenInScan: true) == .absorb)
        #expect(HistoryMerger.orphanAction(byMacId: 3, orphanId: 5, orphanSeenInScan: false) == .none)
        #expect(HistoryMerger.orphanAction(byMacId: 5, orphanId: 5, orphanSeenInScan: true) == .none)
        #expect(HistoryMerger.orphanAction(byMacId: nil, orphanId: nil, orphanSeenInScan: false) == .none)
    }

    @Test func simultaneousIpsExtendTheirPeriods() {
        let (wire, wifi) = (ip("192.168.0.6"), ip("192.168.0.155"))
        #expect(HistoryMerger.extendsIpPeriod(wifi, inScan: [wire], inReference: [wire, wifi]))
        #expect(HistoryMerger.extendsIpPeriod(wire, inScan: [], inReference: [wire, wifi]))
        // Повторное наблюдение того же IP в этом же скане (ICMP после ARP).
        #expect(HistoryMerger.extendsIpPeriod(wire, inScan: [wire], inReference: []))
    }

    @Test func realIpChangeOpensNewPeriod() {
        #expect(!HistoryMerger.extendsIpPeriod(ip("192.168.0.20"), inScan: [], inReference: [ip("192.168.0.10")]))
        #expect(!HistoryMerger.extendsIpPeriod(ip("192.168.0.10"), inScan: [], inReference: [ip("192.168.0.20")]))
    }

    @Test func currentIpsStartWithShownIpAndAreSorted() {
        let item = device(1, ip: "192.168.0.6")
        let observed = ["192.168.0.155", "192.168.0.6", "192.168.0.20", "192.168.0.155"].map(ip)
        #expect(HistoryMerger.currentIps(of: item, observed: observed) == ["192.168.0.6", "192.168.0.20", "192.168.0.155"].map(ip))
        #expect(HistoryMerger.currentIps(of: item, observed: []) == [ip("192.168.0.6")])
    }

    // MARK: - Объединение

    private func record(
        _ id: Int64, _ mac: String?, ip text: String, firstScan: Int64 = 1, firstSeen: Int64 = 100, lastSeen: Int64? = nil,
        name: String? = nil, type: String? = nil, note: String? = nil
    ) -> DeviceRecord {
        DeviceRecord(
            id: id, networkId: 1, currentIp: ip(text), mac: mac.flatMap { MacAddress($0) }, userName: name, userType: type,
            note: note, firstSeenAt: firstSeen, lastSeenAt: lastSeen ?? firstSeen, firstScanId: firstScan
        )
    }

    @Test func mergeKeepsOlderRecordAndFillsBlanks() {
        let older = record(
            1, "da:11:00:00:00:01", ip: "192.168.1.77", firstSeen: 100, lastSeen: 300, name: "Телефон", type: "PHONE", note: "  "
        )
        let newer = record(
            2, "6e:42:00:00:00:02", ip: "192.168.1.78", firstScan: 5, firstSeen: 900, name: "другое", type: "TV", note: "заметка"
        )
        for (keep, gone) in [HistoryMerger.merge(newer, older), HistoryMerger.merge(older, newer)] {
            #expect(keep.id == 1 && gone.id == 2)
            #expect(keep.userName == "Телефон" && keep.userType == "PHONE" && keep.note == "заметка")
            #expect(keep.firstSeenAt == 100 && keep.lastSeenAt == 900 && keep.firstScanId == 1)
            // Текущие IP и MAC — у записи, увиденной позже.
            #expect(keep.currentIp == ip("192.168.1.78") && keep.mac == newer.mac)
        }
    }

    @Test func mergeKeepsKnownMac() {
        let older = record(1, "da:11:00:00:00:01", ip: "192.168.1.77")
        let newer = record(2, nil, ip: "192.168.1.78", firstSeen: 900)
        #expect(HistoryMerger.merge(older, newer).keep.mac == older.mac)
    }

    @Test func suggestionBySameIpForRandomMacs() {
        let lost = record(1, "da:11:00:00:00:01", ip: "192.168.1.77", lastSeen: 300)
        let appeared = record(2, "6e:42:00:00:00:02", ip: "192.168.1.77", firstScan: 5, firstSeen: 900)
        var other = record(3, "60:01:94:00:00:03", ip: "192.168.1.77")
        let all = [lost, appeared, other]
        func suggestion(_ device: DeviceRecord, scan: Int64, found: Set<Int64>) -> DeviceRecord? {
            HistoryMerger.mergeSuggestion(for: device, among: all, lastScanId: scan, foundInLast: found)
        }
        #expect(suggestion(appeared, scan: 5, found: [2]) == lost)
        // Старое устройство тоже найдено в этом скане — это не оно.
        #expect(suggestion(appeared, scan: 5, found: [1, 2]) == nil)
        // Не новое — подсказки нет.
        #expect(suggestion(appeared, scan: 6, found: [2]) == nil)
        // Обычный MAC — подсказки нет.
        other.firstScanId = 5
        #expect(suggestion(other, scan: 5, found: [3]) == nil)
    }

    @Test func mergeCandidatesExcludeDevicesSeenTogether() {
        let devices = (1...3).map { record(Int64($0), nil, ip: "192.168.1.\($0)") }
        #expect(HistoryMerger.mergeCandidates(for: devices[0], among: devices, seenTogether: [1, 3]) == [devices[1]])
    }

    @Test func adjacentIpPeriodsCollapse() {
        func period(_ id: Int64, _ last: Int, _ from: Int64, _ to: Int64) -> IpHistoryRecord {
            IpHistoryRecord(id: id, deviceId: 1, ip: ip("192.168.1.\(last)"), firstSeenAt: from, lastSeenAt: to)
        }
        // После объединения периоды одного IP идут подряд и могут пересекаться.
        let merged = HistoryMerger.collapseIpHistory([period(4, 7, 250, 300), period(1, 7, 100, 400), period(2, 8, 500, 600)])
        #expect(merged == [period(2, 8, 500, 600), period(1, 7, 100, 400)])
        // A → B → A остаётся тремя строками.
        let back = HistoryMerger.collapseIpHistory([period(1, 7, 100, 200), period(2, 8, 300, 400), period(3, 7, 500, 600)])
        #expect(back.map(\.id) == [3, 2, 1])
        #expect(HistoryMerger.collapseIpHistory([]).isEmpty)
    }
}

/// Правила docs/requirements.md §4.
struct NetworkMatcherTests {
    private static let router = MacAddress("00:11:22:00:00:01")!
    private static let otherRouter = MacAddress("00:11:22:00:00:02")!

    private func network(_ id: Int64, ssid: String? = nil, mac: MacAddress? = nil, subnet: String = "192.168.1.0/24") -> NetworkRecord {
        NetworkRecord(id: id, ssid: ssid, subnet: subnet, gatewayMac: mac)
    }

    private func match(_ networks: [NetworkRecord], ssid: String? = nil, mac: MacAddress? = nil) -> Int64? {
        NetworkMatcher.match(.init(subnet: "192.168.1.0/24", ssid: ssid, gatewayMac: mac), in: networks)?.id
    }

    @Test func sameRouterIsSameNetwork() {
        let home = network(1, ssid: "Home", mac: Self.router)
        // Кабель: SSID нет. Второе имя Wi-Fi того же роутера.
        #expect(match([home], mac: Self.router) == 1)
        #expect(match([home], ssid: "Home-5G", mac: Self.router) == 1)
        // Название узнали позже.
        #expect(match([network(1, mac: Self.router)], ssid: "Home", mac: Self.router) == 1)
    }

    @Test func routerIsCheckedBeforeName() {
        let networks = [network(1, ssid: "Home", mac: Self.otherRouter), network(2, mac: Self.router)]
        #expect(match(networks, ssid: "Home", mac: Self.router) == 2)
    }

    @Test func replacedRouterKeepsHistory() {
        #expect(match([network(1, ssid: "Home", mac: Self.router)], ssid: "Home", mac: Self.otherRouter) == 1)
        #expect(match([network(1, ssid: "Home", mac: Self.router)], ssid: "Home") == 1)
    }

    @Test func unknownNetworkMatchesOnlyUnknown() {
        #expect(match([network(1, ssid: "Home"), network(2, mac: Self.router), network(3)]) == 3)
        #expect(match([network(1, ssid: "Home"), network(2, mac: Self.router)]) == nil)
        #expect(match([network(3)], mac: Self.router) == nil)
        #expect(match([network(3)], ssid: "Home") == nil)
    }

    @Test func subnetAlwaysMatters() {
        #expect(match([network(1, ssid: "Home", mac: Self.router, subnet: "192.168.2.0/24")], ssid: "Home", mac: Self.router) == nil)
    }

    @Test func mostRecentWins() {
        #expect(match([network(7, ssid: "Home"), network(3, ssid: "Home")], ssid: "Home") == 7)
    }
}
