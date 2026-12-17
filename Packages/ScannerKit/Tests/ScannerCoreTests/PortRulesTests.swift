import Foundation
@testable import ScannerCore
import Testing

/// Перенос `PortLinksTest`, `ServiceRulesTest` и проверок `PortDetails` из `PortRecorderTest` Android.
struct PortLinksTests {
    private let ip = IPv4Address("192.168.1.10")!

    private func action(_ port: UInt16, _ details: PortDetails = PortDetails()) -> PortAction {
        PortLinks.action(ip: ip, port: port, details: details)
    }

    @Test func defaultWebPortsOmitPortInURL() {
        #expect(action(80) == .web(url: "http://192.168.1.10/", address: "192.168.1.10:80"))
        #expect(action(443) == .web(url: "https://192.168.1.10/", address: "192.168.1.10:443"))
    }

    @Test func webByPortNumber() {
        #expect(action(5000) == .web(url: "http://192.168.1.10:5000/", address: "192.168.1.10:5000"))
        #expect(action(5001) == .web(url: "https://192.168.1.10:5001/", address: "192.168.1.10:5001"))
        #expect(action(8080) == .web(url: "http://192.168.1.10:8080/", address: "192.168.1.10:8080"))
    }

    @Test func webByObservationsOnUnusualPort() {
        #expect(action(7000, PortDetails(httpStatus: 403)) == .web(url: "http://192.168.1.10:7000/", address: "192.168.1.10:7000"))
        #expect(action(9001, PortDetails(tlsSubject: "nas")) == .web(url: "https://192.168.1.10:9001/", address: "192.168.1.10:9001"))
        // HTTP-ответ на 443-м с TLS — https без порта.
        #expect(action(443, PortDetails(httpStatus: 200, tlsSubject: "x")) == .web(url: "https://192.168.1.10/", address: "192.168.1.10:443"))
    }

    @Test func appSchemes() {
        #expect(action(22) == .app(uri: "ssh://192.168.1.10:22", scheme: "ssh", address: "192.168.1.10:22"))
        #expect(action(445) == .app(uri: "smb://192.168.1.10/", scheme: "smb", address: "192.168.1.10:445"))
        #expect(action(554) == .app(uri: "rtsp://192.168.1.10:554/", scheme: "rtsp", address: "192.168.1.10:554"))
        #expect(action(5900) == .app(uri: "vnc://192.168.1.10:5900", scheme: "vnc", address: "192.168.1.10:5900"))
    }

    @Test func httpAnswerWinsOverAppScheme() {
        #expect(action(554, PortDetails(httpStatus: 200)) == .web(url: "http://192.168.1.10:554/", address: "192.168.1.10:554"))
    }

    @Test func unknownPortIsCopied() {
        #expect(action(1883) == .copy(address: "192.168.1.10:1883"))
        #expect(action(6379) == .copy(address: "192.168.1.10:6379"))
    }
}

struct ServiceRulesTests {
    private let rules = ServiceRules.standard

    @Test func fileParsesPortsAreValid() {
        #expect(rules.rules.ports.keys.allSatisfy { Int($0).map((1...65535).contains) == true })
        #expect(!rules.rules.products.isEmpty)
    }

    @Test func productBeatsPortLabelPortLabelBeatsGuess() {
        let dsm = PortDetails(httpStatus: 200, httpServer: "nginx", httpTitle: "HOME-NAS - Synology NAS")
        #expect(rules.label(port: 5000, guess: "http-alt", details: dsm) == "Synology DSM")
        #expect(rules.label(port: 5001, guess: "https-alt", details: PortDetails(tlsSubject: "synology", tlsOrg: "Synology Inc.")) == "Synology DSM")
        #expect(rules.label(port: 5000, guess: "http-alt", details: PortDetails(httpStatus: 403, httpServer: "AirTunes/960.13.1")) == "AirPlay")
        #expect(rules.label(port: 22, guess: "ssh", details: nil) == "SSH")
        #expect(rules.label(port: 8096, guess: nil, details: nil) == "Jellyfin")
        // Нет правила — предположение прошивки, затем таблица популярных портов.
        #expect(rules.label(port: 9080, guess: nil, details: nil) == "http-alt")
        #expect(rules.label(port: 40000, guess: "custom", details: nil) == "custom")
        #expect(rules.label(port: 40001, guess: nil, details: nil) == nil)
    }
}

