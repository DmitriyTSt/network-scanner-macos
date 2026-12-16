import ScannerCore
import ScannerData
import SwiftUI

/// Левая колонка: выбор интерфейса, текущая сеть и история.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var showsDetails = false
    @State private var renaming: NetworkRecord?
    @State private var newName = ""
    @State private var deleting: NetworkRecord?

    var body: some View {
        List(selection: selection) {
            Section("Сейчас") {
                currentRow
                    .tag(AppModel.SidebarItem.current)
                    .contextMenu { menu(for: model.network(model.currentNetworkID)) }
            }
            if !model.otherNetworks.isEmpty {
                Section("История") {
                    ForEach(model.otherNetworks) { summary in
                        historyRow(summary)
                            .tag(AppModel.SidebarItem.network(summary.id))
                            .contextMenu { menu(for: summary.network) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            InterfaceMenu()
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        .alert("Переименовать сеть", isPresented: isPresented($renaming), presenting: renaming) { network in
            TextField(network.automaticTitle, text: $newName)
            Button("Сохранить") { model.rename(network, to: newName) }
            Button("Отмена", role: .cancel) {}
        } message: { network in
            Text("Если оставить поле пустым, сеть будет называться «\(network.automaticTitle)».")
        }
        .alert(
            Text("Удалить сеть «\(deleting?.title ?? "")»?"),
            isPresented: isPresented($deleting),
            presenting: deleting
        ) { network in
            Button("Удалить", role: .destructive) { model.delete(network) }
            Button("Отмена", role: .cancel) {}
        } message: { network in
            Text("Будет удалена вся история устройств сети «\(network.title)». Отменить это нельзя.")
        }
    }

    /// Щелчок мимо строк выбор не снимает.
    private var selection: Binding<AppModel.SidebarItem?> {
        Binding(get: { model.sidebarItem }, set: { if let item = $0 { model.select(item) } })
    }

    private func isPresented(_ network: Binding<NetworkRecord?>) -> Binding<Bool> {
        Binding(get: { network.wrappedValue != nil }, set: { if !$0 { network.wrappedValue = nil } })
    }

    @ViewBuilder private func menu(for network: NetworkRecord?) -> some View {
        if let network {
            Button("Переименовать…") {
                newName = network.userName ?? ""
                renaming = network
            }
            Button("Удалить сеть и историю…", role: .destructive) { deleting = network }
                .disabled(!model.canDelete(network))
        }
    }

    @ViewBuilder private var currentRow: some View {
        switch model.resolution {
        case let .ready(interface):
            networkRow(interface, network: model.network(model.currentNetworkID))
        case .disconnected:
            Text("Интерфейс отключён").foregroundStyle(.secondary)
        case .noNetwork:
            Text("Нет сети").foregroundStyle(.secondary)
        case nil:
            Text(verbatim: " ")
        }
    }

    private func networkRow(_ interface: NetworkInterface, network: NetworkRecord?) -> some View {
        HStack {
            label(
                interface.networkTitle(in: network), symbol: interface.symbolName,
                details: [interface.networkSubtitle(in: network)]
            )
            Spacer(minLength: 4)
            Button("Сведения о сети", systemImage: "info.circle") {
                showsDetails = true
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Сведения о сети")
            .popover(isPresented: $showsDetails, arrowEdge: .trailing) {
                NetworkDetailsView(interface: interface)
            }
        }
    }

    private func historyRow(_ summary: NetworkSummary) -> some View {
        label(
            summary.network.title, symbol: summary.network.symbolName,
            details: [summary.countText, summary.timeText]
        )
    }

    private func label(_ title: String, symbol: String, details: [String]) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .truncationMode(.middle)
                ForEach(details, id: \.self) { text in
                    Text(verbatim: text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
        } icon: {
            Image(systemName: symbol)
        }
    }
}
