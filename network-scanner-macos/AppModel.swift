import AppKit
import Observation
import ScannerCore
import ScannerNet

/// Состояние приложения: сеть Mac, выбор интерфейса, разрешения, текущая операция.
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

    /// Идущий или последний скан этого запуска. Истории пока нет.
    private(set) var scan: ScanState?

    /// Итог, о котором нужно сообщить один раз.
    var notice: Notice?

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let outcome: ScanOutcome
    }

    @ObservationIgnored private let engine = ScanEngine()
    @ObservationIgnored private var session: ScanSession?
    @ObservationIgnored private var accessWait: Task<Void, Never>?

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
                self?.stopIfNetworkChanged()
            }
        }
        Task { [weak self] in
            for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.willSleepNotification).map({ _ in () }) {
                self?.session?.interrupt(.networkLost)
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

    // MARK: - Операция

    /// Идёт длительная операция. Другую в это время начать нельзя.
    var isBusy: Bool { scan?.isRunning == true }

    /// Скан, который нужно показать: текущей сети, а если сети нет — последний, чтобы частичный список не исчез.
    var displayedScan: ScanState? {
        guard let scan else { return nil }
        if let currentInterface { return scan.interface.isSameNetwork(as: currentInterface) ? scan : nil }
        return scan.devices.isEmpty ? nil : scan
    }

    func startScan() {
        guard !isBusy, let interface = currentInterface else { return }
        accessWait?.cancel()
        notice = nil
        scan = ScanState(interface: interface)

        let session = engine.start(on: interface)
        self.session = session
        // App Nap и сон по бездействию не должны прервать скан.
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Network scan"
        )
        Task {
            for await event in session.events {
                scan?.apply(event)
                if case let .finished(outcome) = event { scanFinished(outcome) }
            }
            ProcessInfo.processInfo.endActivity(activity)
        }
    }

    func cancelOperation() {
        guard isBusy else { return }
        scan?.cancelRequested = true
        session?.cancel()
    }

    private func scanFinished(_ outcome: ScanOutcome) {
        session = nil
        guard let scan else { return }
        if outcome == .failed(.localNetworkDenied) { startWhenAllowed(scan.interface) }
        // Если найти ничего не успели, причина и так видна на месте списка.
        if outcome == .cancelled || (scan.failure != nil && !scan.devices.isEmpty) {
            notice = Notice(outcome: outcome)
        }
    }

    /// О своём решении система не сообщает, поэтому доступ проверяется раз в секунду.
    /// После согласия начинается скан, который пользователь уже просил.
    private func startWhenAllowed(_ interface: NetworkInterface) {
        accessWait = Task {
            repeat {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, currentInterface?.isSameNetwork(as: interface) == true else { return }
            } while await !Self.isAllowed(on: interface)
            guard !Task.isCancelled else { return }
            startScan()
        }
    }

    @concurrent private static func isAllowed(on interface: NetworkInterface) async -> Bool {
        LocalNetworkAccess.isAllowed(on: interface)
    }

    private func stopIfNetworkChanged() {
        guard isBusy, let scan, currentInterface?.isSameNetwork(as: scan.interface) != true else { return }
        session?.interrupt(.networkLost)
    }

    // MARK: - Сведения о сети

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
