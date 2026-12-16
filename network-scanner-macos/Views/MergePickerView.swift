import ScannerCore
import ScannerData
import SwiftUI

/// Лист «Объединить с устройством».
struct MergePickerView: View {
    let item: DeviceItem
    /// Меняется, если идущий скан нашёл оба устройства.
    let candidates: [DeviceItem]

    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: Int64?
    @State private var merging: DeviceItem?

    private var selected: DeviceItem? { candidates.first { $0.id == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Объединить с устройством").font(.headline)
            if candidates.isEmpty {
                Text("Подходящих записей нет: все остальные устройства хотя бы раз были найдены в одном скане с этим.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                List(candidates, selection: $selectedID) { candidate in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: candidate.title).fontWeight(.medium)
                        Text(verbatim: subtitle(of: candidate))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.bordered)
                .frame(height: 260)
            }
            HStack {
                Spacer()
                Button("Отмена", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if !candidates.isEmpty {
                    Button("Объединить…") { merging = selected }
                        .keyboardShortcut(.defaultAction)
                        .disabled(selected == nil)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        // Вопрос открывается поверх листа: если сначала закрыть лист, macOS может его не показать.
        .mergeConfirmation(of: item, with: $merging) { dismiss() }
    }

    private func subtitle(of candidate: DeviceItem) -> String {
        [candidate.device.currentIp.description, candidate.device.mac?.description, HistoryTime.text(candidate.device.lastSeenAt)]
            .compactMap(\.self)
            .joined(separator: " · ")
    }
}

extension View {
    /// Подтверждение объединения `item` с устройством из `other`.
    func mergeConfirmation(
        of item: DeviceItem, with other: Binding<DeviceItem?>, onMerge: @escaping () -> Void = {}
    ) -> some View {
        modifier(MergeConfirmation(item: item, other: other, onMerge: onMerge))
    }
}

private struct MergeConfirmation: ViewModifier {
    let item: DeviceItem
    @Binding var other: DeviceItem?
    let onMerge: () -> Void

    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.alert(
            "Объединить записи?",
            isPresented: Binding(get: { other != nil }, set: { if !$0 { other = nil } }),
            presenting: other
        ) { other in
            Button("Объединить") {
                model.merge(item, with: other)
                onMerge()
            }
            Button("Отмена", role: .cancel) {}
        } message: { other in
            Text("«\(item.titleWithMac)» и «\(other.titleWithMac)» станут одним устройством. Останется более старая запись: её имя, тип и заметка важнее, пустые поля дополнятся из второй. История IP и MAC объединятся. Отменить это нельзя.")
        }
    }
}
