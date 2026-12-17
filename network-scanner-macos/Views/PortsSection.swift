import ScannerCore
import ScannerData
import SwiftUI

/// Блок «TCP-порты» в карточке: открытые порты, последняя проверка и переход к экрану портов (`PortsSummaryCard`).
struct PortsSection: View {
    let item: DeviceItem
    let details: DeviceDetails?

    @Environment(AppModel.self) private var model

    /// Сколько портов видно сразу, как на Android.
    private static let shown = 8

    var body: some View {
        Section("TCP-порты") {
            if let details {
                let ports = details.ports
                let last = details.lastPortScan.flatMap { $0.status == .running ? nil : $0 }
                if !ports.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(ports.prefix(Self.shown)) { port in
                            Button { model.open(port, of: item) } label: {
                                Text(verbatim: "\(port.port)").monospacedDigit()
                            }
                            .help(ServiceRules.standard.label(
                                port: UInt16(clamping: port.port), guess: port.serviceGuess, details: port.details
                            ) ?? String(localized: "Сервис не определён"))
                        }
                        if ports.count > Self.shown {
                            Button("+\(ports.count - Self.shown)") { model.openPorts() }
                        }
                    }
                } else if details.lastPortScan == nil {
                    Text("Порты ещё не проверялись.").foregroundStyle(.secondary)
                } else if last?.status == .done {
                    Text("Открытых портов не найдено.")
                }
                if let live = model.portScan(of: item.id), live.isRunning {
                    Text(verbatim: live.bannerText).foregroundStyle(.secondary)
                } else if let last {
                    Text("Последняя проверка: \(last.what), \(HistoryTime.text(last.startedAt))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Button("Подробнее…") { model.openPorts() }
        }
    }
}

/// Элементы в строку с переносом.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let extra = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if extra > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