struct PortDetailsTests {
    @Test func tlsNeedsAField() {
        let tls = PortDetails.tls(subject: "synology", org: nil, issuer: nil, notAfter: nil, san: ["synology", " ", "nas.local"], selfSigned: false)
        #expect(tls?.hasTls == true)
        #expect(tls?.tlsSan == ["synology", "nas.local"])
        #expect(PortDetails.tls(subject: nil, org: "", issuer: nil, notAfter: "2030-01-01", san: [], selfSigned: true) == nil)
        let many = PortDetails.tls(subject: "a", org: nil, issuer: nil, notAfter: nil, san: ["1", "2", "3", "4", "5"], selfSigned: nil)
        #expect(many?.tlsSan.count == PortDetails.maxSan)
    }

    @Test func mergeBySource() {
        let http = PortDetails(httpStatus: 200, httpServer: "nginx")
        let tls = PortDetails(tlsSubject: "synology", tlsSan: ["synology", "nas.local"], tlsSelfSigned: false)
        let both = http.merged(with: tls)
        #expect(both.httpServer == "nginx")
        #expect(both.tlsSan == ["synology", "nas.local"])
        // Новое HTTP-наблюдение заменяет HTTP-часть целиком, TLS не трогает.
        let updated = both.merged(with: PortDetails(httpStatus: 401, httpTitle: "Login"))
        #expect(updated.httpStatus == 401)
        #expect(updated.httpServer == nil)
        #expect(updated.httpTitle == "Login")
        #expect(updated.tlsSubject == "synology")
    }
}

struct PortScanStateTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    private func progress(_ completed: Int, of total: Int, stage: PortProgress.Stage = .ports) -> PortEvent {
        .progress(PortProgress(stage: stage, completed: completed, total: total, counts: PortCounts(closed: completed)))
    }

    @Test func openPortsAreSortedAndDetailed() {
        var state = PortScanState(deviceId: 1, address: IPv4Address("10.0.0.2")!, profile: .popular, startedAt: start)
        state.apply(.open(port: 443, guess: "https"))
        state.apply(.open(port: 80, guess: "http"))
        state.apply(.open(port: 80, guess: "http"))
        state.apply(.info(port: 80, PortDetails(httpStatus: 200)))
        state.apply(.info(port: 80, PortDetails(tlsSubject: "x")))
        state.apply(.error(port: 7))
        #expect(state.open.map(\.port) == [80, 443])
        #expect(state.open[0].details == PortDetails(httpStatus: 200, tlsSubject: "x"))
        #expect(state.errorPorts == [7])
        state.apply(.finished(.cancelled))
        state.apply(.open(port: 22, guess: nil))
        #expect(state.open.count == 2)
        #expect(!state.isRunning)
    }

    @Test func remainingAndPercent() {
        var state = PortScanState(deviceId: 1, address: IPv4Address("10.0.0.2")!, profile: .all, startedAt: start)
        state.apply(progress(30, of: 65535))
        #expect(state.remaining(at: start + 10) == nil) // мало портов
        state.apply(progress(1000, of: 65535))
        #expect(state.remaining(at: start + 2) == nil) // мало времени
        #expect(state.remaining(at: start + 10) == 10.0 * 64535 / 1000)
        #expect(state.percent == 1)
        state.apply(progress(1, of: 3, stage: .probes))
        #expect(state.percent == nil)
        #expect(state.remaining(at: start + 10) == nil)
    }
}
