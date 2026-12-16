import Foundation

/// Разделы Системных настроек.
enum SystemSettings {
    static let localNetwork = privacy("Privacy_LocalNetwork")
    static let location = privacy("Privacy_LocationServices")

    private static func privacy(_ section: String) -> URL {
        URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(section)")!
    }
}
