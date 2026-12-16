import ScannerCore
import SwiftUI

/// Средняя колонка: состояние сети, ход скана и список устройств.
struct NetworkView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var confirmsLargeSubnet = false

    private static let localNetworkSettings = URL(
        string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_LocalNetwork"
    )!

    var body: some View {
        VStack(spacing: 0) {
            progressBar
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .bottom) { NoticeView() }
        .navigationTitle(Text(verbatim: shownInterface?.networkTitle ?? String(localized: "Сканер сети")))
        .navigationSubtitle(Text(verbatim: model.displayedScan?.subtitle ?? shownInterface?.networkSubtitle ?? ""))
        .toolbar { toolbar }
        .alert("Большая подсеть", isPresented: $confirmsLargeSubnet) {
            Button("Продолжить") { model.startScan() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("В подсети \(model.currentInterface?.subnet?.hostCount ?? 0) адресов. Сканирование займёт больше времени и создаст больше трафика. Продолжить?")
        }
    }

    private var shownInterface: NetworkInterface? {
        model.currentInterface ?? model.displayedScan?.interface
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if model.isBusy {
                Button("Остановить", systemImage: "stop.fill") { model.cancelOperation() }
                    .disabled(model.scan?.cancelRequested == true)
                    .help("Остановить сканирование. Найденные устройства останутся в списке.")
            } else {
                Button("Сканировать сеть", systemImage: "arrow.clockwise", action: scan)
                    .disabled(model.currentInterface == nil)
                    .help("Найти устройства в сети")
            }
        }
    }

    private func scan() {
        guard let interface = model.currentInterface else { return }
        if ScanLimits.needsConfirmation(for: interface) {
            confirmsLargeSubnet = true
        } else {
            model.startScan()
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
        switch model.resolution {
        case let .ready(interface):
            if let scan = model.displayedScan {
                scanContent(scan, interface: interface)
            } else {
                ContentUnavailableView {
                    Label("Сеть ещё не сканировалась", systemImage: "dot.radiowaves.left.and.right")
                } actions: {
                    Button("Сканировать сеть", action: scan)
                        .disabled(model.isBusy)
                }
            }
        case let .disconnected(name, title):
            offlineContent {
                ContentUnavailableView {
                    Label("Интерфейс «\(title)» (\(name)) отключён", systemImage: "cable.connector.slash")
                } description: {
                    Text("Подключите его снова или выберите другой.")
                } actions: {
                    Button("Выбирать автоматически") { model.selection = .automatic }
                }
            }
        case .noNetwork:
            offlineContent {
                ContentUnavailableView {
                    Label("Нет подключения к сети", systemImage: "network.slash")
                } description: {
                    Text(hasOtherInterfaces
                        ? "Подключите Mac к Wi-Fi или кабелю либо выберите другой интерфейс слева."
                        : "Подключите Mac к Wi-Fi или кабелю.")
                }
            }
        case nil:
            ProgressView()
        }
    }

    @ViewBuilder private func scanContent(_ scan: ScanState, interface: NetworkInterface) -> some View {
        if let failure = scan.failure, scan.devices.isEmpty {
            if failure == .localNetworkDenied {
                accessDenied
            } else {
                ContentUnavailableView {
                    Label("Сканирование не удалось", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: failure.text)
                } actions: {
                    Button("Сканировать снова", action: self.scan)
                }
            }
        } else {
            VStack(spacing: 0) {
                if scan.failure == .localNetworkDenied {
                    banner("Нет доступа к локальной сети", systemImage: "lock.shield") {
                        Button("Открыть настройки") { openURL(Self.localNetworkSettings) }
                    }
                }
                DeviceListView(scan: scan, current: interface)
            }
        }
    }

    /// Сеть пропала: найденное до этого остаётся на виду.
    @ViewBuilder private func offlineContent(@ViewBuilder placeholder: () -> some View) -> some View {
        if let scan = model.displayedScan {
            VStack(spacing: 0) {
                banner("Mac не подключён к этой сети. Показан последний результат.", systemImage: "network.slash") {
                    if case .disconnected = model.resolution {
                        Button("Выбирать автоматически") { model.selection = .automatic }
                    }
                }
                DeviceListView(scan: scan, current: nil)
            }
        } else {
            placeholder()
        }
    }

    private var accessDenied: some View {
        ContentUnavailableView {
            Label("Нет доступа к локальной сети", systemImage: "lock.shield")
        } description: {
            Text("Если macOS показала запрос, нажмите «Разрешить». Если запроса нет, включите «Сканер сети» в настройках: «Конфиденциальность и безопасность» → «Локальная сеть». Сканирование начнётся само.")
            Text("Доступ может закрывать и VPN-клиент.")
        } actions: {
            Button("Открыть настройки") { openURL(Self.localNetworkSettings) }
        }
    }

    private func banner(
        _ text: LocalizedStringKey,
        systemImage: String,
        @ViewBuilder action: () -> some View
    ) -> some View {
        HStack {
            Label(text, systemImage: systemImage)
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

/// Короткое сообщение об отмене или ошибке. Само исчезает и больше не появляется.
private struct NoticeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            if let notice = model.notice {
                Text(verbatim: notice.outcome.noticeText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: .capsule)
                    .shadow(radius: 4, y: 1)
                    .padding(16)
                    .onTapGesture { model.notice = nil }
                    .transition(.opacity)
                    .task(id: notice.id) {
                        try? await Task.sleep(for: .seconds(notice.outcome == .cancelled ? 4 : 8))
                        if !Task.isCancelled, model.notice == notice { model.notice = nil }
                    }
            }
        }
        .animation(.default, value: model.notice)
    }
}
