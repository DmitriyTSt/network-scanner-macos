import Foundation
import ScannerCore
import Security

/// Поля сертификата для карточки порта: CN и O субъекта, CN издателя, срок, SAN. Разбирает система
/// (`tls_cert.cpp` прошивки не переносится).
enum TlsCertificate {
    private static let commonName = "2.5.4.3"
    private static let organization = "2.5.4.10"

    static func details(der: Data) -> PortDetails? {
        SecCertificateCreateWithData(nil, der as CFData).flatMap(details)
    }

    static func details(_ certificate: SecCertificate) -> PortDetails? {
        let keys = [kSecOIDX509V1SubjectName, kSecOIDX509V1IssuerName, kSecOIDX509V1ValidityNotAfter, kSecOIDSubjectAltName]
        guard let values = SecCertificateCopyValues(certificate, keys as CFArray, nil) as? [String: Any] else { return nil }

        func property(_ key: CFString) -> Any? {
            (values[key as String] as? [String: Any])?[kSecPropertyKeyValue as String]
        }

        let subject = property(kSecOIDX509V1SubjectName) as? [[String: Any]] ?? []
        let issuer = property(kSecOIDX509V1IssuerName) as? [[String: Any]] ?? []
        return PortDetails.tls(
            subject: field(commonName, in: subject),
            org: field(organization, in: subject),
            issuer: field(commonName, in: issuer),
            notAfter: date(property(kSecOIDX509V1ValidityNotAfter)),
            san: alternativeNames(property(kSecOIDSubjectAltName) as? [[String: Any]] ?? []),
            selfSigned: isSelfSigned(certificate)
        )
    }

    /// Первое значение атрибута имени: CN, O.
    private static func field(_ oid: String, in name: [[String: Any]]) -> String? {
        name.first { $0[kSecPropertyKeyLabel as String] as? String == oid }?[kSecPropertyKeyValue as String] as? String
    }

    /// «2036-11-17» по UTC, как в прошивке.
    private static func date(_ value: Any?) -> String? {
        let seconds: Double? = switch value {
        case let number as NSNumber: number.doubleValue
        case let date as Date: date.timeIntervalSinceReferenceDate
        default: nil
        }
        guard let seconds else { return nil }
        let components = Calendar(identifier: .gregorian).dateComponents(
            in: TimeZone(identifier: "UTC")!, from: Date(timeIntervalSinceReferenceDate: seconds)
        )
        guard let year = components.year, let month = components.month, let day = components.day else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// DNS-имена и IP-адреса из SAN в порядке сертификата. Система добавляет ещё признак «Critical».
    private static func alternativeNames(_ entries: [[String: Any]]) -> [String] {
        entries.compactMap { entry in
            guard entry[kSecPropertyKeyLabel as String] as? String != "Critical" else { return nil }
            return switch entry[kSecPropertyKeyValue as String] {
            case let text as String: text
            case let data as Data where data.count == 4: data.map(String.init).joined(separator: ".")
            default: nil
            }
        }
    }

    private static func isSelfSigned(_ certificate: SecCertificate) -> Bool {
        guard let subject = SecCertificateCopyNormalizedSubjectSequence(certificate),
              let issuer = SecCertificateCopyNormalizedIssuerSequence(certificate)
        else { return false }
        return (subject as Data) == (issuer as Data)
    }
}
