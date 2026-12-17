import Foundation
import ScannerCore

/// Тексты экрана портов. Перенос строк `ports_*` из `strings.xml` Android.
enum PortText {
    /// «12 с», «4 мин», «1 ч 5 мин» (`durationText`).
    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return String(localized: "\(s) с") }
        if s < 3600 { return String(localized: "\((s + 30) / 60) мин") }
        return String(localized: "\(s / 3600) ч \((s % 3600) / 60) мин")
    }

    static func number(_ value: Int) -> String { value.formatted(.number) }
}

extension PortProfile {
    enum Kind: Hashable, CaseIterable {
        case popular, range, all

        var title: String {
            switch self {
            case .popular: String(localized: "Популярные")
            case .range: String(localized: "Диапазон")
            case .all: String(localized: "Все")
            }
        }

        var hint: String {
            switch self {
            case .popular:
                String(localized: "\(PortTable.popular.count) распространённых портов домашней сети: веб-интерфейсы, SMB, SSH, печать, медиа, умный дом. Обычно несколько секунд.")
            case .range:
                String(localized: "Порты указанного диапазона.")
            case .all:
                String(localized: "Все 65 535 портов: около 5 минут. Быстрее, если устройство сразу отвечает отказом на закрытые порты; роутеры и NAS обычно молчат.")
            }
        }
    }
}

extension PortScanRecord {
    /// «популярные порты», «все порты», «порты 1–1024».
    var what: String {
        switch profile {
        case .popular: String(localized: "популярные порты")
        case .all: String(localized: "все порты")
        case .range: String(localized: "порты \(fromPort)–\(toPort)")
        }
    }
}

extension PortScanState {
    /// «Проверено 1 200 из 65 535 · открыто 3 · осталось ≈ 4 мин» или «Проверка веб-сервисов: 1 из 3».
    func progressText(at now: Date) -> String {
        if cancelRequested { return String(localized: "Отмена…") }
        guard let progress else { return String(localized: "Проверка устройства…") }
        switch progress.stage {
        case .probes:
            return String(localized: "Проверка веб-сервисов: \(progress.completed) из \(progress.total)")
        case .ports:
            let base = String(localized: "Проверено \(PortText.number(progress.completed)) из \(PortText.number(progress.total)) · открыто \(open.count)")
            guard let remaining = remaining(at: now) else { return base }
            return base + " · " + String(localized: "осталось ≈ \(PortText.duration(remaining))")
        }
    }

    /// Для плашки: «Скан портов 192.168.1.10 · 42%», «… · веб-сервисы».
    var bannerText: String {
        if progress?.stage == .probes { return String(localized: "Скан портов \(address.description) · веб-сервисы") }
        if let percent { return String(localized: "Скан портов \(address.description) · \(percent)%") }
        return String(localized: "Скан портов \(address.description)")
    }
}

extension PortDetails {
    /// «HTTP 401 · httpd · «Login» · вход: Router · перенаправляет на https://…»
    var httpLine: String? {
        guard let httpStatus else { return nil }
        var parts = [String(localized: "HTTP \(httpStatus)")]
        if let httpServer { parts.append(httpServer) }
        if let httpTitle { parts.append("«\(httpTitle)»") }
        if let httpRealm { parts.append(String(localized: "вход: \(httpRealm)")) }
        if let httpLocation { parts.append(String(localized: "перенаправляет на \(httpLocation)")) }
        return parts.joined(separator: " · ")
    }

    /// «TLS: router.local, ASUSTeK · самоподписанный · до 2036-11-17»
    var tlsLine: String? {
        guard hasTls else { return nil }
        let name = [tlsSubject, tlsOrg].compactMap(\.self).joined(separator: ", ")
        var parts = [String(localized: "TLS: \(name.isEmpty ? "?" : name)")]
        if tlsSelfSigned == true {
            parts.append(String(localized: "самоподписанный"))
        } else if let tlsIssuer {
            parts.append(String(localized: "выдан \(tlsIssuer)"))
        }
        if let tlsNotAfter { parts.append(String(localized: "до \(tlsNotAfter)")) }
        return parts.joined(separator: " · ")
    }

    var sanLine: String? {
        tlsSan.isEmpty ? nil : String(localized: "Имена: \(tlsSan.joined(separator: ", "))")
    }
}
