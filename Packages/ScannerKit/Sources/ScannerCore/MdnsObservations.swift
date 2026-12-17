import Foundation


/// Разбор одного ответа mDNS: что он сообщает о каждом узле. Перенос `handleMdns` и `emitMdns`
/// из `nodemcu/src/enricher.cpp` без пределов памяти платы.
public enum MdnsObservations {
    /// Тип, через который узлы перечисляют свои типы сервисов.
    public static let serviceTypes = DnsName("_services._dns-sd._udp.local")

    /// Ключи TXT с моделью и именем устройства, остальные отбрасываются.
    static let txtKeys: Set<String> = ["md", "model", "rpmd", "fn", "ty", "manufacturer", "usb_mfg", "usb_mdl", "product"]

    public struct Result: Sendable {
        /// Сведения по узлам: сначала отправитель, затем узлы из записей A и SRV.
        public var infos: [(address: IPv4Address, info: MdnsInfo)] = []
        /// Типы сервисов из ответа на `_services._dns-sd._udp.local`.
        public var types: [DnsName] = []
    }

    /// - Parameters:
    ///   - source: отправитель пакета. Записи без явного адреса относятся к нему.
    ///   - accepts: адрес принадлежит сканируемой подсети и не принадлежит Mac.
    public static func parse(
        _ message: DnsMessage, from source: IPv4Address, accepts: (IPv4Address) -> Bool
    ) -> Result {
        var result = Result()
        guard message.isResponse else { return result }

        var hosts: [(name: [String], address: IPv4Address, hostname: String)] = []
        var services: [(instance: [String], type: String, name: String, port: UInt16?, target: [String]?)] = []
        var txt: [(instance: [String], entry: MdnsInfo.Txt)] = []

        func addHost(_ name: DnsName, _ address: IPv4Address) {
            guard accepts(address), !hosts.contains(where: { $0.address == address && $0.name == name.key }) else { return }
            hosts.append((name.key, address, name.text))
        }
        /// Имя экземпляра — первая метка, тип — остальные без «local». Подтипы `_sub` пропускаются.
        func service(_ instance: DnsName) -> Int? {
            if let index = services.firstIndex(where: { $0.instance == instance.key }) { return index }
            var type = Array(instance.labels.dropFirst())
            guard !type.isEmpty, !type.contains(where: { $0.lowercased() == "_sub" }) else { return nil }
            if type.count > 1, type.last?.lowercased() == "local" { type.removeLast() }
            services.append((instance.key, type.joined(separator: "."), instance.labels[0], nil, nil))
            return services.count - 1
        }

        for record in message.records {
            switch record.data {
            case let .address(address):
                addHost(record.name, address)
            case let .pointer(target) where !target.labels.isEmpty:
                if record.name.key == serviceTypes.key {
                    if !result.types.contains(where: { $0.key == target.key }) { result.types.append(target) }
                } else if let address = record.name.reversedAddress {
                    addHost(target, address)
                } else {
                    _ = service(target)
                }
            case let .service(port, target):
                if let index = service(record.name) {
                    services[index].port = port
                    services[index].target = target.key
                }
            case let .text(strings):
                for string in strings {
                    guard let equals = string.firstIndex(of: UInt8(ascii: "=")), equals > 0 else { continue }
                    let key = String(networkText: string[..<equals])
                    guard txtKeys.contains(key.lowercased()) else { continue }
                    let value = String(networkText: string[(equals + 1)...]).trimmingCharacters(in: [" ", "\t"])
                    guard !value.isEmpty else { continue }
                    txt.append((record.name.key, MdnsInfo.Txt(key: key, value: value)))
                }
            case .pointer, .other:
                break
            }
        }

        // Адрес сервиса — A-запись его цели в этом же пакете: Bonjour Sleep Proxy отвечает за спящие узлы.
        func address(of service: (instance: [String], type: String, name: String, port: UInt16?, target: [String]?)) -> IPv4Address {
            hosts.first { service.target != nil && $0.name == service.target }?.address ?? source
        }
        func address(ofTxt instance: [String]) -> IPv4Address {
            services.first { $0.instance == instance }.map(address(of:)) ?? source
        }

        var addresses = [source]
        for address in hosts.map(\.address) + services.map(address(of:)) where !addresses.contains(address) {
            addresses.append(address)
        }
        for target in addresses {
            let info = MdnsInfo(
                hostname: hosts.first { $0.address == target }?.hostname,
                txt: txt.filter { address(ofTxt: $0.instance) == target }.map(\.entry),
                services: services.filter { address(of: $0) == target }
                    .map { MdnsInfo.Service(type: $0.type, name: $0.name, port: $0.port) }
            )
            if !info.isEmpty { result.infos.append((target, info)) }
        }
        return result
    }
}

/// Не даёт отправить одно и то же наблюдение дважды за скан: ответы mDNS повторяются.
public struct InfoDeduplicator: Sendable {
    private var seen: Set<[String]> = []

    public init() {}

    /// Только то, чего ещё не было. `nil`, если нового нет.
    public mutating func novel(_ info: DeviceInfo, at address: IPv4Address) -> DeviceInfo? {
        let ip = address.description
        switch info {
        case .icmp:
            return info
        case let .dns(hostname):
            return insert([ip, "dns", hostname]) ? info : nil
        case let .netbios(name, workgroup):
            return insert([ip, "nb", name ?? "", workgroup ?? ""]) ? info : nil
        case let .mdns(mdns):
            var novel = MdnsInfo()
            if let hostname = mdns.hostname, insert([ip, "mh", hostname]) { novel.hostname = hostname }
            novel.txt = mdns.txt.filter { insert([ip, "mt", $0.key, $0.value]) }
            // Порт уточняет SRV: экземпляр без порта и с портом — разные наблюдения.
            novel.services = mdns.services.filter { insert([ip, "ms", $0.type, $0.name, $0.port.map(String.init) ?? ""]) }
            return novel.isEmpty ? nil : .mdns(novel)
        case let .ssdp(server):
            return insert([ip, "ss", server]) ? info : nil
        case let .upnp(upnp):
            return insert([ip, "up"] + upnp.fields.map { $0 ?? "" }) ? info : nil
        case let .wsd(wsd):
            // Типы из ProbeMatch и метаданные из Get приходят разными событиями, как в прошивке.
            return insert([ip, "wt", wsd.types.joined(separator: " ")] + wsd.fields.map { $0 ?? "" }) ? info : nil
        }
    }

    private mutating func insert(_ key: [String]) -> Bool { seen.insert(key).inserted }
}
