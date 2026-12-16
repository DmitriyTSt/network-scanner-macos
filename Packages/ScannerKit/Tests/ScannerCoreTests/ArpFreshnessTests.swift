import ScannerCore
import Testing

/// Время — секунды Unix, скан начинается в 10 000.
struct ArpFreshnessTests {
    private let address = IPv4Address("192.168.1.20")!
    private let mac = MacAddress(bytes: [0x00, 0x11, 0x22, 0x33, 0x44, 0x55])!
    private let otherMac = MacAddress(bytes: [0x00, 0x11, 0x22, 0x33, 0x44, 0x66])!

    private func entry(_ confirmedAt: Int?, mac: MacAddress?) -> ArpEntry {
        ArpEntry(address: address, mac: mac, confirmedAt: confirmedAt)
    }

    private func verdict(_ current: ArpEntry, before: ArpEntry? = nil, now: Int = 10_001) -> ArpFreshness.Verdict {
        ArpFreshness(snapshot: before.map { [$0] } ?? [], scanStart: 10_000, reachableTime: 120).verdict(for: current, now: now)
    }

    @Test func newEntryIsConfirmed() {
        #expect(verdict(entry(10_001, mac: mac)) == .confirmed)
        // Незавершённая запись до скана — то же, что её отсутствие.
        #expect(verdict(entry(10_001, mac: mac), before: entry(-200_000, mac: nil)) == .confirmed)
    }

    @Test func refreshedEntryIsConfirmed() {
        #expect(verdict(entry(10_000, mac: mac), before: entry(9_870, mac: mac)) == .confirmed)
        #expect(verdict(entry(10_000, mac: otherMac), before: entry(9_999, mac: mac)) == .confirmed)
    }

    /// Срок записи сам сдвигается на секунду: это не подтверждение.
    @Test func jitterIsNotConfirmation() {
        #expect(verdict(entry(10_000, mac: mac), before: entry(9_999, mac: mac)) == .recent)
        #expect(verdict(entry(9_931, mac: mac), before: entry(9_930, mac: mac)) == .recent)
    }

    @Test func recentWindowIsOneAndHalfReachableTimes() {
        #expect(verdict(entry(9_821, mac: mac), before: entry(9_821, mac: mac)) == .recent)
        #expect(verdict(entry(9_818, mac: mac), before: entry(9_818, mac: mac)) == .stale)
    }

    /// Не ответившему узлу система ставит срок «сейчас», то есть подтверждение 1200 с назад.
    @Test func expiredEntryIsStale() {
        #expect(verdict(entry(8_801, mac: mac), before: entry(8_000, mac: mac)) == .stale)
    }

    @Test func incompleteAndPermanentEntriesAreStale() {
        #expect(verdict(entry(10_001, mac: nil)) == .stale)
        #expect(verdict(entry(nil, mac: mac)) == .stale)
    }
}
