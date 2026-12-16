/// Адреса хранятся строкой, как в базе Android-проекта.
extension IPv4Address: Codable {
    public init(from decoder: any Decoder) throws {
        self = try decodeAddress(from: decoder) { IPv4Address($0) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

extension MacAddress: Codable {
    public init(from decoder: any Decoder) throws {
        self = try decodeAddress(from: decoder) { MacAddress($0) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

private func decodeAddress<T>(from decoder: any Decoder, parse: (String) -> T?) throws -> T {
    let container = try decoder.singleValueContainer()
    guard let value = parse(try container.decode(String.self)) else {
        // Само значение в ошибку не попадает: она может оказаться в журнале.
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Некорректный адрес")
    }
    return value
}
