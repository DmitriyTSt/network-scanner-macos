import ScannerCore
import SwiftUI

/// Окно: сети — устройства — карточка.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.showsInspector) private var showsInspector = true
    private var appDelegate: AppDelegate? { NSApp.delegate as? AppDelegate }

    var body: some View {
        @Bindable var model = model

        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            NetworkView()
        }
        .inspector(isPresented: $showsInspector) {
            DeviceCardView()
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
        .sheet(item: $model.editedDevice) { DeviceEditView(item: $0) }
        .onChange(of: showsInspector) { if !showsInspector { model.cardHidden() } }
        .alert("Остановить сканирование портов?", isPresented: $model.asksToStopPorts) {
            Button("Остановить", role: .destructive) { model.stopPortScan() }
            Button("Продолжить в фоне", role: .cancel) {}
        } message: {
            Text("Найденные открытые порты сохранятся. В фоне ход скана виден на плашке над списком устройств.")
        }
        .onAppear { appDelegate?.model = model }
    }
}
