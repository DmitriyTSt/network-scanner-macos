import ScannerCore
import SwiftUI

/// Средняя колонка. Список устройств появится на этапе 2, пока здесь состояние сети.
struct NetworkView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(Text(verbatim: model.currentInterface?.networkTitle ?? String(localized: "Сканер сети")))
            .navigationSubtitle(Text(verbatim: model.currentInterface?.networkSubtitle ?? ""))
    }

    @ViewBuilder private var content: some View {
        switch model.resolution {
        case .ready:
            ContentUnavailableView("Сеть ещё не сканировалась", systemImage: "dot.radiowaves.left.and.right")
        case let .disconnected(name, title):
            ContentUnavailableView {
                Label("Интерфейс «\(title)» (\(name)) отключён", systemImage: "cable.connector.slash")
            } description: {
                Text("Подключите его снова или выберите другой.")
            } actions: {
                Button("Выбирать автоматически") { model.selection = .automatic }
            }
        case .noNetwork:
            ContentUnavailableView {
                Label("Нет подключения к сети", systemImage: "network.slash")
            } description: {
                Text(hasOtherInterfaces
                    ? "Подключите Mac к Wi-Fi или кабелю либо выберите другой интерфейс слева."
                    : "Подключите Mac к Wi-Fi или кабелю.")
            }
        case nil:
            ProgressView()
        }
    }

    private var hasOtherInterfaces: Bool {
        model.interfaces?.contains(where: \.supportsARP) == true
    }
}
