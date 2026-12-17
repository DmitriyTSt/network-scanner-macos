@testable import ScannerCore
import Testing

/// Перенос `EnrichmentTest` и тестов `NameChooser` из Android-проекта.
struct EnrichmentTests {
    @Test func dnsHostnameIsNormalizedAndJunkDropped() {
        #expect(EnrichmentParser.parse(.dns(hostname: "Living-Room.lan.")).names == [.init(kind: .hostname, value: "Living-Room")])
        #expect(EnrichmentParser.parse(.dns(hostname: "192-168-0-5.local")).isEmpty)
        #expect(EnrichmentParser.parse(.dns(hostname: "localhost")).isEmpty)
        #expect(EnrichmentParser.hostname("host.home.arpa") == "host")
        #expect(EnrichmentParser.hostname("local") == "local")
    }

    @Test func mdnsServicesTxtAndHostname() {
        let info = MdnsInfo(
            hostname: "MacBook-Pro.local",
            txt: [.init(key: "model", value: "MacBookPro16,1"), .init(key: "md", value: "0,1,2"), .init(key: "fn", value: "Гостиная")],
            services: [
                .init(type: "_airplay._tcp", name: "MacBook Pro — Ольга", port: 7000),
                .init(type: "_smb._tcp", name: "", port: nil),
            ]
        )
        let e = EnrichmentParser.parse(.mdns(info))
        #expect(e.names.contains(.init(kind: .hostname, value: "MacBook-Pro")))
        #expect(e.names.contains(.init(kind: .friendly, value: "Гостиная")))
        #expect(e.names.contains(.init(kind: .service, value: "MacBook Pro — Ольга")))
        #expect(e.attrs == [.init(key: .model, value: "MacBookPro16,1")]) // md AirPlay — не модель
        #expect(e.services[0] == .init(type: "_airplay._tcp", name: "MacBook Pro — Ольга", port: 7000))
        #expect(e.services[1].port == nil)
    }

    @Test func modelKeysAndManufacturer() {
        let info = MdnsInfo(txt: [
            .init(key: "ty", value: "(Brother HL-L2350DW)"),
            .init(key: "usb_MFG", value: "Brother"),
            .init(key: "md", value: "Chromecast"),
        ])
        let e = EnrichmentParser.parse(.mdns(info))
        #expect(e.attrs == [
            .init(key: .model, value: "Brother HL-L2350DW"),
            .init(key: .manufacturer, value: "Brother"),
            .init(key: .model, value: "Chromecast"),
        ])
    }

    @Test func netbios() {
        let e = EnrichmentParser.parse(.netbios(name: "HOME-PC", workgroup: "WORKGROUP"))
        #expect(e.names == [.init(kind: .netbios, value: "HOME-PC")])
        #expect(e.attrs == [.init(key: .workgroup, value: "WORKGROUP")])
        #expect(EnrichmentParser.parse(.icmp(rtt: 1)).isEmpty)
    }

    @Test func upnpAndWsd() {
        let up = EnrichmentParser.parse(.upnp(UpnpInfo(
            friendlyName: "RT-AX58U-1A2C", manufacturer: "ASUSTeK", model: "ASUS Wireless Router", modelNumber: "RT-AX58U",
            deviceType: "urn:schemas-upnp-org:device:InternetGatewayDevice:1"
        )))
        #expect(up.names == [.init(kind: .friendly, value: "RT-AX58U-1A2C")])
        #expect(up.attrs.count == 4)
        let wsd = EnrichmentParser.parse(.wsd(WsdInfo(types: ["wsdp:Device", "pub:Computer"], computer: "DESKTOP-AB12/Workgroup:HOME")))
        #expect(wsd.names.contains(.init(kind: .computer, value: "DESKTOP-AB12")))
        #expect(wsd.attrs.contains(.init(key: .wsdTypes, value: "wsdp:Device pub:Computer")))
        #expect(wsd.attrs.contains(.init(key: .workgroup, value: "HOME")))
        // Без группы — только имя компьютера.
        #expect(EnrichmentParser.parse(.wsd(WsdInfo(computer: "PC"))).attrs.isEmpty)
        #expect(EnrichmentParser.parse(.ssdp(server: " Linux/3.4  UPnP/1.0 ")).attrs == [.init(key: .server, value: "Linux/3.4 UPnP/1.0")])
    }
}

