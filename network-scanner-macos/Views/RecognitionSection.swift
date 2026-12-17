import ScannerCore
import ScannerData
import SwiftUI

/// Блок «Распознавание»: тип пользователя, автоматический тип с уверенностью, модель и признаки.
/// Перенос `RecognitionCard` из `ui/DeviceScreen.kt`.
struct RecognitionSection: View {
    let item: DeviceItem

    var body: some View {
        let recognition = item.recognition
        let userType = item.device.deviceType
        Section("Распознавание") {
            if let userType {
                Text("Тип задан вами: \(userType.title)")
                    .fontWeight(.medium)
            }
            if let autoType = recognition?.deviceType, let confidence = recognition?.confidence {
                let phrase = "\(autoType.phrase(confidence)) · \(confidence.text)"
                if userType != nil {
                    Text("Автоматически: \(phrase)")
                        .foregroundStyle(.secondary)
                } else {
                    Text(verbatim: phrase)
                        .fontWeight(.medium)
                }
            } else if userType == nil {
                Text("Тип не распознан: устройство не сообщило достаточно сведений.")
                    .foregroundStyle(.secondary)
            }
            if let model = recognition?.model {
                Text("Модель: \(model)")
                    .textSelection(.enabled)
            }
            if let reasons = recognition?.reasons, !reasons.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Признаки:")
                        .foregroundStyle(.secondary)
                    ForEach(reasons, id: \.self) { reason in
                        Text(verbatim: "• \(reason)")
                            .font(.callout)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }
}

extension Confidence {
    var text: String {
        switch self {
        case .high: String(localized: "высокая уверенность")
        case .medium: String(localized: "средняя уверенность")
        case .low: String(localized: "низкая уверенность")
        }
    }
}

extension DeviceType {
    /// Осторожная формулировка: «Вероятно, телевизор» при средней уверенности, «Возможно, …» при низкой.
    func phrase(_ confidence: Confidence) -> String {
        // Аббревиатуру («NAS») не переводим в строчные.
        let lowered = title == title.uppercased() ? title : title.lowercased()
        return switch confidence {
        case .high: title
        case .medium: String(localized: "Вероятно, \(lowered)")
        case .low: String(localized: "Возможно, \(lowered)")
        }
    }
}
