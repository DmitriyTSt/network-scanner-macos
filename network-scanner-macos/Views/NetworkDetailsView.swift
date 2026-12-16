import ScannerCore
import SwiftUI

/// Сведения о сети по кнопке «i».
struct NetworkDetailsView: View {
    let interface: NetworkInterface

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private static let locationSettings = URL(
        string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_LocationServices"
    )!

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: interface.networkTitle(in: model.network(model.currentNetworkID))).font(.headline)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                row("Интерфейс", interface.titleWithName)
                row("IP", interface.address.description)
                row("Маска", interface.mask.description)
                row("Шлюз", interface.gateway?.description ?? "—")
                row("DNS", interface.dns.isEmpty ? ["—"] : interface.dns)
                if let mac = interface.mac { row("MAC", mac.description) }
                if let rssi = interface.rssi { row("Сигнал", "\(rssi) dBm") }
            }

            if model.needsLocation(for: interface) {
                Divider()
                locationOffer
            }
        }
        .padding(16)
        .frame(minWidth: 260, alignment: .leading)
        .task {
            // Пока сведения открыты, сигнал обновляется.
            while !Task.isCancelled {
                model.refreshNetwork()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        row(title, [value])
    }

    /// Каждое значение — отдельный текст: многострочный выделяемый текст в popover
    /// может обрезаться до первой строки.
    private func row(_ title: LocalizedStringKey, _ values: [String]) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(values.indices, id: \.self) { index in
                    Text(verbatim: values[index])
                        .textSelection(.enabled)
                        .fixedSize()
                }
            }
        }
    }

    @ViewBuilder private var locationOffer: some View {
        if model.location.canRequest {
            Button("Показать название сети…") {
                dismiss()
                model.showsLocationOffer = true
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Чтобы видеть название сети, разрешите приложению доступ к геолокации в Системных настройках.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: 260, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Открыть настройки") { openURL(Self.locationSettings) }
            }
        }
    }
}
