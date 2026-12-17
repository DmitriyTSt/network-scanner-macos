@testable import ScannerCore
import Testing

/// Перенос `test_http_head_*` и `test_html_entities` из `nodemcu/test/test_netcore/test_ports.cpp`.
struct HttpHeadTests {
    private func parse(_ bytes: [UInt8], chunk: Int, finish: Bool = false) -> HttpHead {
        var head = HttpHead()
        var index = 0
        while index < bytes.count, !head.isComplete {
            head.feed(bytes[index..<min(index + chunk, bytes.count)])
            index += chunk
        }
        if finish { head.finish() }
        return head
    }

    private func parse(_ text: String, chunk: Int, finish: Bool = false) -> HttpHead {
        parse(Array(text.utf8), chunk: chunk, finish: finish)
    }

    @Test(arguments: [1, 3, 64])
    func routerPageInSmallChunks(chunk: Int) {
        let head = parse(
            "HTTP/1.1 200 OK\r\nServer: httpd/2.0\r\nContent-Type: text/html\r\n\r\n"
                + "<!DOCTYPE html><html><head><meta charset=utf-8>\n<TITLE>\n  ASUS   Login &amp; Setup\n</TITLE></head>",
            chunk: chunk
        )
        #expect(head.isComplete)
        #expect(head.status == 200)
        #expect(head.server == "httpd/2.0")
        #expect(head.title == "ASUS Login & Setup")
        #expect(head.location == "")
    }

    @Test func redirectAndRealm() {
        let head = parse(
            "HTTP/1.0 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"TP-LINK Wireless N Router WR841N\"\r\n"
                + "Location: https://192.168.1.1/\r\n\r\n",
            chunk: 7,
            finish: true
        )
        #expect(head.status == 401)
        #expect(head.realm == "TP-LINK Wireless N Router WR841N")
        #expect(head.location == "https://192.168.1.1/")
        #expect(head.title == "")
    }

    @Test func notHttpAndBadBytes() {
        let ssh = parse("SSH-2.0-OpenSSH_9.6\r\n", chunk: 64)
        #expect(ssh.isComplete)
        #expect(!ssh.isHttp)

        // Заголовок в cp1251 становится верным UTF-8 с «?», длинный обрезается до 64 байт.
        var page = Array("HTTP/1.1 200 OK\r\n\r\n<title>".utf8) + [0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2, 0x20]
        for _ in 0..<20 { page += Array("При".utf8) }
        page += Array("</title>".utf8)
        let cp1251 = parse(page, chunk: 5)
        #expect(cp1251.title.utf8.count <= 64)
        #expect(cp1251.title.hasPrefix("?????? П"))

        // Тело без <title> дальше предела не читается.
        let big = parse("HTTP/1.1 200 OK\r\n\r\n" + String(repeating: "x", count: HttpHead.maxBodyScan + 10), chunk: 512)
        #expect(big.isComplete)
        #expect(big.title == "")
    }

    @Test func htmlEntities() {
        let decoded = HttpHead.decodeHtmlEntities(Array("a&lt;b&gt; &#65;&#x42; &unknown; &amp".utf8))
        #expect(String(decoding: decoded, as: UTF8.self) == "a<b> AB &unknown; &amp")
    }

    @Test func detailsFromHead() {
        let head = parse("HTTP/1.1 200 OK\r\nServer:  nginx \r\n\r\n<title> </title>", chunk: 64)
        let details = PortDetails.http(head)
        #expect(details?.httpStatus == 200)
        #expect(details?.httpServer == "nginx")
        #expect(details?.httpTitle == nil)
        #expect(PortDetails.http(parse("garbage\r\n", chunk: 64)) == nil)
    }
}
