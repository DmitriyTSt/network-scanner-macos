import ScannerCore
import SwiftUI

/// Строка списка в две линии: слева IP и MAC, справа имя и производитель.
struct DeviceRow: View {
    let symbol: String
    let address: IPv4Address
    var extraIps = 0
    var isNew = false
    let mac: MacAddress?
    var name: String?
    var vendor: String?
    /// Не найдено в последнем скане.
    var isDimmed = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: address.description)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                    if extraIps > 0 {
                        Text(verbatim: "+\(extraIps)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Сколько ещё адресов у этого устройства")
                    }
                    if isNew {
                        Text(verbatim: "new")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.tint, in: .capsule)
                            .help("Впервые найдено в последнем скане")
                    }
                }
                Text(verbatim: macText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .fixedSize()
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                // Пустая строка держит высоту: соседние строки не сдвигаются.
                Text(verbatim: name ?? " ")
                Text(verbatim: vendor ?? " ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
        .padding(.vertical, 2)
        .opacity(isDimmed ? 0.45 : 1)
        .accessibilityElement(children: .combine)
    }

    private var macText: String {
        guard let mac else { return String(localized: "MAC неизвестен") }
        return mac.isRandom ? "\(mac) (r)" : mac.description
    }
}
