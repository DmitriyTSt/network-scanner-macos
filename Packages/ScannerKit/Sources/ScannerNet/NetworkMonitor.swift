import Foundation
import ScannerCore
import SystemConfiguration

/// Следит за сетевыми интерфейсами и отдаёт их список при каждом изменении.
///
/// Всё изменяемое состояние доступно только на `queue`.
public final class NetworkMonitor: @unchecked Sendable {
    /// Список в порядке служб системы. Первым приходит текущее состояние.
    public let interfaces: AsyncStream<[NetworkInterface]>

    private let continuation: AsyncStream<[NetworkInterface]>.Continuation
    private let queue = DispatchQueue(label: "ScannerKit.NetworkMonitor")
    private var store: SCDynamicStore?
    private var last: [NetworkInterface]?
    private var pending: DispatchWorkItem?

    /// При подключении сети система меняет ключи серией — список перечитывается один раз после неё.
    private static let settleTime = DispatchTimeInterval.milliseconds(250)

    public init() {
        (interfaces, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in self?.stop() }
        queue.async { self.start() }
    }

    /// Перечитывает сведения: сигнал Wi-Fi и доступ к SSID меняются без уведомлений.
    public func refresh() {
        queue.async { self.publish() }
    }

    private func start() {
        // Хранилище удерживает монитор, пока поток читают; связь разрывает stop().
        var context = SCDynamicStoreContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: { UnsafeRawPointer(Unmanaged<NetworkMonitor>.fromOpaque($0).retain().toOpaque()) },
            release: { Unmanaged<NetworkMonitor>.fromOpaque($0).release() },
            copyDescription: nil
        )
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            Unmanaged<NetworkMonitor>.fromOpaque(info).takeUnretainedValue().schedule()
        }
        store = SCDynamicStoreCreate(nil, "ScannerKit" as CFString, callback, &context)
        if let store {
            let patterns = [
                "State:/Network/Interface/[^/]+/(IPv4|Link|AirPort)",
                "State:/Network/Service/[^/]+/(IPv4|DNS)",
                "Setup:/Network/Global/IPv4",
                "Setup:/Network/Service/[^/]+/Interface",
            ]
            SCDynamicStoreSetNotificationKeys(store, nil, patterns as CFArray)
            SCDynamicStoreSetDispatchQueue(store, queue)
        }
        publish()
    }

    private func stop() {
        queue.async {
            self.pending?.cancel()
            if let store = self.store { SCDynamicStoreSetDispatchQueue(store, nil) }
            self.store = nil
        }
    }

    private func schedule() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.publish() }
        pending = item
        queue.asyncAfter(deadline: .now() + Self.settleTime, execute: item)
    }

    private func publish() {
        let current = InterfaceReader.read(store: store)
        guard current != last else { return }
        last = current
        continuation.yield(current)
    }
}
