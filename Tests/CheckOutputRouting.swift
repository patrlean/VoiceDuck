import CoreAudio
import Foundation

private final class TestAudio: AudioSystem {
    var current: OutputDevice?
    var available: [String: OutputDevice] = [:]
    var volumes: [String: Float32] = [:]
    var writes: [String] = []

    func microphoneIsActive() -> Bool? { true }
    func defaultOutput() -> OutputDevice? { current }
    func output(withUID uid: String) -> OutputDevice? { available[uid] }
    func volume(of device: OutputDevice) -> Float32? { volumes[device.route.preferenceKey] }
    func setVolume(_ value: Float32, of device: OutputDevice) -> Bool {
        let key = device.route.preferenceKey
        volumes[key] = value
        writes.append(key)
        return true
    }
}

private final class ReadOnlyHardware: AudioSystem {
    let system = CoreAudioSystem()
    private(set) var writeCount = 0

    func microphoneIsActive() -> Bool? { system.microphoneIsActive() }
    func defaultOutput() -> OutputDevice? { system.defaultOutput() }
    func output(withUID uid: String) -> OutputDevice? { system.output(withUID: uid) }
    func volume(of device: OutputDevice) -> Float32? { system.volume(of: device) }
    func setVolume(_ value: Float32, of device: OutputDevice) -> Bool {
        writeCount += 1
        return false
    }
}

@main
struct CheckOutputRouting {
    static func main() {
        if CommandLine.arguments.contains("--real-headphones") {
            checkRealHeadphones()
            return
        }

        func output(_ uid: String, _ terminal: UInt32, name: String = "", transport: UInt32? = nil, source: UInt32? = nil) -> OutputDevice {
            OutputDevice(id: 1, route: OutputRoute(uid: uid, source: source), name: name,
                         transport: transport, terminals: [terminal], volumeSelector: kAudioDevicePropertyVolumeScalar)
        }

        let builtIn = output("built-in", 0x0301, transport: kAudioDeviceTransportTypeBuiltIn)
        let external = output("usb-external", kAudioStreamTerminalTypeSpeaker, transport: kAudioDeviceTransportTypeUSB)
        let wired = output("wired", 0x0302)
        let display = output("external-display", 0, transport: kAudioDeviceTransportTypeDisplayPort)
        let airPods = output("bt-audio", 0, name: "AirPods Pro", transport: kAudioDeviceTransportTypeBluetooth)
        let bluetooth = output("bt-generic", kAudioStreamTerminalTypeHeadphones, transport: kAudioDeviceTransportTypeBluetooth)
        let unknown = output("usb-dac", 0, transport: kAudioDeviceTransportTypeUSB)
        precondition(builtIn.inferredKind() == .speaker)
        precondition(external.inferredKind() == .speaker)
        precondition(wired.inferredKind() == .headphones)
        precondition(display.inferredKind() == .speaker)
        precondition(airPods.inferredKind() == .headphones)
        precondition(bluetooth.inferredKind() == .headphones)
        precondition(bluetooth.inferredKind(bluetoothKind: .speaker) == .speaker)
        precondition(unknown.inferredKind() == .unknown)

        let switchableSpeaker = output("switchable", kAudioStreamTerminalTypeSpeaker, source: 9)
        let switchableEarphones = output("switchable", kAudioStreamTerminalTypeHeadphones, source: 42)
        let audio = TestAudio()
        let journal = FileManager.default.temporaryDirectory.appendingPathComponent("voiceduck-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: journal) }
        let controller = DuckingController(journalURL: journal, audio: audio)

        func select(_ device: OutputDevice, at time: Double) {
            let key = device.route.preferenceKey
            if audio.volumes[key] == nil { audio.volumes[key] = 0.5 }
            audio.available[device.route.uid] = device
            audio.current = device
            controller.update(enabled: true, limit: 0.125, input: true, now: time)
        }

        select(builtIn, at: 1)
        controller.advanceFade(now: 1.05)
        precondition(audio.volume(of: builtIn) == 0.3125)
        select(wired, at: 1.06)
        controller.advanceFade(now: 1.1)
        precondition(audio.volume(of: builtIn) == 0.5 && audio.volume(of: wired) == 0.5)
        precondition(!audio.writes.contains(wired.route.preferenceKey))

        select(external, at: 2)
        controller.advanceFade(now: 2.12)
        precondition(audio.volume(of: external) == 0.125)
        select(unknown, at: 2.2)
        precondition(audio.volume(of: external) == 0.5 && !controller.isFading)
        controller.outputOverrides[unknown.route.preferenceKey] = .speaker
        select(unknown, at: 2.4)
        controller.advanceFade(now: 2.52)
        precondition(audio.volume(of: unknown) == 0.125)
        controller.finishSession()

        select(switchableSpeaker, at: 3)
        controller.advanceFade(now: 3.05)
        audio.available[switchableEarphones.route.uid] = switchableEarphones
        audio.current = switchableEarphones
        controller.advanceFade(now: 3.09)
        select(switchableEarphones, at: 3.1)
        precondition(!controller.isFading && audio.volume(of: switchableEarphones) == 0.5)
        precondition(!audio.writes.contains(switchableEarphones.route.preferenceKey))
        select(switchableSpeaker, at: 4)
        controller.advanceFade(now: 4.12)
        controller.finishSession()
        precondition(audio.volume(of: switchableSpeaker) == 0.5)
        print("Passed classification, route changes during fade, headset volume protection, and per-output override")
    }

    private static func checkRealHeadphones() {
        let audio = ReadOnlyHardware()
        guard let output = audio.defaultOutput(), output.isBluetooth else {
            fatalError("Bluetooth headphones must be the current output for this check")
        }
        let catalog = BluetoothOutputCatalog()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let kind = catalog.kind(for: output) {
                precondition(kind == .headphones)
                let original = audio.volume(of: output)
                let journal = FileManager.default.temporaryDirectory.appendingPathComponent("voiceduck-\(UUID()).json")
                defer { try? FileManager.default.removeItem(at: journal) }
                let controller = DuckingController(journalURL: journal, audio: audio)
                controller.update(enabled: true, limit: 0.125, input: true, now: 1)
                controller.advanceFade(now: 1.11)
                controller.update(enabled: true, limit: 0.125, input: false, now: 2)
                precondition(controller.status == .headphones && audio.writeCount == 0)
                precondition(original != nil && audio.volume(of: output) == original)
                print("Connected Bluetooth output confirmed as headphones, no volume writes during simulated capture: \(original!)")
                return
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        fatalError("System profile did not report a connected headphone")
    }
}
