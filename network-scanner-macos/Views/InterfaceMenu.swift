import ScannerCore
import SwiftUI

/// Выбор интерфейса для сканирования.
struct InterfaceMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            if let scan = model.scan, scan.isRunning {
                Text("Идёт другая операция: сканирование сети «\(scan.interface.networkTitle(in: model.network(model.scanNetworkID)))»")
                Button("Остановить") { model.cancelOperation() }
                Divider()
            }
            Toggle(isOn: selected(.automatic)) {
                Text(verbatim: automaticTitle)
            }
            .disabled(model.isBusy)
            Divider()
            ForEach(model.interfaces ?? []) { interface in
                Toggle(isOn: selected(.manual(name: interface.name, title: interface.title))) {
                    Text(verbatim: interface.titleWithName)
                    Text(verbatim: subtitle(of: interface))
                }
                .disabled(!interface.supportsARP || model.isBusy)
            }
            // Отключённый интерфейс остаётся в списке: видно, что выбрано сейчас.
            if case let .disconnected(name, title) = model.resolution {
                Toggle(isOn: .constant(true)) {
                    Text(verbatim: "\(title) · \(name)")
                    Text("Отключён")
                }
                .disabled(true)
            }
        } label: {
            Text(verbatim: currentTitle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .help("Какой сетевой интерфейс сканировать")
        .accessibilityLabel("Сетевой интерфейс")
    }

    private func selected(_ selection: InterfaceSelection) -> Binding<Bool> {
        Binding(
            get: { isSelected(selection) },
            set: { _ in model.selection = selection }
        )
    }

    /// Интерфейсы сравниваются по системному имени: название могло измениться.
    private func isSelected(_ selection: InterfaceSelection) -> Bool {
        switch (model.selection, selection) {
        case (.automatic, .automatic): true
        case let (.manual(current, _), .manual(name, _)): current == name
        default: false
        }
    }

    private var automaticTitle: String {
        guard let interface = model.automaticInterface else { return String(localized: "Автоматически") }
        return String(localized: "Автоматически (\(interface.titleWithName))")
    }

    private var currentTitle: String {
        switch model.selection {
        case .automatic: automaticTitle
        case let .manual(name, title): model.currentInterface?.titleWithName ?? "\(title) · \(name)"
        }
    }

    private func subtitle(of interface: NetworkInterface) -> String {
        guard interface.supportsARP else {
            return String(localized: "В VPN нет ARP, устройства сети не видны")
        }
        return [interface.ssid, interface.address.description, interface.subnetText]
            .compactMap(\.self)
            .joined(separator: " · ")
    }
}
