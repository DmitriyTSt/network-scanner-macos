import ScannerCore
import ScannerData
import SwiftUI

/// Ping в карточке: запуск, отмена, ответы и итог.
struct PingSection: View {
    let item: DeviceItem
    let network: NetworkRecord

    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    /// Результат относится к тому адресу, который сейчас показан.
    private var ping: PingState? {
        model.ping.flatMap { $0.deviceId == item.id && $0.address == item.device.currentIp ? $0 : nil }
    }

    var body: some View {
        let isRunning = ping?.isRunning == true
        let isReachable = model.shownInterface != nil
        let blocker = isRunning || !isReachable ? nil : model.operation

        Section("Ping") {
            Text("4 пакета, интервал 1 с, тайм-аут 1 с")
                .font(.callout)
                .foregroundStyle(.secondary)
            if !isReachable {
                Text("Ping доступен, когда Mac подключён к сети «\(network.title)».")
            } else if let blocker {
                Text(verbatim: blocker.busyText)
                Button("Отменить текущую") { model.cancelOperation() }
            }
            // Кнопка остаётся на месте, индикатор — справа от неё.
            HStack {
                if isRunning {
                    Button(ping?.cancelRequested == true ? "Отмена…" : "Отмена") { model.cancelOperation() }
                        .disabled(ping?.cancelRequested == true)
                    ProgressView().controlSize(.small)
                } else {
                    Button("Ping") { model.startPing() }
                        .disabled(!isReachable || blocker != nil)
                }
            }
            .frame(minHeight: 22)
            if let ping { result(ping) }
        }
    }

    @ViewBuilder private func result(_ ping: PingState) -> some View {
        if !ping.samples.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(ping.samples) { Text(verbatim: $0.text).monospacedDigit() }
            }
            .textSelection(.enabled)
        }
        if let summary = ping.summary {
            Text(verbatim: summary.text).fontWeight(.medium).textSelection(.enabled)
        }
        switch ping.status {
        case .finished(.cancelled):
            Text("Ping отменён.")
        case let .finished(.failed(failure)):
            Text("Ping прерван: \(failure.text)").foregroundStyle(.red)
            if failure == .localNetworkDenied {
                Button("Открыть настройки") { openURL(SystemSettings.localNetwork) }
            }
        case .running, .finished(.done):
            EmptyView()
        }
    }
}
