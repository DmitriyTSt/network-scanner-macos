import ScannerCore
import ScannerData
import SwiftUI

/// Известные устройства сети и «этот Mac». Не найденные в последнем скане — блёклые и в конце.
struct DeviceListView: View {
    @Environment(AppModel.self) private var model

    /// `nil`, пока первый скан сети не начался.
    let snapshot: NetworkSnapshot?
    /// `nil`, если Mac не в этой сети.
    let current: NetworkInterface?

    private enum Row: Identifiable {
        case thisMac(NetworkInterface)
        case device(DeviceItem)

        var id: String {
            switch self {
            case .thisMac: "self"
            case let .device(item): "d:\(item.id)"
            }
        }
    }

    /// Устройства уже стоят по порядку, нужно лишь найти место для Mac среди найденных.
    private var rows: [Row] {
        let items = snapshot?.items ?? []
        var rows = items.map(Row.device)
        if let current {
            let index = items.firstIndex { !$0.isActive || $0.device.currentIp > current.address } ?? items.endIndex
            rows.insert(.thisMac(current), at: index)
        }
        return rows
    }

    var body: some View {
        @Bindable var model = model

        List(selection: $model.selectedDeviceID) {
            // Первой строкой списка, а не над ним: вставка над списком сбивает его отступ под панелью окна.
            if let snapshot, model.showsFullScanOffer(for: snapshot) {
                FullScanOffer { model.dismissedFullScanOfferID = snapshot.lastScan?.id }
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
            }
            ForEach(rows) { row in
                switch row {
                case let .thisMac(interface):
                    DeviceRow(
                        symbol: "laptopcomputer",
                        address: interface.address,
                        mac: interface.mac,
                        name: String(localized: "этот Mac"),
                        vendor: model.ownVendor
                    )
                    .listRowBackground(Color.accentColor.opacity(0.15))
                    .selectionDisabled()
                case let .device(item):
                    DeviceRow(
                        symbol: item.symbolName,
                        address: item.device.currentIp,
                        extraIps: item.extraIps,
                        isNew: item.presence == .new,
                        mac: item.device.mac,
                        name: item.shownName,
                        vendor: item.vendor,
                        isDimmed: !item.isActive
                    )
                    .tag(item.id)
                    .contextMenu { menu(for: item) }
                }
            }
            if let snapshot {
                VStack(alignment: .leading, spacing: 4) {
                    if let scan = snapshot.lastScan { Text(verbatim: scan.hint) }
                    if current == nil {
                        Text("Чтобы просканировать сеть снова, подключите Mac к сети «\(snapshot.network.title)».")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .listRowSeparator(.hidden)
                .selectionDisabled()
                .padding(.vertical, 4)
            }
        }
        .listStyle(.inset)
    }

    @ViewBuilder private func menu(for item: DeviceItem) -> some View {
        Button("Скопировать IP") { copy(item.device.currentIp.description) }
        if let mac = item.device.mac {
            Button("Скопировать MAC") { copy(mac.description) }
        }
        Divider()
        Button("Изменить…") { model.editedDevice = item }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
