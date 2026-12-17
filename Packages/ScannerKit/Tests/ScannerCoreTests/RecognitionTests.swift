import Foundation
@testable import ScannerCore
import Testing

/// Перенос `RecognitionTest` из Android-проекта.
struct RecognitionTests {
    private let recognizer = Recognizer.standard

    private final class Clock: @unchecked Sendable {
        var t: Int64 = 0
        func tick() -> Int64 {
            t += 1
            return t
        }
    }

    private let clock = Clock()

    private func name(_ source: InfoSource, _ kind: NameKind, _ value: String) -> DeviceNameRecord {
        DeviceNameRecord(
            deviceId: 1, source: source.rawValue, kind: kind.rawValue, value: value,
            firstSeenAt: clock.tick(), lastSeenAt: clock.tick()
        )
    }

    private func attr(_ source: InfoSource, _ key: AttrKey, _ value: String) -> DeviceAttrRecord {
        DeviceAttrRecord(deviceId: 1, source: source.rawValue, key: key.rawValue, value: value, lastSeenAt: clock.tick())
    }

    private func service(_ type: String) -> DeviceServiceRecord {
        DeviceServiceRecord(deviceId: 1, source: "mdns", type: type, name: "x", port: nil, lastSeenAt: clock.tick())
    }

    @Test func rulesFileParsesAndEveryRuleHasAKnownType() {
        let rules = recognizer.rules.rules
        #expect(!rules.isEmpty)
        for rule in rules {
            #expect(DeviceType(rawValue: rule.type) != nil, "\(rule.id): \(rule.type)")
        }
        #expect(Set(rules.map(\.id)).count == rules.count)
    }

    @Test func everyPatternCompiles() throws {
        let rules = recognizer.rules.rules
        for pattern in rules.flatMap(\.patterns) {
            #expect((try? NSRegularExpressionCheck.compile(pattern)) == true, "\(pattern)")
        }
    }

    @Test func routerByGatewayAndUpnpIgd() {
        let r = recognizer.recognize(DeviceFacts(
            isGateway: true,
            attrs: [attr(.upnp, .deviceType, "urn:schemas-upnp-org:device:InternetGatewayDevice:1")]
        ))
        #expect(r.type == "ROUTER")
        #expect(r.confidence == .high)
        #expect(r.reasons.count == 3)
        #expect(recognizer.recognize(DeviceFacts(isGateway: true)).confidence == .medium)
    }

    @Test func appleModels() {
        func type(_ model: String) -> String? {
            recognizer.recognize(DeviceFacts(attrs: [attr(.mdns, .model, model)])).type
        }
        #expect(type("MacBookPro16,1") == "LAPTOP")
        #expect(type("iPhone14,5") == "PHONE")
        #expect(type("AppleTV11,1") == "TV")
        #expect(type("Macmini9,1") == "COMPUTER")
        #expect(recognizer.recognize(DeviceFacts(attrs: [attr(.mdns, .model, "MacBookPro16,1")])).model == "MacBookPro16,1")
    }

    /// `ports and web probes are hints` из `EnrichmentTest` Android.
    @Test func portsAndWebProbesAreHints() {
        func facts(vendor: String? = nil, attrs: [DeviceAttrRecord] = [], ports: [(Int, [String])]) -> DeviceFacts {
            DeviceFacts(vendor: vendor, attrs: attrs, openPorts: Set(ports.map(\.0)), webTexts: ports.flatMap(\.1))
        }
        // Только порт печати — принтер со средней уверенностью.
        let printer = recognizer.recognize(facts(ports: [(9100, [])]))
        #expect(printer.type == "PRINTER")
        #expect(printer.confidence == .medium)
        // Веб-интерфейс Synology — NAS с высокой.
        let nas = recognizer.recognize(facts(ports: [(5000, ["nginx", "HOME-NAS - Synology NAS"]), (22, [])]))
        #expect(nas.type == "NAS")
        #expect(nas.confidence == .high)
        #expect(recognizer.recognize(facts(ports: [(5001, ["Synology Inc."])])).type == "NAS")
        // SSH сам по себе — слабая подсказка, а Raspberry Pi с Home Assistant остаётся компьютером.
        #expect(recognizer.recognize(facts(ports: [(22, [])])).confidence == .low)
        let rpi = recognizer.recognize(facts(vendor: "Raspberry Pi Trading Ltd", ports: [(22, []), (8123, [])]))
        #expect(rpi.type == "COMPUTER")
        // Порт сам не перебивает сильный признак: Mac с AirPlay остаётся ноутбуком.
        let mac = recognizer.recognize(facts(attrs: [attr(.mdns, .model, "MacBookPro16,1")], ports: [(7000, ["AirTunes/960.13.1"])]))
        #expect(mac.type == "LAPTOP")
    }

