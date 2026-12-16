import Foundation
import Observation
import ScannerCore
import ScannerNet

/// Состояние приложения: сеть Mac, выбор интерфейса, доступ к геолокации.
@Observable
final class AppModel {
    /// `nil`, пока список не прочитан в первый раз.
    private(set) var interfaces: [NetworkInterface]?

    var selection: InterfaceSelection {
        didSet { saveSelection() }
    }

    /// Показано ли наше объяснение, зачем нужна геолокация.
    var showsLocationOffer = false

    let location = LocationPermission()

    @ObservationIgnored private let monitor = NetworkMonitor()
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selection = defaults.data(forKey: SettingsKey.interfaceSelection)
            .flatMap { try? JSONDecoder().decode(InterfaceSelection.self, from: $0) } ?? .automatic

        // SSID становится доступен без сетевых событий — список нужно перечитать самим.
        location.onChange = { [monitor] in monitor.refresh() }

        Task { [weak self, monitor] in
            for await interfaces in monitor.interfaces {
                self?.interfaces = interfaces
                self?.offerLocationOnce()
            }
        }
    }

    /// `nil`, пока список интерфейсов не прочитан.
    var resolution: InterfaceSelection.Resolution? {
        interfaces.map(selection.resolve)
    }

    var currentInterface: NetworkInterface? {
        if case let .ready(interface) = resolution { interface } else { nil }
    }

    /// Что выберет «Автоматически» сейчас.
    var automaticInterface: NetworkInterface? {
        guard let interfaces, case let .ready(interface) = InterfaceSelection.automatic.resolve(in: interfaces) else { return nil }
        return interface
    }

    /// Обновляет уровень сигнала: система о его изменении не сообщает.
    func refreshNetwork() {
        monitor.refresh()
    }

    /// Название сети не видно из-за отсутствия доступа к геолокации.
    func needsLocation(for interface: NetworkInterface) -> Bool {
        interface.kind == .wifi && interface.ssid == nil && !location.isAuthorized
    }

    /// Само объяснение появляется один раз, дальше — только по просьбе пользователя.
    private func offerLocationOnce() {
        guard !defaults.bool(forKey: SettingsKey.locationOfferShown),
              location.canRequest,
              let currentInterface, needsLocation(for: currentInterface)
        else { return }
        defaults.set(true, forKey: SettingsKey.locationOfferShown)
        showsLocationOffer = true
    }

    private func saveSelection() {
        defaults.set(try? JSONEncoder().encode(selection), forKey: SettingsKey.interfaceSelection)
    }
}
