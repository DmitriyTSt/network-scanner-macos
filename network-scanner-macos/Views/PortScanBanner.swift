import ScannerCore
import SwiftUI

/// Плашка скана портов, оставленного идти в фоне: ведёт на экран портов устройства, крестик отменяет.
/// Перенос `PortScanBanner` из `ui/PortsUi.kt`.
struct PortScanBanner: View {
    let scan: PortScanState
    let show: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Button(action: show) {
                Text(verbatim: scan.bannerText)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Показать порты устройства")
            Button("Остановить", systemImage: "xmark.circle.fill") { model.stopPortScan() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(scan.cancelRequested)
                .help("Остановить скан портов. Найденные порты сохранятся.")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.tint.opacity(0.1))
    }
}
