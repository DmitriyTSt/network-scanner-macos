import ScannerCore
import SwiftUI

/// Открытый порт: номер, сервис, сведения HTTP и TLS, значок «открыть» или «копировать». Перенос `PortRow`.
struct PortRow: View {
    let port: DevicePortRecord
    let ip: IPv4Address
    let open: () -> Void

    var body: some View {
        let details = port.details
        let action = PortLinks.action(ip: ip, port: UInt16(clamping: port.port), details: details)
        let isCopy = if case .copy = action { true } else { false }
        let label = ServiceRules.standard.label(port: UInt16(clamping: port.port), guess: port.serviceGuess, details: details)
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: "\(port.port)")
                    .font(.body.monospacedDigit().weight(.medium))
                    .frame(minWidth: 48, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: label ?? String(localized: "Сервис не определён"))
                        .foregroundStyle(label == nil ? .secondary : .primary)
                    ForEach([details.httpLine, details.tlsLine, details.sanLine].compactMap(\.self), id: \.self) {
                        Text(verbatim: $0)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: isCopy ? "doc.on.doc" : "arrow.up.forward.square")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(isCopy ? "Скопировать адрес" : "Открыть")
        .contextMenu {
            Button("Скопировать адрес") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(action.address, forType: .string)
            }
        }
    }
}
