import ScannerCore
import ScannerData
import SwiftUI

/// Средняя колонка: состояние сети, ход скана и список устройств.
struct NetworkView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @AppStorage(SettingsKey.showsInspector) private var showsInspector = true

    var body: some View {
        VStack(spacing: 0) {
            progressBar
            if let problem = model.historyProblem {
                banner(Text(verbatim: problem.text), systemImage: "externaldrive.badge.exclamationmark") {}
            }
            // Скан портов, оставленный идти в фоне: его экран сейчас не виден.
            if let scan = model.portScan, scan.isRunning, model.portsDeviceID != scan.deviceId || !showsInspector {
                PortScanBanner(scan: scan) {
                    showsInspector = true
                    model.showPortScan()
                }
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .bottom) { NoticeView() }
        .navigationTitle(Text(verbatim: title))
        .navigationSubtitle(Text(verbatim: subtitle))
        .toolbar { toolbar }
        .task(id: model.shownNetworkID) { await model.observeShownNetwork() }
        .modifier(ScanPromptAlert())
    }

    private var title: String {
        let network = model.shownSnapshot?.network ?? model.network(model.shownNetworkID)
        return model.shownInterface?.networkTitle(in: network) ?? network?.title ?? String(localized: "Сканер сети")
    }

    private var subtitle: String {
        if let scan = model.displayedScan { return scan.subtitle }
        if model.shownNetworkID != nil { return model.shownSnapshot?.subtitle ?? "" }
        return model.shownInterface?.networkSubtitle ?? ""
    }

    /// Сеть, в которой Mac сейчас не находится, сканировать нельзя — кнопки нет.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if model.displayedScan?.isRunning == true {
                Button("Остановить", systemImage: "stop.fill") { model.cancelOperation() }
                    .disabled(model.scan?.cancelRequested == true)
                    .help("Остановить сканирование. Найденные устройства останутся в списке.")
            } else if model.shownInterface != nil {
                Button("Сканировать сеть", systemImage: "arrow.clockwise", action: { model.requestScan() })
                    .disabled(!model.canRequestScan)
                    .help("Найти устройства в сети")
            }
        }
    }

    /// Место занято всегда, чтобы список не прыгал.
    private var progressBar: some View {
        Group {
            if let scan = model.displayedScan, scan.isRunning {
                if let progress = scan.progress, progress.total > 0 {
                    ProgressView(value: Double(progress.completed), total: Double(progress.total))
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            } else {
                Color.clear
            }
        }
        .frame(height: 6)
        .padding(.horizontal, 12)
    }

    // MARK: - Содержимое

    @ViewBuilder private var content: some View {
        if model.shownNetworkID != nil {
            if let snapshot = model.shownSnapshot {
                networkContent(snapshot)
            } else {
                // Сеть читается из базы доли секунды: индикатор только мигнул бы.
                Color.clear
            }
        } else if model.networks == nil {
            ProgressView()
        } else {
            unknownNetworkContent
        }
    }

    /// Сеть из истории, в том числе текущая.
    @ViewBuilder private func networkContent(_ snapshot: NetworkSnapshot) -> some View {
        if let failure = model.displayedScan?.failure, snapshot.items.isEmpty, model.shownInterface != nil {
            failureContent(failure)
        } else {
            VStack(spacing: 0) {
                if model.displayedScan?.failure == .localNetworkDenied {
                    banner(Text("Нет доступа к локальной сети"), systemImage: "lock.shield") {
                        Button("Открыть настройки") { openURL(SystemSettings.localNetwork) }
                    }
                }
                // Сеть пропала, пока её смотрели: список остаётся на виду.
                if model.sidebarItem == .current, model.shownInterface == nil {
                    banner(
                        Text("Mac не подключён к этой сети. Показан последний результат."), systemImage: "network.slash"
                    ) {
                        if case .disconnected = model.resolution {
                            Button("Выбирать автоматически") { model.selection = .automatic }
                        }
                    }
                }
                DeviceListView(snapshot: snapshot, current: model.shownInterface)
            }
        }
    }

    /// Сети ещё нет в истории, или Mac не подключён ни к какой.
    @ViewBuilder private var unknownNetworkContent: some View {
        switch model.resolution {
        case let .ready(interface):
            if let failure = model.displayedScan?.failure {
                failureContent(failure)
            } else if model.displayedScan?.isRunning == true {
                DeviceListView(snapshot: nil, current: interface)
            } else {
                ContentUnavailableView {
                    Label("Сеть ещё не сканировалась", systemImage: "dot.radiowaves.left.and.right")
                } actions: {
                    Button("Сканировать сеть", action: { model.requestScan() })
                        .disabled(!model.canRequestScan)
                }
            }
        case let .disconnected(name, title):
            ContentUnavailableView {
                Label("Интерфейс «\(title)» (\(name)) отключён", systemImage: "cable.connector.slash")
            } description: {
                Text("Подключите его снова или выберите другой.")
            } actions: {
                Button("Выбирать автоматически") { model.selection = .automatic }
            }
        case .noNetwork:
            ContentUnavailableView {
                Label("Нет подключения к сети", systemImage: "network.slash")
            } description: {
                Text(hasOtherInterfaces
                    ? "Подключите Mac к Wi-Fi или кабелю либо выберите другой интерфейс слева."
                    : "Подключите Mac к Wi-Fi или кабелю.")
            }
        case nil:
            ProgressView()
        }
    }

    @ViewBuilder private func failureContent(_ failure: ScanFailure) -> some View {
        if failure == .localNetworkDenied {
            accessDenied
        } else {
            ContentUnavailableView {
                Label("Сканирование не удалось", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: failure.text)
            } actions: {
                Button("Сканировать снова", action: { model.requestScan() })
                    .disabled(!model.canRequestScan)
            }
        }
    }

    private var accessDenied: some View {
        ContentUnavailableView {
            Label("Нет доступа к локальной сети", systemImage: "lock.shield")
        } description: {
            Text("Если macOS показала запрос, нажмите «Разрешить». Если запроса нет, включите «Сканер сети» в настройках: «Конфиденциальность и безопасность» → «Локальная сеть». Сканирование начнётся само.")
            Text("Доступ может закрывать и VPN-клиент.")
        } actions: {
            Button("Открыть настройки") { openURL(SystemSettings.localNetwork) }
        }
    }

    private func banner(
        _ text: Text,
        systemImage: String,
        @ViewBuilder action: () -> some View
    ) -> some View {
        HStack {
            Label { text } icon: { Image(systemName: systemImage) }
            Spacer()
            action()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.yellow.opacity(0.15))
    }

    private var hasOtherInterfaces: Bool {
        model.interfaces?.contains(where: \.supportsARP) == true
    }
}

