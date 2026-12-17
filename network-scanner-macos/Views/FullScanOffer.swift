import ScannerCore
import SwiftUI

/// Предложение дополнить быстрый скан полным: что даст и сколько займёт. Перенос `FullScanOffer` из `ui/NetworkScreen.kt`.
struct FullScanOffer: View {
    let dismiss: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.title2)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Полный скан · ~20 с")
                    .font(.headline)
                // UPnP и WS-Discovery добавятся на этапе 6, тогда текст расширится.
                Text("Найдёт больше имён и сервисов (mDNS, NetBIOS) и повторно опросит спящие устройства. Порты не сканируются.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Запустить") { model.requestScan(.full) }
                    .padding(.top, 4)
            }
            Spacer(minLength: 0)
            Button("Скрыть", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Скрыть до следующего скана")
        }
        .padding(12)
        .background(.tint.opacity(0.08), in: .rect(cornerRadius: 10))
        .padding(.vertical, 4)
    }
}