struct NameChooserTests {
    private final class Clock: @unchecked Sendable {
        var t: Int64 = 0
    }

    private let clock = Clock()

    private func name(_ source: InfoSource, _ kind: NameKind, _ value: String) -> DeviceNameRecord {
        clock.t += 2
        return DeviceNameRecord(
            deviceId: 1, source: source.rawValue, kind: kind.rawValue, value: value, firstSeenAt: clock.t - 1, lastSeenAt: clock.t
        )
    }

    private func attr(_ source: InfoSource, _ key: AttrKey, _ value: String) -> DeviceAttrRecord {
        clock.t += 1
        return DeviceAttrRecord(deviceId: 1, source: source.rawValue, key: key.rawValue, value: value, lastSeenAt: clock.t)
    }

    @Test func namePriority() {
        let names = [
            name(.dns, .hostname, "dns-name"),
            name(.netbios, .netbios, "HOME-PC"),
            name(.upnp, .friendly, "HMS (HOME-PC)"),
        ]
        #expect(NameChooser.pick(names)?.value == "HMS (HOME-PC)")
        // friendlyName медиасервера уступает имени хоста.
        let media = [attr(.upnp, .deviceType, "urn:schemas-upnp-org:device:MediaServer:1")]
        #expect(NameChooser.pick(names, attrs: media)?.value == "HOME-PC")
        #expect(NameChooser.pick(Array(names.prefix(1)))?.value == "dns-name")
        // Общее имя mDNS «Android» уступает конкретному имени DNS.
        let phone = [name(.mdns, .hostname, "Android"), name(.dns, .hostname, "Galaxy-A52")]
        #expect(NameChooser.pick(phone)?.value == "Galaxy-A52")
        #expect(NameChooser.pick(Array(phone.prefix(1)))?.value == "Android")
        #expect(NameChooser.pick([]) == nil)
    }

    @Test func fresherWinsWithinLevel() {
        let names = [name(.mdns, .hostname, "old"), name(.mdns, .hostname, "new"), name(.mdns, .service, "Service")]
        #expect(NameChooser.pick(names) == AutoName(value: "new", source: "mdns", kind: "hostname"))
    }

    @Test func uuidAndHashNamesLoseToReadableOnes() {
        let rpi = [
            name(.dns, .hostname, "HOME-RPi-eth"),
            name(.dns, .hostname, "home-rpi"),
            name(.mdns, .hostname, "home-rpi"),
            name(.mdns, .service, "home-rpi [dc:a6:32:00:00:01]"),
            name(.mdns, .hostname, "ad03b8c8643441f88f316d53df896c74"),
            name(.mdns, .service, "Home Assistant"),
        ]
        #expect(NameChooser.pick(rpi) == AutoName(value: "home-rpi", source: "mdns", kind: "hostname"))
        // UUID с дефисами тоже уступает — даже имени DNS ниже по приоритету.
        let cast = [name(.dns, .hostname, "living-room"), name(.mdns, .hostname, "8f8f2c1e-3b4a-4d5e-9f60-a1b2c3d4e5f6")]
        #expect(NameChooser.pick(cast)?.value == "living-room")
        // Общее имя всё же понятнее хэша; если других нет — показывается хэш.
        let generic = [name(.mdns, .hostname, "ad03b8c8643441f88f316d53df896c74"), name(.dns, .hostname, "Android")]
        #expect(NameChooser.pick(generic)?.value == "Android")
        #expect(NameChooser.pick(Array(generic.prefix(1)))?.value == "ad03b8c8643441f88f316d53df896c74")
    }
}
