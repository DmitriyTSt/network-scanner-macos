import Foundation
import Network
import ScannerCore
import Security
import Synchronization

/// TLS-проба на Network.framework: сертификат берётся в блоке проверки, после чего рукопожатие прерывается.
/// Работает и с TLS 1.3, где плата сертификат не видела. Доверие не проверяется: нужны только поля.
final class SystemTlsProbe: TlsProbe {
    private final class Outcome: Sendable {
        let value = Mutex<PortDetails??>(nil)

        func settle(_ details: PortDetails?) {
            value.withLock { if $0 == nil { $0 = .some(details) } }
        }
    }

    private static let queue = DispatchQueue(label: "ScannerKit.TLS", qos: .userInitiated)

    private let connection: NWConnection
    private let outcome = Outcome()

    init?(address: ScannerCore.IPv4Address, port: UInt16, interface: NWInterface?, kind: NetworkInterface.Kind) {
        guard let nwPort = NWEndpoint.Port(rawValue: port),
              let host = Network.IPv4Address(address.description)
        else { return nil }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        // Старые роутеры и принтеры отвечают только TLS 1.0. Имя `.TLSv10` устарело, значение — нет.
        if let tls10 = tls_protocol_version_t(rawValue: 0x0301) {
            sec_protocol_options_set_min_tls_protocol_version(options, tls10)
        }
        sec_protocol_options_set_verify_block(options, { [outcome] _, trust, complete in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            outcome.settle(chain?.first.flatMap(TlsCertificate.details))
            complete(false) // соединение дальше не нужно
        }, Self.queue)

        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(ScanTiming.httpConnect.rounded(.up))
        let parameters = NWParameters(tls: tls, tcp: tcp)
        if let interface {
            parameters.requiredInterface = interface
        } else {
            // Интерфейс ещё не найден: хотя бы не через VPN.
            switch kind {
            case .wifi: parameters.requiredInterfaceType = .wifi
            case .ethernet: parameters.requiredInterfaceType = .wiredEthernet
            default: break
            }
            parameters.prohibitedInterfaceTypes = [.other]
        }
        connection = NWConnection(host: .ipv4(host), port: nwPort, using: parameters)
        connection.stateUpdateHandler = { [outcome] state in
            switch state {
            case .failed, .cancelled: outcome.settle(nil)
            default: break
            }
        }
        connection.start(queue: Self.queue)
    }

    deinit { connection.cancel() }

    func result() -> PortDetails?? { outcome.value.withLock { $0 } }
}

/// Интерфейс Network.framework с тем же именем, что у интерфейса скана. Ищется заранее: к пробам он уже известен.
final class TlsInterface: Sendable {
    private final class Found: Sendable {
        let value = Mutex<NWInterface?>(nil)
    }

    private let monitor = NWPathMonitor()
    private let found = Found()

    func start(name: String) {
        monitor.pathUpdateHandler = { [found] path in
            if let interface = path.availableInterfaces.first(where: { $0.name == name }) {
                found.value.withLock { $0 = interface }
            }
        }
        monitor.start(queue: DispatchQueue(label: "ScannerKit.Path", qos: .utility))
    }

    var current: NWInterface? { found.value.withLock { $0 } }

    deinit { monitor.cancel() }
}
