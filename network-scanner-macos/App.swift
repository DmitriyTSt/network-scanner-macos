import ScannerCore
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
            ScanCommands(model: model)
        }
    }
}

/// Меню «Сеть».
private struct ScanCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("Сеть") {
            Button("Быстрый скан") {
                // Окно могли закрыть, а ход скана и вопросы к пользователю видны только в нём.
                openWindow(id: "main")
                model.requestScan()
            }
            .keyboardShortcut("r")
            .disabled(!model.canRequestScan)
            Button("Полный скан") {
                openWindow(id: "main")
                model.requestScan(.full)
            }
            .keyboardShortcut("r", modifiers: [.shift, .command])
            .disabled(!model.canRequestScan)
            Button("Остановить") { model.cancelOperation() }
                .keyboardShortcut(".")
                .disabled(!model.isBusy)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Модель окна: выход спрашивает про идущий скан портов.
    weak var model: AppModel?

    /// Закрытие окна не должно прерывать идущую операцию (docs/ui.md §5).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Выход во время скана портов — только после подтверждения (`ports_quit_*`).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, let scan = model.portScan, scan.isRunning else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = String(localized: "Остановить сканирование портов?")
        alert.informativeText = String(localized: "Идёт скан портов \(scan.address.description). Найденные открытые порты сохранятся.")
        alert.addButton(withTitle: String(localized: "Выйти"))
        alert.addButton(withTitle: String(localized: "Отмена"))
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        // Отмена пишет итог скана в историю, но выход его не ждёт: незавершённый скан
        // при следующем запуске помечается «приложение закрылось».
        model.stopPortScan()
        return .terminateNow
    }
}

/// Ключи `UserDefaults`.
enum SettingsKey {
    static let interfaceSelection = "interfaceSelection"
    static let locationOfferShown = "locationOfferShown"
    static let showsInspector = "showsInspector"
}
