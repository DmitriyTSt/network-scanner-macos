import ScannerCore
import Testing

struct PingStateTests {
    private func state(_ events: [PingEvent]) -> PingState {
        var state = PingState(deviceId: 1, address: IPv4Address("192.168.1.5")!)
        events.forEach { state.apply($0) }
        return state
    }

    private let samples: [PingEvent] = [.sample(.init(number: 1, rtt: 4.2)), .sample(.init(number: 2, rtt: nil))]

    @Test func summaryOnlyAfterDone() {
        #expect(state(samples).isRunning && state(samples).summary == nil)
        #expect(state(samples + [.finished(.done)]).summary == PingSummary(sent: 2, received: 1))
        #expect(state(samples + [.finished(.cancelled)]).summary == nil)
        #expect(state([.finished(.failed(.networkLost))]).summary == nil)
    }

    @Test func eventsAfterFinishAreIgnored() {
        let finished = state([.finished(.cancelled)] + samples + [.finished(.done)])
        #expect(finished.samples.isEmpty && finished.status == .finished(.cancelled))
    }

    /// Как в `test_netcore` прошивки: округление до ближайшего целого.
    @Test(arguments: [(4, 4, 0), (4, 3, 25), (4, 0, 100), (3, 2, 33), (3, 1, 67), (20, 1, 95), (0, 0, 0)])
    func lossIsRounded(sent: Int, received: Int, percent: Int) {
        #expect(PingSummary(sent: sent, received: received).lossPercent == percent)
    }

    @Test func unknownTypeIsNotSet() {
        var device = DeviceRecord(
            networkId: 1, currentIp: IPv4Address("192.168.1.5")!, mac: nil, userType: "SMART_HOME",
            firstSeenAt: 0, lastSeenAt: 0, firstScanId: 1
        )
        #expect(device.deviceType == .smartHome)
        device.userType = "TOASTER"
        #expect(device.deviceType == nil)
    }
}
