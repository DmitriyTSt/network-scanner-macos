import ScannerCore
import SwiftUI

/// Левая колонка: выбор интерфейса и текущая сеть.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var showsDetails = false

    var body: some View {
        List {
            Section("Сейчас") {
                switch model.resolution {
                case let .ready(interface):
                    networkRow(interface)
                case .disconnected:
                    Text("Интерфейс отключён").foregroundStyle(.secondary)
                case .noNetwork:
                    Text("Нет сети").foregroundStyle(.secondary)
                case nil:
                    EmptyView()
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            InterfaceMenu()
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
    }

    private func networkRow(_ interface: NetworkInterface) -> some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: interface.networkTitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: interface.networkSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: interface.symbolName)
            }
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
}
