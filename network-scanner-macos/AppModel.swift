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

    /// Идущий или последний ping открытой карточки.
    private(set) var ping: PingState?

    /// Идущий или последний скан портов этого запуска. Найденные порты — в истории.
    private(set) var portScan: PortScanState?
    /// Сеть устройства, порты которого сканируются: туда ведёт плашка фонового скана.
    private(set) var portScanNetworkID: Int64?
    /// Устройство, экран портов которого открыт вместо карточки.
    private(set) var portsDeviceID: Int64?
    /// Экран портов закрыли, пока шёл его скан: остановить или оставить в фоне.
    var asksToStopPorts = false

    /// Сети из истории, начиная с последней сканированной. `nil`, пока не прочитаны.
    private(set) var networks: [NetworkSummary]?

    /// Что выбрано в левой колонке.
    private(set) var sidebarItem = SidebarItem.current

    enum SidebarItem: Hashable {
        /// Сеть выбранного интерфейса.
        case current
        case network(Int64)
    }

    /// Устройство, карточка которого открыта. Уход с карточки отменяет ping и убирает его результат,
    /// а уход с экрана портов во время скана спрашивает, остановить ли скан.
    var selectedDeviceID: Int64? {
        didSet {
            guard oldValue != selectedDeviceID else { return }
            dismissPing()
            leavePorts()
        }
    }

    /// Устройство, данные которого меняет пользователь.
    var editedDevice: DeviceItem?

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
        let text: String
        var seconds = 8
    }

    /// Почему скан не начался сразу.
    var scanPrompt: ScanPrompt?

    enum ScanPrompt {
        case largeSubnet(hostCount: Int, mode: ScanRecord.Mode)
        case busy(Operation)
    }

    /// Скан, после которого пользователь скрыл предложение полного скана.
    var dismissedFullScanOfferID: Int64?

    private var details: DeviceDetails?
    private var snapshot: NetworkSnapshot?
    /// Остаётся на виду, если сеть пропала, пока её смотрят.
    private var lastCurrentNetworkID: Int64?

    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored private let engine = ScanEngine()
    @ObservationIgnored private var running: (session: any RunningOperation, interface: NetworkInterface)?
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
        // Правила сервисов читаются из файла: не на главном потоке.
        Task.detached { _ = ServiceRules.standard }
        Task { [weak self] in
            for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.willSleepNotification).map({ _ in () }) {
                self?.running?.session.interrupt(.networkLost)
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
        if item != sidebarItem { selectedDeviceID = nil }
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
        if isPortScanning, portScanNetworkID == network.id { return false }
        return !isScanning || (scanNetworkID ?? currentNetworkID) != network.id
    }

    func delete(_ network: NetworkRecord) {
        guard canDelete(network) else { return }
        if scanNetworkID == network.id {
            scan = nil
            scanNetworkID = nil
        }
        if lastCurrentNetworkID == network.id { lastCurrentNetworkID = nil }
        if shownNetworkID == network.id { selectedDeviceID = nil }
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

    // MARK: - Устройство

    /// `nil`, если устройство не выбрано, его нет в показанной сети или его запись объединена с другой.
    var selectedItem: DeviceItem? { shownSnapshot?.item(selectedDeviceID) }

    /// `nil`, пока сведения не прочитаны.
    var selectedDetails: DeviceDetails? {
        details?.deviceId == selectedDeviceID ? details : nil
    }

    /// Следит за сведениями для открытой карточки, пока вызвавшая задача не отменена.
    func observeSelectedDevice() async {
        guard let selectedDeviceID else { return }
        do {
            for try await value in history.details(of: selectedDeviceID) where !Task.isCancelled {
                details = value
            }
        } catch where !Task.isCancelled {
            historyProblem = .unavailable
        } catch {}
    }

    func save(_ item: DeviceItem, name: String, type: DeviceType?, note: String) {
        changeHistory { try await $0.saveUserFields(of: item.id, name: name, type: type, note: note) }
    }

    /// Объединяет записи и открывает карточку оставшейся.
    func merge(_ item: DeviceItem, with other: DeviceItem) {
        let selected = selectedDeviceID
        Task {
            do {
                guard let survivor = try await history.merge(item.id, other.id) else {
                    notice = Notice(text: String(localized: "Записи не объединены: устройства найдены в одном скане или одной из записей уже нет."))
                    return
                }
                // Пока записи объединялись, пользователь мог открыть другое устройство.
                if selectedDeviceID == nil || selectedDeviceID == selected { selectedDeviceID = survivor }
            } catch {
                historyWriteFailed()
            }
        }
    }

    // MARK: - Операция

    /// Длительная операция. Одновременно идёт не больше одной.
    enum Operation: Hashable {
        case scan(network: String)
        case ping(IPv4Address)
        case ports(IPv4Address)
    }

    /// Чем занято приложение. `nil` — свободно.
    var operation: Operation? {
        if let scan, scan.isRunning { return .scan(network: scan.interface.networkTitle(in: network(scanNetworkID))) }
        if let ping, ping.isRunning { return .ping(ping.address) }
        if let portScan, portScan.isRunning { return .ports(portScan.address) }
        return nil
    }

    /// Другую операцию в это время начать нельзя.
    var isBusy: Bool { operation != nil }

    var isScanning: Bool { scan?.isRunning == true }

    var isPortScanning: Bool { portScan?.isRunning == true }

    /// Показанную сеть можно сканировать. Если мешает ping, `requestScan` это объяснит.
    var canRequestScan: Bool { shownInterface != nil && !isScanning }

    /// Скан по просьбе пользователя: сначала то, о чём нужно спросить или предупредить.
    func requestScan(_ mode: ScanRecord.Mode = .quick) {
        guard canRequestScan, let interface = currentInterface else { return }
        if let operation {
            scanPrompt = .busy(operation)
        } else if ScanLimits.needsConfirmation(for: interface) {
            scanPrompt = .largeSubnet(hostCount: interface.subnet?.hostCount ?? 0, mode: mode)
        } else {
            startScan(mode)
        }
    }

    /// После быстрого скана предлагается дополнить сведения полным. «Скрыть» действует до следующего скана.
    func showsFullScanOffer(for snapshot: NetworkSnapshot) -> Bool {
        guard let last = snapshot.lastScan, shownInterface != nil, !isScanning else { return false }
        return last.mode == .quick && last.status != .running && last.id != dismissedFullScanOfferID
    }

    /// Скан этого запуска, если он относится к показанной сети.
    var displayedScan: ScanState? {
        guard let scan else { return nil }
        if let scanNetworkID { return scanNetworkID == shownNetworkID ? scan : nil }
        guard let shownInterface else { return nil }
        return scan.interface.isSameNetwork(as: shownInterface) ? scan : nil
    }

    func startScan(_ mode: ScanRecord.Mode = .quick) {
        guard !isBusy, let interface = currentInterface else { return }
        accessWait?.cancel()
        notice = nil
        scan = ScanState(interface: interface, mode: mode)
        scanNetworkID = nil

        // Полный скан будит известные устройства, которые не нашлись. Без истории будить некого.
        let known = mode == .full ? (try? history.knownAddresses(for: interface, limit: 32)) ?? [] : []
        let recorder = ScanRecorder(store: history, mode: mode)
        run(engine.start(on: interface, mode: mode, known: known), on: interface, reason: "Network scan") { [self] event in
            // Сначала история: к концу скана в ней уже всё найденное.
            do { try await recorder.record(event) } catch { historyWriteFailed() }
            if scanNetworkID == nil { scanNetworkID = await recorder.networkId }
            scan?.apply(event)
            if case let .finished(outcome) = event { scanFinished(outcome) }
        }
    }

    /// Ping устройства из открытой карточки.
    func startPing() {
        guard !isBusy, let interface = shownInterface, let device = selectedItem?.device else { return }
        ping = PingState(deviceId: device.id, address: device.currentIp)
        let session = engine.startPing(to: device.currentIp, on: interface)
        run(session, on: interface, reason: "Ping") { [self] event in
            // Карточку могли закрыть и начать уже другую операцию.
            guard running?.session === session else { return }
            ping?.apply(event)
            if case .finished = event, case .busy = scanPrompt { scanPrompt = nil }
        }
    }

    private func dismissPing() {
        if ping?.isRunning == true { running?.session.cancel() }
        ping = nil
        if case .busy = scanPrompt { scanPrompt = nil }
    }

    /// Карточку скрыли: результат ping больше не виден, экран портов закрыт.
    func cardHidden() {
        dismissPing()
        leavePorts()
    }

    func cancelOperation() {
        guard isBusy else { return }
        if isScanning {
            scan?.cancelRequested = true
        } else if ping?.isRunning == true {
            ping?.cancelRequested = true
        } else {
            portScan?.cancelRequested = true
        }
        running?.session.cancel()
    }

    // MARK: - Порты

    /// Скан портов устройства из открытой карточки.
    func startPortScan(_ profile: PortProfile) {
        guard !isBusy, let interface = shownInterface, let device = selectedItem?.device else { return }
        portScan = PortScanState(deviceId: device.id, address: device.currentIp, profile: profile, startedAt: .now)
        portScanNetworkID = shownNetworkID
        let recorder = PortRecorder(store: history, deviceId: device.id, profile: profile)
        let session = engine.startPorts(to: device.currentIp, mac: device.mac, profile: profile, on: interface)
        run(session, on: interface, reason: "Port scan") { [self] event in
            // Сначала история: экран портов показывает её.
            do { try await recorder.record(event) } catch { historyWriteFailed() }
            portScan?.apply(event)
            if case .finished = event, case .busy = scanPrompt { scanPrompt = nil }
        }
    }

    /// Скан портов этого устройства, если он идёт или прошёл в этом запуске.
    func portScan(of deviceId: Int64) -> PortScanState? {
        portScan?.deviceId == deviceId ? portScan : nil
    }

    func openPorts() {
        portsDeviceID = selectedDeviceID
    }

    /// «Назад» с экрана портов.
    func closePorts() { leavePorts() }

    private func leavePorts() {
        guard let id = portsDeviceID else { return }
        portsDeviceID = nil
        if portScan(of: id)?.isRunning == true { asksToStopPorts = true }
    }

    /// Ответ на вопрос при уходе с экрана портов. Скан мог закончиться, пока вопрос был открыт.
    func stopPortScan() {
        if isPortScanning { cancelOperation() }
    }

    /// Плашка фонового скана: сеть, устройство и экран его портов.
    func showPortScan() {
        guard let portScan else { return }
        if let id = portScanNetworkID { select(id == currentNetworkID ? .current : .network(id)) }
        selectedDeviceID = portScan.deviceId
        portsDeviceID = portScan.deviceId
    }

    /// Клик по порту: веб — в браузере, известный протокол — приложением, иначе адрес копируется.
    func open(_ port: DevicePortRecord, of item: DeviceItem) {
        let action = PortLinks.action(ip: item.device.currentIp, port: UInt16(clamping: port.port), details: port.details)
        switch action {
        case let .web(url, address):
            guard let url = URL(string: url) else { return copy(address) }
            NSWorkspace.shared.open(url)
        case let .app(uri, scheme, address):
            guard let url = URL(string: uri), NSWorkspace.shared.urlForApplication(toOpen: url) != nil else {
                return copy(address, notice: String(localized: "Нет приложения для \(scheme):// — адрес \(address) скопирован"))
            }
            NSWorkspace.shared.open(url)
        case let .copy(address):
            copy(address)
        }
    }

    private func copy(_ address: String, notice text: String? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address, forType: .string)
        notice = Notice(text: text ?? String(localized: "Скопировано: \(address)"), seconds: 4)
    }

    /// Передаёт события по порядку. App Nap и сон по бездействию операцию не прервут.
    private func run<Event>(
        _ session: OperationSession<Event>, on interface: NetworkInterface, reason: String,
        handle: @escaping (Event) async -> Void
    ) {
        running = (session, interface)
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: reason
        )
        Task {
            for await event in session.events { await handle(event) }
            ProcessInfo.processInfo.endActivity(activity)
            if running?.session === session { running = nil }
        }
    }

    private func scanFinished(_ outcome: ScanOutcome) {
        guard let scan else { return }
        if outcome == .failed(.localNetworkDenied) { startWhenAllowed(scan.interface, mode: scan.mode) }
        switch outcome {
        case .done, .failed(.localNetworkDenied):
            // О запрете говорит плашка или отдельное состояние.
            break
        case .cancelled:
            notice = Notice(text: outcome.noticeText, seconds: 4)
        case .failed:
            // Если показывать нечего, причина видна на месте списка.
            if scan.foundCount > 0 || shownSnapshot?.items.isEmpty == false {
                notice = Notice(text: outcome.noticeText)
            }
        }
    }

    /// О своём решении система не сообщает, поэтому доступ проверяется раз в секунду.
    /// После согласия начинается скан, который пользователь уже просил.
    private func startWhenAllowed(_ interface: NetworkInterface, mode: ScanRecord.Mode) {
        accessWait = Task {
            while true {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, currentInterface?.isSameNetwork(as: interface) == true else { return }
                let allowed = await Self.isAllowed(on: interface)
                guard !Task.isCancelled else { return }
                // Идущий ping закончится сам, тогда и начнётся скан.
                if allowed, !isBusy { return startScan(mode) }
            }
        }
    }

    @concurrent private static func isAllowed(on interface: NetworkInterface) async -> Bool {
        LocalNetworkAccess.isAllowed(on: interface)
    }

    private func stopIfNetworkChanged() {
        guard let running, currentInterface?.isSameNetwork(as: running.interface) != true else { return }
        running.session.interrupt(.networkLost)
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
