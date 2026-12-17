@testable import ScannerCore
import Testing

/// Перенос тестов SSDP, XML и URL из `nodemcu/test/test_netcore/test_enrich.cpp`.
struct DiscoveryParsingTests {
    @Test func ssdpBuildAndParse() throws {
        let search = String(decoding: Ssdp.mSearch(st: "ssdp:all", mx: 2), as: UTF8.self)
        #expect(search.hasPrefix("M-SEARCH * HTTP/1.1\r\n"))
        #expect(search.contains("MX: 2\r\n"))
        #expect(search.contains("ST: ssdp:all\r\n"))
        #expect(search.hasSuffix("\r\n\r\n"))

        let response = """
            HTTP/1.1 200 OK\r
            Cache-Control: max-age=1800\r
            location:  http://192.168.1.1:1900/rootDesc.xml \r
            Server: Linux/3.4 UPnP/1.0 MiniUPnPd/2.1\r
            ST: upnp:rootdevice\r
            \r

            """
        let r = try #require(Ssdp.Response(Array(response.utf8)))
        #expect(r.location == "http://192.168.1.1:1900/rootDesc.xml")
        #expect(r.server == "Linux/3.4 UPnP/1.0 MiniUPnPd/2.1")
        #expect(r.st == "upnp:rootdevice")
        #expect(!r.isNotify)

        let notify = "NOTIFY * HTTP/1.1\nHOST: 239.255.255.250:1900\nNT: urn:x\nLOCATION: http://10.0.0.5/d.xml\n\n"
        let n = try #require(Ssdp.Response(Array(notify.utf8)))
        #expect(n.isNotify)
        #expect(n.st == "urn:x")

        #expect(Ssdp.Response(Array("M-SEARCH * HTTP/1.1\r\nLOCATION: http://x/\r\n\r\n".utf8)) == nil)
        #expect(Ssdp.Response(Array("HTTP/1.1 200 OK\r\nST: a\r\n\r\n".utf8)) == nil)
    }

    @Test func ssdpLongServerIsCutLikeFirmware() throws {
        let server = String(repeating: "S", count: 62) + "ж"
        let r = try #require(Ssdp.Response(Array("HTTP/1.1 200 OK\r\nLOCATION: http://10.0.0.5/\r\nSERVER: \(server)\r\n\r\n".utf8)))
        // Поле на 64 байта с нулём: 62 буквы и половина «ж», которая отбрасывается.
        #expect(r.server == String(repeating: "S", count: 62))
    }

    @Test(arguments: [1, 3, 7, Int.max])
    func xmlExtractChunksNamespacesEntities(step: Int) {
        let document = Array("""
            HTTP/1.0 200 OK\r\nContent-Type: text/xml\r\n\r\n\
            <?xml version="1.0"?><!-- <friendlyName>no</friendlyName> -->\
            <root xmlns="urn:schemas-upnp-org:device-1-0"><device>\
            <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>\
            <friendlyName>\n  Living   Room &amp; TV </friendlyName>\
            <manufacturer a="x>y">Samsung &#x416;&#1078;</manufacturer>\
            <modelName/>\
            <deviceList><device><friendlyName>Inner</friendlyName><modelName>UE55</modelName></device></deviceList>\
            </device></root>
            """.utf8)
        // Результат не зависит от разбиения на куски.
        var x = XmlExtractor(tags: ["friendlyName", "manufacturer", "modelName", "deviceType"])
        var start = 0
        while start < document.count {
            let end = start + min(step, document.count - start)
            x.feed(document[start..<end])
            start = end
        }
        #expect(x.value(0) == "Living Room & TV")
        #expect(x.value(1) == "Samsung Жж")
        #expect(x.value(2) == "UE55") // пустой <modelName/> пропущен
        #expect(x.value(3) == "urn:schemas-upnp-org:device:MediaRenderer:1")
        #expect(x.isComplete)
    }

    @Test func xmlExtractPrefixedAndLongValues() {
        let document = "<soap:Envelope><soap:Body><wsd:ProbeMatches><wsd:ProbeMatch>"
            + "<wsd:Types>wsdp:Device pub:Computer</wsd:Types>"
            + "<wsd:XAddrs>http://192.168.1.20:5357/abc</wsd:XAddrs><pub:Computer>"
            + String(repeating: "N", count: 300)
            + "</pub:Computer></wsd:ProbeMatch></wsd:ProbeMatches></soap:Body></soap:Envelope>"
        var x = XmlExtractor(tags: ["Types", "XAddrs", "Computer"])
        x.feed(document.utf8)
        #expect(x.value(0) == "wsdp:Device pub:Computer")
        #expect(x.value(1) == "http://192.168.1.20:5357/abc")
        #expect(x.value(2)?.utf8.count == XmlExtractor.maxValue)
        #expect(!x.has(7))
    }

    @Test func xmlCutKeepsWholeCharacters() {
        var x = XmlExtractor(tags: ["n"])
        x.feed(("<n>" + String(repeating: "a", count: 191) + "жж</n>").utf8)
        #expect(x.value(0) == String(repeating: "a", count: 191))
    }

    @Test func urlParse() throws {
        let url = try #require(HttpURL("http://192.168.1.1:1900/rootDesc.xml"))
        #expect(url.address.rawValue == 0xC0A8_0101)
        #expect(url.port == 1900)
        #expect(url.path == "/rootDesc.xml")
        let short = try #require(HttpURL("HTTP://10.0.0.2"))
        #expect(short.port == 80)
        #expect(short.path == "/")
        #expect(HttpURL("https://10.0.0.2/") == nil)
        #expect(HttpURL("http://router.lan/") == nil)
        #expect(HttpURL("http://10.0.0.2:0/") == nil)
        #expect(HttpURL("http://10.0.0.2:99999/") == nil)
        #expect(HttpURL("http://10.0.0.2x/") == nil)
    }
}
