import AppKit
import Observation
import ScannerCore
import ScannerData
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

    /// Идущий или последний скан этого запуска: прогресс и итог. Сами устройства — в истории.
    private(set) var scan: ScanState?
    /// Сеть этого скана в истории. `nil`, пока скан не начался.
    private(set) var scanNetworkID: Int64?

    /// Сети из истории, начиная с последней сканированной. `nil`, пока не прочитаны.
    private(set) var networks: [NetworkSummary]?

    /// Что выбрано в левой колонке.
    private(set) var sidebarItem = SidebarItem.current

    enum SidebarItem: Hashable {
        /// Сеть выбранного интерфейса.
        case current
        case network(Int64)
    }

    private(set) var historyProblem: HistoryProblem?

    enum HistoryProblem {
        /// База не открылась, история этого запуска живёт в памяти.
        case unavailable
        case writeFailed
    }

    /// Производитель сетевого адаптера Mac.
    private(set) var ownVendor: String?

    /// Итог, о котором нужно сообщить один раз.
    var notice: Notice?

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let outcome: ScanOutcome
    }

    private var snapshot: NetworkSnapshot?
    /// Остаётся на виду, если сеть пропала, пока её смотрят.
    private var lastCurrentNetworkID: Int64?

    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored private let engine = ScanEngine()
    @ObservationIgnored private var session: ScanSession?
    @ObservationIgnored private var accessWait: Task<Void, Never>?

    @ObservationIgnored private let monitor = NetworkMonitor()
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selection = defaults.data(forKey: SettingsKey.interfaceSelection)
            .flatMap { try? JSONDecoder().decode(InterfaceSelection.self, from: $0) } ?? .automatic

        do {
            history = try HistoryStore(url: .applicationSupportDirectory.appending(path: "scanner.db"))
        } catch {
            // Файл не трогаем: возможно, историю ещё удастся спасти.
            history = try! HistoryStore.inMemory()
            historyProblem = .unavailable
        }

        // SSID становится доступен без сетевых событий — список нужно перечитать самим.
        location.onChange = { [monitor] in monitor.refresh() }

        Task { [weak self, monitor] in
            for await interfaces in monitor.interfaces {
                self?.interfaces = interfaces
                self?.offerLocationOnce()
                self?.stopIfNetworkChanged()
                self?.currentNetworkMayHaveChanged()
            }
        }
        Task { [weak self, history] in
            do {
                for try await networks in history.networks() {
                    self?.networks = networks
                    self?.currentNetworkMayHaveChanged()
                }
            } catch {
                self?.networks = self?.networks ?? []
                self?.historyProblem = .unavailable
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

    // MARK: - История

    /// Сеть выбранного интерфейса, если она есть в истории.
    var currentNetworkID: Int64? {
        guard let interface = currentInterface else { return nil }
        if let identity = interface.networkIdentity,
           let network = NetworkMatcher.match(identity, in: networks?.map(\.network) ?? []) {
            return network.id
        }
        // MAC шлюза мог узнать только сам скан.
        guard let scan, scan.interface.isSameNetwork(as: interface),
              interface.gatewayMAC == nil || interface.gatewayMAC == scan.interface.gatewayMAC
        else { return nil }
        return scanNetworkID
    }

    /// Сеть, устройства которой показаны.
    var shownNetworkID: Int64? {
        switch sidebarItem {
        case let .network(id): id
        case .current: currentNetworkID ?? (currentInterface == nil ? lastCurrentNetworkID : nil)
        }
    }

    /// Интерфейс показанной сети. `nil`, если Mac сейчас не в ней.
    var shownInterface: NetworkInterface? {
        sidebarItem == .current ? currentInterface : nil
    }

    /// `nil`, пока сеть не прочитана.
    var shownSnapshot: NetworkSnapshot? {
        snapshot?.network.id == shownNetworkID ? snapshot : nil
    }

    /// Сети для раздела «История»: все, кроме текущей.
    var otherNetworks: [NetworkSummary] {
        networks?.filter { $0.id != currentNetworkID } ?? []
    }

    func network(_ id: Int64?) -> NetworkRecord? {
        networks?.first { $0.id == id }?.network
    }

    func select(_ item: SidebarItem) {
        sidebarItem = item
        showCurrentInItsPlace()
    }

    /// Следит за показанной сетью, пока вызвавшая задача не отменена.
    func observeShownNetwork() async {
        guard let id = shownNetworkID else { return }
        do {
            for try await value in history.snapshots(of: id) where !Task.isCancelled {
                snapshot = value
            }
        } catch where !Task.isCancelled {
            historyProblem = .unavailable
        } catch {}
    }

    func rename(_ network: NetworkRecord, to name: String) {
        changeHistory { try await $0.renameNetwork(network.id, to: name) }
    }

    /// Сеть нельзя удалить, пока её сканируют.
    func canDelete(_ network: NetworkRecord) -> Bool {
        !isBusy || (scanNetworkID ?? currentNetworkID) != network.id
    }

    func delete(_ network: NetworkRecord) {
        guard canDelete(network) else { return }
        if scanNetworkID == network.id {
            scan = nil
            scanNetworkID = nil
        }
        if lastCurrentNetworkID == network.id { lastCurrentNetworkID = nil }
        if sidebarItem == .network(network.id) { sidebarItem = .current }
        changeHistory { try await $0.deleteNetwork(network.id) }
    }

    private func changeHistory(_ change: @escaping (HistoryStore) async throws -> Void) {
        Task {
            do { try await change(history) } catch { historyWriteFailed() }
        }
    }

    private func historyWriteFailed() {
        historyProblem = historyProblem ?? .writeFailed
    }

    private func currentNetworkMayHaveChanged() {
        if currentInterface != nil { lastCurrentNetworkID = currentNetworkID }
        showCurrentInItsPlace()
        saveMissingSSID()
        updateOwnVendor()
    }

    /// Mac подключился к сети, которую смотрели в «Истории»: теперь она в разделе «Сейчас».
    private func showCurrentInItsPlace() {
        if let id = currentNetworkID, sidebarItem == .network(id) { sidebarItem = .current }
    }

    /// Название сети стало известно после скана: например, пользователь разрешил геолокацию.
    private func saveMissingSSID() {
        guard let interface = currentInterface, let ssid = interface.ssid,
              let id = currentNetworkID, let network = network(id), network.ssid == nil
        else { return }
        Task {
            // При переходе в другую сеть SSID меняется раньше адреса. Ждём, пока сведения устоятся.
            try? await Task.sleep(for: .seconds(2))
            guard currentNetworkID == id, currentInterface?.ssid == ssid,
                  currentInterface?.networkIdentity == interface.networkIdentity
            else { return }
            changeHistory { try await $0.setMissingSSID(ssid, network: id) }
        }
    }

    private func updateOwnVendor() {
        let mac = currentInterface?.mac
        Task {
            let vendor = await Self.vendor(of: mac)
            if currentInterface?.mac == mac { ownVendor = vendor }
        }
    }

    /// Первое обращение читает файл производителей, поэтому не на главном потоке.
    @concurrent private static func vendor(of mac: MacAddress?) async -> String? {
        OuiDatabase.standard.vendor(of: mac)
    }

    // MARK: - Операция

    /// Идёт длительная операция. Другую в это время начать нельзя.
    var isBusy: Bool { scan?.isRunning == true }

    /// Скан этого запуска, если он относится к показанной сети.
    var displayedScan: ScanState? {
        guard let scan else { return nil }
        if let scanNetworkID { return scanNetworkID == shownNetworkID ? scan : nil }
        guard let shownInterface else { return nil }
        return scan.interface.isSameNetwork(as: shownInterface) ? scan : nil
    }

    func startScan() {
        guard !isBusy, let interface = currentInterface else { return }
        accessWait?.cancel()
        notice = nil
        scan = ScanState(interface: interface)
        scanNetworkID = nil

        let recorder = ScanRecorder(store: history)
        let session = engine.start(on: interface)
        self.session = session
        // App Nap и сон по бездействию не должны прервать скан.
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Network scan"
        )
        Task {
            for await event in session.events {
                // Сначала история: к концу скана в ней уже всё найденное.
                do { try await recorder.record(event) } catch { historyWriteFailed() }
                if scanNetworkID == nil { scanNetworkID = await recorder.networkId }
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
        switch outcome {
        case .done, .failed(.localNetworkDenied):
            // О запрете говорит плашка или отдельное состояние.
            break
        case .cancelled:
            notice = Notice(outcome: outcome)
        case .failed:
            // Если показывать нечего, причина видна на месте списка.
            if scan.foundCount > 0 || shownSnapshot?.items.isEmpty == false { notice = Notice(outcome: outcome) }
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
