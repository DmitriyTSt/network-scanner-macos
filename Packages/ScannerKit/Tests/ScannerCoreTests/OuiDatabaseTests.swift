import Foundation
import Testing
@testable import ScannerCore

/// Перенос `OuiDatabaseTest.kt`.
struct OuiDatabaseTests {
    private let database = OuiDatabase {
        Data("""
            600194\tEspressif Inc.
            3C22FB\tApple, Inc.
            70B3D5\tIEEE Registration Authority
            70B3D5123\tTiny Vendor
            1C21D19\tMedium Vendor
            1C21D1\tIEEE Registration Authority
            garbage line
            ZZZZZZ\tBad
            AABB\tShort
            A0A0A0\t
            """.utf8)
    }

    private func vendor(_ mac: String, in database: OuiDatabase) -> String? {
        database.vendor(of: MacAddress(mac)!)
    }

    @Test func longestPrefixWins() {
        #expect(vendor("60:01:94:aa:bb:cc", in: database) == "Espressif Inc.")
        #expect(vendor("70:b3:d5:12:3f:00", in: database) == "Tiny Vendor")
        #expect(vendor("70:b3:d5:99:00:00", in: database) == "IEEE Registration Authority")
        #expect(vendor("1c:21:d1:9a:bc:de", in: database) == "Medium Vendor")
    }

    @Test func randomMacHasNoVendor() {
        // 3e: бит locally administered установлен, хотя 3C22FB есть в базе.
        #expect(vendor("3e:22:fb:00:00:01", in: database) == nil)
        #expect(vendor("3c:22:fb:00:00:01", in: database) == "Apple, Inc.")
    }

    @Test func unknownVendor() {
        #expect(vendor("00:00:00:00:00:01", in: database) == nil)
        #expect(vendor("a0:a0:a0:00:00:01", in: database) == nil)
        #expect(database.vendor(of: nil) == nil)
    }

    @Test func missingFileDoesNotCrash() {
        let broken = OuiDatabase { throw CocoaError(.fileNoSuchFile) }
        #expect(vendor("60:01:94:aa:bb:cc", in: broken) == nil)
    }

    /// Настоящий файл из ресурсов: все строки прочитаны.
    @Test func bundledRegistry() throws {
        #expect(vendor("60:01:94:aa:bb:cc", in: .standard) == "Espressif Inc.")
        let url = try #require(OuiDatabase.registryURL)
        let data = try Data(contentsOf: url)
        let elapsed = ContinuousClock().measure { #expect(OuiTable(tsv: data).count == 54_275) }
        print("OUI:", elapsed)
    }
}
