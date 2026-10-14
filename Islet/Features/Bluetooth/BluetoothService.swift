import AppKit
import CoreBluetooth
import IOBluetooth

/// Connect/disconnect alerts for Bluetooth devices (AirPods, keyboards, mice…).
@MainActor
final class BluetoothService: NSObject {
    var onEvent: ((BluetoothEvent) -> Void)?

    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotifications: [String: IOBluetoothUserNotification] = [:]
    private var startDate = Date()
    private var authorizationProbe: CBCentralManager?

    static var isAuthorized: Bool { CBCentralManager.authorization == .allowedAlways }

    /// Triggers the Bluetooth permission prompt without blocking (IOBluetooth blocks the main thread on it).
    func requestAuthorization() {
        guard CBCentralManager.authorization == .notDetermined, authorizationProbe == nil else { return }
        authorizationProbe = CBCentralManager(delegate: nil, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func start() {
        guard connectNotification == nil, Self.isAuthorized else { return }
        startDate = Date()
        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(deviceConnected(_:device:))
        )
    }

    func stop() {
        connectNotification?.unregister()
        connectNotification = nil
        disconnectNotifications.values.forEach { $0.unregister() }
        disconnectNotifications.removeAll()
    }

    @objc private func deviceConnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let address = device.addressString ?? UUID().uuidString
        disconnectNotifications[address]?.unregister()
        disconnectNotifications[address] = device.register(
            forDisconnectNotification: self,
            selector: #selector(deviceDisconnected(_:device:))
        )
        // Already-connected devices are reported right after registration; skip that burst.
        guard Date().timeIntervalSince(startDate) > 3 else { return }
        let event = BluetoothEvent(name: device.name ?? "Bluetooth Device", symbol: Self.symbol(for: device), connected: true)
        guard AppSettings.shared.airpodsBattery, Self.isHeadphones(device) else {
            onEvent?(event)
            return
        }
        reportWithBattery(event, device: device)
    }

    /// Headphones report battery a moment after connecting: wait briefly so the first banner can
    /// include it, then upgrade the banner in place if it arrives later.
    private func reportWithBattery(_ event: BluetoothEvent, device: IOBluetoothDevice) {
        let address = device.addressString ?? ""
        Task { @MainActor [weak self] in
            var announced = false
            for delay in [0.6, 0.6, 1.0, 1.5, 2.0] {
                try? await Task.sleep(for: .seconds(delay))
                if let battery = Self.battery(of: device) {
                    var withBattery = event
                    withBattery.battery = battery
                    self?.onEvent?(withBattery)
                    return
                }
                if !announced {
                    announced = true
                    self?.onEvent?(event)
                }
            }
            if let battery = await Self.systemProfilerBattery(address: address) {
                var withBattery = event
                withBattery.battery = battery
                self?.onEvent?(withBattery)
            }
        }
    }

    private static func isHeadphones(_ device: IOBluetoothDevice) -> Bool {
        let name = (device.name ?? "").lowercased()
        return device.deviceClassMajor == 0x04 || name.contains("airpods") || name.contains("beats") || name.contains("buds")
    }

    /// AirPods expose per-bud levels through private IOBluetoothDevice properties.
    private static func battery(of device: IOBluetoothDevice) -> DeviceBattery? {
        func level(_ key: String) -> Int? {
            guard device.responds(to: NSSelectorFromString(key)),
                  let number = device.value(forKey: key) as? NSNumber,
                  (1...100).contains(number.intValue) else { return nil }
            return number.intValue
        }
        let battery = DeviceBattery(
            left: level("batteryPercentLeft"),
            right: level("batteryPercentRight"),
            caseLevel: level("batteryPercentCase"),
            single: level("batteryPercentSingle") ?? level("batteryPercentCombined")
        )
        return battery.isEmpty ? nil : battery
    }

    /// Fallback: `system_profiler` lists battery levels for connected Apple accessories.
    private static func systemProfilerBattery(address: String) async -> DeviceBattery? {
        let wanted = address.uppercased().replacingOccurrences(of: "-", with: ":")
        return await Task.detached { () -> DeviceBattery? in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            process.arguments = ["SPBluetoothDataType", "-json"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let controllers = root["SPBluetoothDataType"] as? [[String: Any]] else { return nil }
            for controller in controllers {
                for entry in controller["device_connected"] as? [[String: Any]] ?? [] {
                    for case let properties as [String: Any] in entry.values {
                        let found = (properties["device_address"] as? String)?.uppercased().replacingOccurrences(of: "-", with: ":")
                        guard found == wanted else { continue }
                        func level(_ key: String) -> Int? {
                            (properties[key] as? String).flatMap { Int($0.replacingOccurrences(of: "%", with: "")) }
                        }
                        let battery = DeviceBattery(
                            left: level("device_batteryLevelLeft"),
                            right: level("device_batteryLevelRight"),
                            caseLevel: level("device_batteryLevelCase"),
                            single: level("device_batteryLevelMain")
                        )
                        return battery.isEmpty ? nil : battery
                    }
                }
            }
            return nil
        }.value
    }

    @objc private func deviceDisconnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        if let address = device.addressString {
            disconnectNotifications.removeValue(forKey: address)?.unregister()
        }
        onEvent?(BluetoothEvent(name: device.name ?? "Bluetooth Device", symbol: Self.symbol(for: device), connected: false))
    }

    private static func symbol(for device: IOBluetoothDevice) -> String {
        let name = (device.name ?? "").lowercased()
        if name.contains("airpods max") { return SymbolPicker.first("airpods.max", "airpodsmax", "headphones") }
        if name.contains("airpods pro") { return SymbolPicker.first("airpods.pro", "airpodspro", "airpods") }
        if name.contains("airpods") { return SymbolPicker.first("airpods", "headphones") }
        if name.contains("beats") { return SymbolPicker.first("beats.headphones", "headphones") }
        if name.contains("keyboard") { return "keyboard" }
        if name.contains("trackpad") { return SymbolPicker.first("rectangle.and.hand.point.up.left", "hand.point.up.left") }
        if name.contains("mouse") { return SymbolPicker.first("magicmouse", "computermouse") }
        if name.contains("controller") || name.contains("dualsense") || name.contains("xbox") { return "gamecontroller.fill" }

        switch device.deviceClassMajor {
        case 0x04: return "headphones"
        case 0x05:
            let minor = device.deviceClassMinor
            if minor & 0x10 != 0 { return "keyboard" }
            if minor & 0x20 != 0 { return "computermouse" }
            return "gamecontroller.fill"
        case 0x02: return "iphone"
        case 0x01: return "laptopcomputer"
        default: return "dot.radiowaves.left.and.right"
        }
    }
}
