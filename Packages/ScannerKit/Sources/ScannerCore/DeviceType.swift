/// Тип устройства. Значения — как в `ui/DeviceTypes.kt`: они хранятся в базе, ими же пользуются правила распознавания.
public enum DeviceType: String, CaseIterable, Hashable, Sendable {
    case router = "ROUTER"
    case phone = "PHONE"
    case laptop = "LAPTOP"
    case computer = "COMPUTER"
    case tablet = "TABLET"
    case tv = "TV"
    case printer = "PRINTER"
    case camera = "CAMERA"
    case smartHome = "SMART_HOME"
    case console = "CONSOLE"
    case nas = "NAS"
    case other = "OTHER"
}

extension DeviceRecord {
    /// Тип, который выбрал пользователь. `nil`, если не выбран или значение незнакомо.
    public var deviceType: DeviceType? { userType.flatMap(DeviceType.init) }
}
