import ScannerCore
import ScannerData
import SwiftUI

/// Лист «Данные устройства»: имя, тип и заметка.
struct DeviceEditView: View {
    let item: DeviceItem

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var type: DeviceType?
    @State private var note: String

    init(item: DeviceItem) {
        self.item = item
        _name = State(initialValue: item.device.userName ?? "")
        _type = State(initialValue: item.device.deviceType)
        _note = State(initialValue: item.device.note ?? "")
    }

    var body: some View {
        Form {
            Section("Данные устройства") {
                TextField("Имя", text: $name)
                Picker("Тип", selection: $type) {
                    Label("Не задан", systemImage: DeviceType.unknownSymbolName).tag(DeviceType?.none)
                    Divider()
                    ForEach(DeviceType.allCases, id: \.self) { type in
                        Label { Text(verbatim: type.title) } icon: { Image(systemName: type.symbolName) }
                            .tag(DeviceType?.some(type))
                    }
                }
                TextField("Заметка", text: $note, axis: .vertical)
                    .lineLimit(2...6)
            }
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Отмена", role: .cancel) { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить") {
                    model.save(item, name: name, type: type, note: note)
                    dismiss()
                }
            }
        }
    }
}
