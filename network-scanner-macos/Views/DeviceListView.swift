import ScannerCore
import SwiftUI

/// Список найденных устройств и «этот Mac».
struct DeviceListView: View {
    let scan: ScanState
    /// `nil`, если Mac уже не в этой сети.
    let current: NetworkInterface?

    private enum Row: Identifiable {
        case thisMac(NetworkInterface)
        case device(ScanState.Device)

        var address: IPv4Address {
            switch self {
            case let .thisMac(interface): interface.address
            case let .device(device): device.address
            }
        }

        var id: String {
            switch self {
            case .thisMac: "self"
            case let .device(device): device.address.description
            }
        }
    }

    private var rows: [Row] {
        ((current.map { [Row.thisMac($0)] } ?? []) + scan.devices.map(Row.device)).sorted { $0.address < $1.address }
    }

    var body: some View {
        List {
            ForEach(rows) { row in
                switch row {
                case let .thisMac(interface):
                    DeviceRow(
                        symbol: "laptopcomputer",
                        address: interface.address,
                        mac: interface.mac,
                        name: String(localized: "этот Mac")
                    )
                    .listRowBackground(Color.accentColor.opacity(0.15))
                case let .device(device):
                    DeviceRow(symbol: "questionmark.circle", address: device.address, mac: device.mac, rtt: device.rtt)
                }
            }
            if !scan.isRunning {
                Text(verbatim: scan.hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
                    .padding(.vertical, 4)
            }
        }
        .listStyle(.inset)
    }
}
