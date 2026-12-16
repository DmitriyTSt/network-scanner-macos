import Foundation
import Synchronization

/// Производители по первым цифрам MAC: локальная копия реестров IEEE (`oui.tsv` из Android-проекта).
///
/// Файл читается при первом запросе. Это десятки миллисекунд, поэтому первый запрос нельзя делать с главного потока.
public final class OuiDatabase: Sendable {
    public static let standard = OuiDatabase {
        guard let registryURL else { throw CocoaError(.fileNoSuchFile) }
        return try Data(contentsOf: registryURL)
    }

    static var registryURL: URL? { Bundle.module.url(forResource: "oui", withExtension: "tsv") }

    private let load: @Sendable () throws -> Data
    private let table = Mutex<OuiTable?>(nil)

    init(load: @escaping @Sendable () throws -> Data) {
        self.load = load
    }

    /// `nil` у случайного MAC: производителя в нём нет.
    public func vendor(of mac: MacAddress?) -> String? {
        guard let mac, !mac.isRandom else { return nil }
        return table.withLock { table in
            // Без файла приложение работает: производитель просто не показывается.
            let loaded = table ?? (try? load()).map(OuiTable.init(tsv:)) ?? OuiTable(tsv: Data())
            table = loaded
            return loaded.vendor(of: mac)
        }
    }
}

/// Строки `PREFIX\tVendor`, где PREFIX — 6, 7 или 9 шестнадцатеричных цифр.
struct OuiTable: Sendable {
    private var byLength: [Int: [UInt64: String]] = [6: [:], 7: [:], 9: [:]]

    var count: Int { byLength.values.reduce(0) { $0 + $1.count } }

    init(tsv: Data) {
        var names: [String: String] = [:] // одна копия строки на производителя
        let text = String(decoding: tsv, as: UTF8.self)
        for line in text.utf8.split(separator: UInt8(ascii: "\n")) {
            guard let tab = line.firstIndex(of: UInt8(ascii: "\t")) else { continue }
            let prefix = line[..<tab]
            guard byLength[prefix.count] != nil, let key = Self.hex(prefix) else { continue }
            let vendor = String(Substring(line[line.index(after: tab)...])).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !vendor.isEmpty else { continue }
            let shared = names[vendor] ?? vendor
            names[vendor] = shared
            byLength[prefix.count]![key] = shared
        }
    }

    /// Поиск от длинного префикса к короткому: MA-S → MA-M → MA-L.
    func vendor(of mac: MacAddress) -> String? {
        for length in [9, 7, 6] {
            if let vendor = byLength[length]?[mac.rawValue >> UInt64(48 - length * 4)] { return vendor }
        }
        return nil
    }

    private static func hex(_ digits: some Sequence<UInt8>) -> UInt64? {
        var value: UInt64 = 0
        for digit in digits {
            guard let number = Character(UnicodeScalar(digit)).hexDigitValue else { return nil }
            value = value << 4 | UInt64(number)
        }
        return value
    }
}
