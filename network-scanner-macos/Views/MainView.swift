import ScannerCore
import SwiftUI

/// Окно: сети — устройства — карточка.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.showsInspector) private var showsInspector = true

    var body: some View {
        @Bindable var model = model

        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            NetworkView()
        }
        .inspector(isPresented: $showsInspector) {
            DevicePlaceholderView()
                .inspectorColumnWidth(min: 260, ideal: 300, max: 480)
                .toolbar {
                    Spacer()
                    Button("Карточка устройства", systemImage: "sidebar.trailing") {
                        showsInspector.toggle()
                    }
                    .help(showsInspector ? "Скрыть карточку" : "Показать карточку")
                }
        }
        .frame(minHeight: 420)
        .sheet(isPresented: $model.showsLocationOffer) {
            LocationOfferView()
        }
    }
}

/// Карточка появится на этапе 4.
private struct DevicePlaceholderView: View {
    var body: some View {
        ContentUnavailableView("Устройство не выбрано", systemImage: "desktopcomputer")
    }
}