    @Test func synologyNasWinsOverWindowsLikeSignals() {
        let r = recognizer.recognize(DeviceFacts(
            vendor: "Synology Incorporated",
            names: [name(.netbios, .netbios, "HOME-NAS")],
            attrs: [
                attr(.wsd, .wsdTypes, "wsdp:Device pub:Computer"),
                attr(.upnp, .model, "DS224+"),
                attr(.upnp, .modelNumber, "DS224+ 7.3-86009"),
            ]
        ))
        #expect(r.type == "NAS")
        #expect(r.model == "DS224+")
    }

    @Test func yandexRaspberryAndroidWindowsTvPrinter() {
        let yandex = recognizer.recognize(DeviceFacts(
            names: [name(.mdns, .hostname, "yandexmicro-LP00")], services: [service("_yandexio._tcp")]
        ))
        #expect(yandex.type == "SMART_HOME")
        #expect(yandex.model == "Яндекс Станция Мини")
        let rpi = recognizer.recognize(DeviceFacts(vendor: "Raspberry Pi Trading Ltd", services: [service("_workstation._tcp")]))
        #expect(rpi.type == "COMPUTER")
        #expect(rpi.model == "Raspberry Pi")
        #expect(recognizer.recognize(DeviceFacts(names: [name(.mdns, .hostname, "Android_X7Q2LRCJ")])).type == "PHONE")
        #expect(recognizer.recognize(DeviceFacts(attrs: [attr(.ssdp, .server, "Windows/10.0.19045 UPnP/1.0")])).type == "COMPUTER")
        let tv = recognizer.recognize(DeviceFacts(attrs: [
            attr(.upnp, .deviceType, "urn:schemas-upnp-org:device:MediaRenderer:1"),
            attr(.upnp, .manufacturer, "Samsung Electronics"),
        ]))
        #expect(tv.type == "TV")
        #expect(tv.confidence == .high)
        #expect(recognizer.recognize(DeviceFacts(services: [service("_ipp._tcp")])).type == "PRINTER")
    }

    @Test func samsungTvsFromRealScan() {
        let small = recognizer.recognize(DeviceFacts(attrs: [
            attr(.upnp, .manufacturer, "Samsung Electronics"),
            attr(.upnp, .model, "UE43N5000"),
            attr(.upnp, .modelNumber, "AllShare1.0"),
            attr(.upnp, .deviceType, "urn:samsung.com:device:ScreenSharing:1"),
        ]))
        #expect(small.type == "TV")
        #expect(small.confidence == .high)
        #expect(small.model == "UE43N5000")
        let big = recognizer.recognize(DeviceFacts(attrs: [
            attr(.upnp, .model, "UE55CU7100UXRU"),
            attr(.upnp, .modelNumber, "1.0"),
            attr(.upnp, .deviceType, "urn:dial-multiscreen-org:device:dialreceiver:1"),
        ]))
        #expect(big.type == "TV")
        #expect(big.model == "UE55CU7100UXRU")
        let router = recognizer.recognize(DeviceFacts(attrs: [
            attr(.upnp, .model, "ASUS Wireless Router"), attr(.upnp, .modelNumber, "RT-AX58U"),
        ]))
        #expect(router.model == "RT-AX58U")
    }

    @Test func nothingKnownGivesNoType() {
        let r = recognizer.recognize(DeviceFacts(vendor: "Unknown Corp"))
        #expect(r.type == nil)
        #expect(r.confidence == nil)
        #expect(r.reasons.isEmpty)
    }

    @Test func confidentTypeNeedsMediumOrHigh() {
        #expect(Recognition(type: "TV", model: nil, confidence: .low, reasons: []).confidentType == nil)
        #expect(Recognition(type: "TV", model: nil, confidence: .medium, reasons: []).confidentType == .tv)
        #expect(Recognition(type: "BOAT", model: nil, confidence: .high, reasons: []).confidentType == nil)
    }
}

private enum NSRegularExpressionCheck {
    static func compile(_ pattern: String) throws -> Bool {
        _ = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        return true
    }
}
