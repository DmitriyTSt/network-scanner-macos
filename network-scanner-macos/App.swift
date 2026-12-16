import SwiftUI

@main
struct ScannerApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var model = AppModel()
    @AppStorage(SettingsKey.showsInspector) private var showsInspector = true

    var body: some Scene {
        Window("Сканер сети", id: "main") {
            MainView()
                .environment(model)
        }
        .defaultSize(width: 1080, height: 680)
        .commands {
            CommandGroup(after: .sidebar) {
                Button(showsInspector ? "Скрыть карточку" : "Показать карточку") {
                    showsInspector.toggle()
                }
                .keyboardShortcut("i", modifiers: [.option, .command])
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Закрытие окна не должно прерывать идущую операцию (docs/ui.md §5).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

/// Ключи `UserDefaults`.
enum SettingsKey {
    static let interfaceSelection = "interfaceSelection"
    static let locationOfferShown = "locationOfferShown"
    static let showsInspector = "showsInspector"
}
