import ScannerCore
import ScannerData
import SwiftUI

/// Правая панель: карточка выбранного устройства. Порядок блоков и условия показа — из `ui/DeviceScreen.kt`.
struct DeviceCardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let item = model.selectedItem, let snapshot = model.shownSnapshot {
                if model.portsDeviceID == item.id {
                    PortsView(item: item, network: snapshot.network, details: model.selectedDetails)
                        .id(item.id)
                } else {
                    DeviceCard(item: item, snapshot: snapshot, details: model.selectedDetails)
                        .id(item.id)
                }
            } else {
                ContentUnavailableView("Устройство не выбрано", systemImage: "desktopcomputer")
            }
        }
        .task(id: model.selectedDeviceID) { await model.observeSelectedDevice() }
    }
}

private struct DeviceCard: View {
    let item: DeviceItem
    let snapshot: NetworkSnapshot
    /// `nil` первые доли секунды, пока сведения читаются.
    let details: DeviceDetails?

    @Environment(AppModel.self) private var model
    @State private var merging: DeviceItem?
    @State private var picksMerge = false

    var body: some View {
        Form {
            if let other = snapshot.mergeSuggestion(for: item) { suggestion(other) }
            main
            RecognitionSection(item: item)
            DeviceNamesSections(item: item)
            PingSection(item: item, network: snapshot.network)
            PortsSection(item: item, details: details)
            if let details {
                // Одновременные IP уже есть в основном блоке. История нужна, когда в ней есть что-то ещё.
                if details.ipHistory.count > item.ips.count { ipHistory(details.ipHistory) }
                if !details.oldMacs.isEmpty { oldMacs(details.oldMacs) }
            }
            if item.hasRandomMac {
                Section {
                    Button("Объединить с…") { picksMerge = true }
                        .disabled(details == nil)
                }
            }
        }
        .formStyle(.grouped)
        .mergeConfirmation(of: item, with: $merging)
        .sheet(isPresented: $picksMerge) {
            MergePickerView(
                item: item,
                candidates: snapshot.mergeCandidates(for: item, seenTogether: details?.seenTogether ?? [])
            )
        }
    }

    private func suggestion(_ other: DeviceItem) -> some View {
        Section {
            Text("Возможно, это «\(other.title)»: у него был тот же IP \(other.device.currentIp.description) и тоже случайный MAC.")
            Button("Объединить…") { merging = other }
        }
    }

    private var main: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: item.symbolName)
                    .font(.title)
                    .foregroundStyle(.secondary)
                    .frame(width: 34)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.title)
                        .font(.headline)
                        .textSelection(.enabled)
                    HStack(spacing: 6) {
                        Text(verbatim: item.typeTitle).foregroundStyle(.secondary)
                        if item.presence == .new { NewBadge() }
                    }
                }
                Spacer(minLength: 4)
                Button("Изменить…", systemImage: "pencil") { model.editedDevice = item }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Изменить имя, тип и заметку")
            }
            row("IP", item.ips.map(\.description).joined(separator: "\n"))
            row("MAC", item.macText)
            row("Производитель", item.vendorText)
            if let note = item.device.note, !note.isEmpty { row("Заметка", note) }
            if let presence = item.presence { row("Статус", presence.text) }
            if let rtt = details?.rtt { row("Время отклика", rtt.millisecondsText) }
            row("Впервые", HistoryTime.text(item.device.firstSeenAt))
            row("Последний раз", HistoryTime.text(item.device.lastSeenAt))
        } footer: {
            if item.hasRandomMac {
                Text("Устройство использует случайный (приватный) MAC, поэтому производитель не определяется. Если устройство сменит MAC, оно появится в списке как новое; тогда записи можно объединить вручную.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func ipHistory(_ periods: [IpHistoryRecord]) -> some View {
        Section("История IP") {
            ForEach(periods) { period in
                row(
                    Text(verbatim: period.ip.description).monospacedDigit(),
                    "\(HistoryTime.text(period.firstSeenAt)) … \(HistoryTime.text(period.lastSeenAt))"
                )
            }
        }
    }

    private func oldMacs(_ macs: [MacAddress]) -> some View {
        Section("Прежние MAC") {
            ForEach(macs, id: \.self) { Text(verbatim: $0.description).monospacedDigit().textSelection(.enabled) }
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        row(Text(title), value)
    }

    private func row(_ title: Text, _ value: String) -> some View {
        LabeledContent {
            Text(verbatim: value)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        } label: {
            title
        }
    }
}
