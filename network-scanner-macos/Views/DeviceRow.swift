import ScannerCore
import SwiftUI

/// Строка списка в две линии: слева IP и MAC, справа имя и время отклика.
struct DeviceRow: View {
    let symbol: String
    let address: IPv4Address
    let mac: MacAddress?
    var name: String?
    var rtt: Double?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: address.description)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                Text(verbatim: macText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                // Пустая строка держит высоту: при появлении RTT соседние строки не сдвигаются.
                Text(verbatim: name ?? " ")
                Text(verbatim: rttText ?? " ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .lineLimit(1)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var macText: String {
        guard let mac else { return String(localized: "MAC неизвестен") }
        return mac.isRandom ? "\(mac) (r)" : mac.description
    }

    private var rttText: String? {
        rtt.map { String(localized: "\($0.formatted(.number.precision(.fractionLength(1)))) мс") }
    }
}
