import SwiftUI

/// Объяснение перед системным диалогом геолокации.
struct LocationOfferView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi")
                .font(.system(size: 40))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Название сети Wi-Fi").font(.title2.bold())
            Text("Чтобы показать название сети Wi-Fi, macOS требует доступ к геолокации. Координаты приложение не запрашивает и не хранит.")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Не сейчас", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Показать название") {
                    dismiss()
                    model.location.request()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 380)
    }
}
