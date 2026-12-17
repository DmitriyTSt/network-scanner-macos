import ScannerCore
import ScannerData
import SwiftUI

/// Экран портов в правой панели вместо карточки. Перенос `ui/PortsScreen.kt` и `PortsUi.kt`.
struct PortsView: View {
    let item: DeviceItem
    let network: NetworkRecord
    /// `nil` первые доли секунды, пока сведения читаются.
    let details: DeviceDetails?

    @Environment(AppModel.self) private var model
    @State private var kind = PortProfile.Kind.popular
    @State private var fromText = "1"
    @State private var toText = "1024"
    @State private var confirmsAll = false

    /// Скан этого устройства, идущий или прошедший в этом запуске.
    private var live: PortScanState? { model.portScan(of: item.id) }
    private var isRunning: Bool { live?.isRunning == true }

    private var range: PortProfile? {
        guard let from = Int(fromText.trimmingCharacters(in: .whitespaces)),
              let to = Int(toText.trimmingCharacters(in: .whitespaces))
        else { return nil }
        return PortProfile.range(from, to)
    }

    private var profile: PortProfile? {
        switch kind {
        case .popular: .popular
        case .range: range
        case .all: .all
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form {
                controls
                if let live, live.isRunning { progress(live) }
                openPorts
                LastPortScanSection(last: details?.lastPortScan, noOpenPorts: details?.ports.isEmpty == true)
            }
            .formStyle(.grouped)
        }
        .alert("Проверить все 65 535 портов?", isPresented: $confirmsAll) {
            Button("Начать") { model.startPortScan(.all) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Проверка займёт около 5 минут, если устройство молча отбрасывает подключения, — так делают большинство роутеров и NAS. Её можно отменить в любой момент или оставить идти в фоне.")
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button("Назад", systemImage: "chevron.left") { model.closePorts() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Вернуться к карточке устройства")
            VStack(alignment: .leading, spacing: 0) {
                Text("TCP-порты").font(.headline)
                Text(verbatim: "\(item.title) · \(item.device.currentIp)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Запуск

    private var controls: some View {
        let isReachable = model.shownInterface != nil
        let blocker = isRunning || !isReachable ? nil : model.operation
        return Section {
            Picker("Порты", selection: $kind) {
                ForEach(PortProfile.Kind.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(isRunning)
            Text(verbatim: kind.hint)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if kind == .range {
                TextField("С порта", text: $fromText).monospacedDigit().disabled(isRunning)
                TextField("По порт", text: $toText).monospacedDigit().disabled(isRunning)
                if range == nil {
                    Text("Порты — числа от 1 до 65535, начало не больше конца.")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            if !isReachable {
                Text("Сканирование портов доступно, когда Mac подключён к сети «\(network.title)».")
            } else if let blocker {
                Text(verbatim: blocker.busyText)
                Button("Отменить текущую") { model.cancelOperation() }
            }
            HStack {
                if isRunning {
                    Button(live?.cancelRequested == true ? "Отмена…" : "Отмена") { model.cancelOperation() }
                        .disabled(live?.cancelRequested == true)
                    ProgressView().controlSize(.small)
                } else {
                    Button("Сканировать") { start() }
                        .disabled(!isReachable || blocker != nil || profile == nil)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .frame(minHeight: 22)
        }
    }

    private func start() {
        guard let profile else { return }
        if profile == .all { confirmsAll = true } else { model.startPortScan(profile) }
    }

    private func progress(_ live: PortScanState) -> some View {
        Section {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(verbatim: live.progressText(at: context.date)).monospacedDigit()
            }
            if let progress = live.progress, progress.total > 0 {
                ProgressView(value: Double(progress.completed), total: Double(progress.total))
            } else {
                ProgressView().progressViewStyle(.linear)
            }
        }
    }

    // MARK: - Открытые порты

    @ViewBuilder private var openPorts: some View {
        if let ports = details?.ports, !ports.isEmpty {
            Section {
                ForEach(ports) { port in
                    PortRow(port: port, ip: item.device.currentIp) { model.open(port, of: item) }
                }
            } header: {
                Text("Открытые порты · \(ports.count)")
            } footer: {
                Text("Сервис определён по номеру порта и ответу HTTP/TLS — это предположение.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Итог последней проверки: когда, что проверялось, счётчики и полнота (`LastPortScan`).
struct LastPortScanSection: View {
    let last: PortScanRecord?
    let noOpenPorts: Bool

    var body: some View {
        Section {
            if let last {
                if last.status != .running { summary(last) }
            } else {
                hint("Порты ещё не проверялись.")
            }
        }
    }

    @ViewBuilder private func summary(_ last: PortScanRecord) -> some View {
        Text("Последняя проверка: \(last.what), \(HistoryTime.text(last.startedAt))")
            .font(.callout)
            .foregroundStyle(.secondary)
        // Счётчики есть только у завершённой и отменённой проверки.
        if let closed = last.closedCount {
            let summary = String(localized: "Открыто \(PortText.number(last.openCount ?? 0)) · закрыто \(PortText.number(closed)) · не ответили \(PortText.number(last.timeouts ?? 0))")
            let errors = last.errors ?? 0
            Text(verbatim: errors > 0 ? String(localized: "\(summary) · ошибок \(PortText.number(errors))") : summary)
                .fontWeight(.medium)
                .monospacedDigit()
        }
        let checked = last.checked
        if last.status == .done, noOpenPorts, let checked, checked > 0, last.timeouts != checked {
            Text("Открытых портов не найдено.")
        }
        switch last.status {
        case .cancelled:
            Text("Проверка остановлена: проверено \(PortText.number(checked ?? 0)) из \(PortText.number(last.total)) портов. Открытые порты прошлых проверок сохранены.")
                .font(.callout)
        case .failed:
            let reason = last.failureText
            Group {
                if let checked {
                    Text("Проверка прервана (\(reason)): проверено \(PortText.number(checked)) из \(PortText.number(last.total)) портов. Открытые порты прошлых проверок сохранены.")
                } else {
                    Text("Проверка прервана (\(reason)). Открытые порты прошлых проверок сохранены.")
                }
            }
            .font(.callout)
            .foregroundStyle(.red)
        case .done, .running:
            EmptyView()
        }
        let timeouts = last.timeouts ?? 0
        if let checked, checked > 0, timeouts == checked {
            hint("Устройство не ответило ни на один порт: возможно, оно в режиме ожидания или отбрасывает подключения.")
        } else if timeouts > 0 {
            hint("«Не ответили» — нет ответа за 0,6 с. Это не доказывает защиту файрволом: пакет мог потеряться, а устройство — спать.")
        }
    }

    private func hint(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private extension PortScanRecord {
    /// Причина в скобках: со строчной буквы и без точки.
    var failureText: String {
        var text = failureCode.flatMap(ScanFailure.init(rawValue:))?.text
            ?? (failureCode == "INTERRUPTED" ? String(localized: "приложение закрылось") : failureCode ?? "")
        if text.hasSuffix(".") { text.removeLast() }
        return text.prefix(1).lowercased() + text.dropFirst()
    }
}
