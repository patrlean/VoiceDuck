import CoreAudio
import Foundation

enum OutputKind: String {
    case speaker
    case headphones
    case unknown
}

struct OutputRoute: Codable, Equatable {
    let uid: String
    let source: UInt32?

    var preferenceKey: String {
        guard let source else { return uid }
        return "\(uid)#\(source)"
    }
}

struct OutputDevice {
    let id: AudioDeviceID
    let route: OutputRoute
    let name: String
    let transport: UInt32?
    let terminals: [UInt32]
    let volumeSelector: AudioObjectPropertySelector?

    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    func inferredKind(bluetoothKind: OutputKind? = nil) -> OutputKind {
        let label = "\(name) \(route.uid)".lowercased()
        let headphoneNames = ["airpods", "headphone", "headset", "earphone", "earbud", "耳机", "耳機"]
        if headphoneNames.contains(where: label.contains) { return .headphones }
        if let bluetoothKind { return bluetoothKind }

        if terminals.contains(kAudioStreamTerminalTypeHeadphones)
            || terminals.contains(kAudioStreamTerminalTypeReceiverSpeaker)
            || terminals.contains(0x0302) { // USB Audio headphone terminal
            return .headphones
        }

        if terminals.contains(kAudioStreamTerminalTypeSpeaker) || terminals.contains(kAudioStreamTerminalTypeLFESpeaker)
            || terminals.contains(where: [0x0301, 0x0304, 0x0305].contains) { // USB Audio speaker terminals
            return .speaker
        }

        let speakerNames = ["speaker", "soundbar", "homepod", "扬声器", "揚聲器", "音箱", "音响", "音響"]
        if speakerNames.contains(where: label.contains) { return .speaker }
        if transport == kAudioDeviceTransportTypeHDMI || transport == kAudioDeviceTransportTypeDisplayPort {
            return .speaker
        }
        return .unknown
    }
}

final class BluetoothOutputCatalog {
    private struct Device: Decodable {
        let address: String?
        let minorType: String?

        enum CodingKeys: String, CodingKey {
            case address = "device_address"
            case minorType = "device_minorType"
        }

        var kind: OutputKind? {
            switch minorType?.lowercased() {
            case "headphones", "headphone", "headset", "wearable headset", "hands-free", "handsfree":
                return .headphones
            case "speaker", "loudspeaker", "video display and loudspeaker":
                return .speaker
            default:
                return nil
            }
        }
    }

    private struct Report: Decodable {
        let SPBluetoothDataType: [Controller]

        struct Controller: Decodable {
            let device_connected: [[String: Device]]?
        }
    }

    private var devices: [[String: Device]] = []
    private var requestedUID: String?
    private var lastRequest: TimeInterval = 0
    private var isRefreshing = false

    // Access the cache on the main queue. The system report is read off the main queue.
    func kind(for output: OutputDevice) -> OutputKind? {
        guard output.isBluetooth else { return nil }

        let uid = output.route.uid
        if let address = Self.normalizedAddress(String(uid.prefix(17))),
           let match = devices.lazy.flatMap(\.values).first(where: { Self.normalizedAddress($0.address) == address }),
           let kind = match.kind {
            return kind
        }

        let names = devices.compactMap { $0[output.name] }
        if names.count == 1, let kind = names[0].kind { return kind }

        let now = ProcessInfo.processInfo.systemUptime
        if !isRefreshing, requestedUID != uid || now - lastRequest >= 10 {
            requestedUID = uid
            lastRequest = now
            isRefreshing = true
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let report = Self.readConnectedDevices()
                DispatchQueue.main.async { [weak self] in
                    if let report { self?.devices = report }
                    self?.isRefreshing = false
                }
            }
        }
        return nil
    }

    private static func normalizedAddress(_ value: String?) -> String? {
        guard let value else { return nil }
        let digits = value.filter(\.isHexDigit)
        return digits.count == 12 ? digits.lowercased() : nil
    }

    private static func readConnectedDevices() -> [[String: Device]]? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPBluetoothDataType", "-json", "-detailLevel", "basic", "-timeout", "4"]
        process.environment = ["LC_ALL": "C"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let response = try? JSONDecoder().decode(Report.self, from: data) else { return nil }
        return response.SPBluetoothDataType.flatMap { $0.device_connected ?? [] }
    }
}
