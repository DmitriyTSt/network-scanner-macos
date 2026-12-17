import ScannerCore
import ScannerData
import SwiftUI

/// «Сетевые имена», «Сервисы», «Сведения от устройства». Перенос `NamesCard`, `ServicesCard`, `DetailsCard`
/// из `ui/DeviceScreen.kt`.
struct DeviceNamesSections: View {
    let item: DeviceItem

    @Environment(AppModel.self) private var model

    var body: some View {
        names
        if !item.services.isEmpty { services }
        if !item.attrs.isEmpty { details }
    }

    // MARK: - Имена

    /// Одно значение из нескольких источников — одной строкой. Автоматическое имя — первым.
    private var nameRows: [(value: String, sources: [String])] {
        var rows: [(value: String, sources: [String])] = []
        for name in item.names {
            if let index = rows.firstIndex(where: { $0.value == name.value }) {
                if !rows[index].sources.contains(name.source) { rows[index].sources.append(name.source) }
            } else {
                rows.append((name.value, [name.source]))
            }
        }
        if let auto = item.autoName?.value, let index = rows.firstIndex(where: { $0.value == auto }) {
            rows.insert(rows.remove(at: index), at: 0)
        }
        return rows
    }

    private var names: some View {
        Section("Сетевые имена") {
            let rows = nameRows
            if rows.isEmpty {
                Text("Устройство не сообщило имя. Можно задать своё через «Изменить…».")
                    .foregroundStyle(.secondary)
                Text("Больше имён может найти полный скан.")
                    .foregroundStyle(.secondary)
            }
            ForEach(rows, id: \.value) { row in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: row.value)
                            .textSelection(.enabled)
                        Text(verbatim: row.sources.map { InfoSource.title($0) }.joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if item.device.userName == row.value {
                        Text("используется")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Сделать именем") {
                            model.save(item, name: row.value, type: item.device.deviceType, note: item.device.note ?? "")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    // MARK: - Сервисы

    private var services: some View {
        Section("Сервисы") {
            ForEach(item.services, id: \.self) { service in
                let label = Self.serviceLabels[service.type.lowercased()]
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: [label ?? service.type, service.port.map { String(localized: "порт \(Int($0))") }]
                        .compactMap(\.self).joined(separator: " · "))
                    let details = [service.name.isEmpty ? nil : service.name, label == nil ? nil : service.type].compactMap(\.self)
                    if !details.isEmpty {
                        Text(verbatim: details.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .textSelection(.enabled)
            }
        }
    }

    /// Понятные подписи частых типов DNS-SD. Названия протоколов не переводятся.
    private static let serviceLabels: [String: String] = [
        "_airplay._tcp": "AirPlay",
        "_raop._tcp": "AirPlay Audio",
        "_companion-link._tcp": "Apple Companion",
        "_device-info._tcp": String(localized: "Сведения об устройстве"),
        "_googlecast._tcp": "Google Cast",
        "_spotify-connect._tcp": "Spotify Connect",
        "_ipp._tcp": String(localized: "Печать (IPP)"),
        "_ipps._tcp": String(localized: "Печать (IPPS)"),
        "_printer._tcp": String(localized: "Печать (LPD)"),
        "_pdl-datastream._tcp": String(localized: "Печать (порт 9100)"),
        "_smb._tcp": String(localized: "Общие папки (SMB)"),
        "_afpovertcp._tcp": String(localized: "Общие папки (AFP)"),
        "_ssh._tcp": "SSH",
        "_sftp-ssh._tcp": "SFTP",
        "_http._tcp": String(localized: "Веб-интерфейс"),
        "_https._tcp": String(localized: "Веб-интерфейс (HTTPS)"),
        "_workstation._tcp": String(localized: "Рабочая станция"),
        "_hap._tcp": "HomeKit",
        "_androidtvremote2._tcp": "Android TV Remote",
        "_yandexio._tcp": String(localized: "Яндекс"),
        "_amzn-wplay._tcp": "Amazon Fire TV",
        "_sleep-proxy._udp": "Bonjour Sleep Proxy",
        "_rdlink._tcp": "Apple Remote",
    ]

    // MARK: - Сведения

    private static let attrOrder: [AttrKey] = [
        .manufacturer, .model, .modelNumber, .modelDescription, .deviceType, .wsdTypes, .workgroup, .server,
    ]

    private var details: some View {
        Section("Сведения от устройства") {
            let order = Self.attrOrder.map(\.rawValue)
            let attrs = item.attrs.sorted {
                (order.firstIndex(of: $0.key) ?? order.count, $0.source) < (order.firstIndex(of: $1.key) ?? order.count, $1.source)
            }
            ForEach(attrs, id: \.self) { attr in
                LabeledContent {
                    Text(verbatim: attr.value)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                } label: {
                    Text(verbatim: "\(AttrKey(rawValue: attr.key)?.title ?? attr.key) (\(InfoSource.title(attr.source)))")
                }
            }
        }
    }
}

extension InfoSource {
    /// Подпись источника по значению из базы.
    static func title(_ source: String) -> String {
        switch InfoSource(rawValue: source) {
        case .dns: "DNS"
        case .mdns: "mDNS"
        case .netbios: "NetBIOS"
        case .ssdp: "SSDP"
        case .upnp: "UPnP"
        case .wsd: "WS-Discovery"
        case nil: source
        }
    }
}

extension AttrKey {
    var title: String {
        switch self {
        case .manufacturer: String(localized: "Производитель")
        case .model: String(localized: "Модель")
        case .modelNumber: String(localized: "Номер модели")
        case .modelDescription: String(localized: "Описание")
        case .deviceType: String(localized: "Тип устройства")
        case .server: String(localized: "Сервер")
        case .workgroup: String(localized: "Рабочая группа")
        case .wsdTypes: String(localized: "Типы WSD")
        }
    }
}
