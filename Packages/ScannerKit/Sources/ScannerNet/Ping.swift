import Foundation
import ScannerCore

/// Параметры ping (docs/scanning.md §8). Время — в секундах.
enum PingTiming {
    static let count = 4
    static let interval = 1.0
    static let timeout = 1.0
    static let step = 0.01
}

/// Ping одного узла. Порядок — как в `nodemcu/src/ping.cpp`.
///
/// Опоздавший ответ прошлой операции не засчитается: у каждой операции свой сокет со своим идентификатором.
final class Ping {
    private enum Packet {
        case inFlight(sentAt: TimeInterval)
        case settled(rtt: Double?)
    }

    private let address: IPv4Address
    private let transport: any ScanTransport
    private let emit: (PingEvent) -> Void

    private var packets: [Packet] = []
    private var emitted = 0
    private var startedAt: TimeInterval = 0

    init(address: IPv4Address, transport: any ScanTransport, emit: @escaping (PingEvent) -> Void) {
        self.address = address
        self.transport = transport
        self.emit = emit
    }

    func run() async throws {
        try await transport.checkAccess()
        startedAt = transport.now
        var nextLinkCheck = startedAt + ScanTiming.linkPeriod
        while true {
            try Task.checkCancellation()
            if transport.now >= nextLinkCheck {
                nextLinkCheck = transport.now + ScanTiming.linkPeriod
                try transport.checkLink()
            }
            receive()
            expire()
            sendIfDue()
            report()
            if emitted == PingTiming.count { return }
            await transport.sleep(PingTiming.step)
        }
    }

    private func receive() {
        for reply in transport.receiveEchoes() where reply.address == address {
            let index = Int(reply.sequence) - 1
            // Повторный ответ или ответ после тайм-аута не считается.
            guard packets.indices.contains(index), case let .inFlight(sentAt) = packets[index] else { continue }
            packets[index] = .settled(rtt: max(0, reply.receivedAt - sentAt) * 1000)
        }
    }

    private func expire() {
        for index in packets.indices {
            if case let .inFlight(sentAt) = packets[index], transport.now - sentAt >= PingTiming.timeout {
                packets[index] = .settled(rtt: nil)
            }
        }
    }

    private func sendIfDue() {
        guard packets.count < PingTiming.count else { return }
        let dueAt = startedAt + Double(packets.count) * PingTiming.interval
        let sentAt = transport.now
        guard sentAt >= dueAt else { return }
        switch transport.sendEcho(to: address, sequence: UInt16(packets.count + 1)) {
        case .sent:
            packets.append(.inFlight(sentAt: sentAt))
        case .busy where sentAt - dueAt < PingTiming.timeout:
            break // Очередь отправки заполнена: повтор на следующем шаге.
        case .busy, .rejected:
            packets.append(.settled(rtt: nil))
        }
    }

    /// Строго по номерам, даже если ответы пришли не по порядку.
    private func report() {
        while emitted < packets.count, case let .settled(rtt) = packets[emitted] {
            emitted += 1
            emit(.sample(PingSample(number: emitted, rtt: rtt)))
        }
    }
}