/// Вопрос или объяснение перед сканом: большая подсеть, идущий ping.
private struct ScanPromptAlert: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.alert(title, isPresented: isPresented, presenting: model.scanPrompt) { prompt in
            switch prompt {
            case let .largeSubnet(_, mode):
                Button("Продолжить") { model.startScan(mode) }
                Button("Отмена", role: .cancel) {}
            case .busy:
                Button("Отменить текущую") { model.cancelOperation() }
                Button("Закрыть", role: .cancel) {}
            }
        } message: { prompt in
            switch prompt {
            case let .largeSubnet(hostCount, _):
                Text("В подсети \(hostCount) адресов. Сканирование займёт больше времени и создаст больше трафика. Продолжить?")
            case let .busy(operation):
                Text(verbatim: operation.busyText)
            }
        }
    }

    private var title: LocalizedStringKey {
        if case .busy = model.scanPrompt { "Сканирование не начато" } else { "Большая подсеть" }
    }

    private var isPresented: Binding<Bool> {
        Binding(get: { model.scanPrompt != nil }, set: { if !$0 { model.scanPrompt = nil } })
    }
}

/// Короткое сообщение об отмене или ошибке. Само исчезает и больше не появляется.
private struct NoticeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            if let notice = model.notice {
                Text(verbatim: notice.text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: .capsule)
                    .shadow(radius: 4, y: 1)
                    .padding(16)
                    .onTapGesture { model.notice = nil }
                    .transition(.opacity)
                    .task(id: notice.id) {
                        try? await Task.sleep(for: .seconds(notice.seconds))
                        if !Task.isCancelled, model.notice == notice { model.notice = nil }
                    }
            }
        }
        .animation(.default, value: model.notice)
    }
}
