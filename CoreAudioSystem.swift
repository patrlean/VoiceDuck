import AudioToolbox
import CoreAudio
import Foundation

protocol AudioSystem {
    func microphoneIsActive() -> Bool?
    func defaultOutput() -> OutputDevice?
    func output(withUID uid: String) -> OutputDevice?
    func volume(of device: OutputDevice) -> Float32?
    func setVolume(_ value: Float32, of device: OutputDevice) -> Bool
}

struct CoreAudioSystem: AudioSystem {
    private let system = AudioObjectID(kAudioObjectSystemObject)

    func microphoneIsActive() -> Bool? {
        guard let processes = objectIDs(kAudioHardwarePropertyProcessObjectList, on: system) else { return nil }
        var readStatus = processes.isEmpty
        for process in processes {
            guard let running = word(kAudioProcessPropertyIsRunningInput, on: process) else { continue }
            if running == 0 {
                readStatus = true
                continue
            }

            // Core Audio also reports system-audio taps as active input. A private tap
            // can have no input device visible here, and a public tap can use an aggregate.
            guard let devices = objectIDs(kAudioProcessPropertyDevices, on: process, scope: kAudioDevicePropertyScopeInput) else { continue }
            readStatus = true
            if devices.contains(where: hasCaptureInput) { return true }
        }
        return readStatus ? false : nil
    }

    private func hasCaptureInput(_ device: AudioObjectID) -> Bool {
        if word(kAudioDevicePropertyTransportType, on: device) == kAudioDeviceTransportTypeAggregate {
            let subdevices = objectIDs(kAudioAggregateDevicePropertyActiveSubDeviceList, on: device) ?? []
            return subdevices.contains(where: hasInputStreams)
        }
        return hasInputStreams(device)
    }

    private func hasInputStreams(_ device: AudioObjectID) -> Bool {
        var address = property(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    func defaultOutput() -> OutputDevice? {
        guard let id = word(kAudioHardwarePropertyDefaultOutputDevice, on: system) else { return nil }
        return output(forID: id)
    }

    func output(withUID uid: String) -> OutputDevice? {
        var qualifier: CFString = uid as CFString
        var address = property(kAudioHardwarePropertyTranslateUIDToDevice)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &qualifier) { pointer in
            AudioObjectGetPropertyData(
                system, &address, UInt32(MemoryLayout<CFString>.size), pointer, &size, &id
            )
        }
        return status == noErr ? output(forID: id) : nil
    }

    func volume(of device: OutputDevice) -> Float32? {
        guard let selector = device.volumeSelector else { return nil }
        var address = property(selector, scope: kAudioDevicePropertyScopeOutput)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(device.id, &address, 0, nil, &size, &value)
        return status == noErr && value.isFinite && (0...1).contains(value) ? value : nil
    }

    func setVolume(_ value: Float32, of device: OutputDevice) -> Bool {
        guard let selector = device.volumeSelector else { return false }
        var address = property(selector, scope: kAudioDevicePropertyScopeOutput)
        var value = value
        return AudioObjectSetPropertyData(
            device.id, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value
        ) == noErr
    }

    private func output(forID id: AudioDeviceID) -> OutputDevice? {
        guard id != kAudioObjectUnknown, let uid = string(kAudioDevicePropertyDeviceUID, on: id) else { return nil }

        let outputScope = kAudioDevicePropertyScopeOutput
        let source = word(kAudioDevicePropertyDataSource, on: id, scope: outputScope)
        let streams = objectIDs(kAudioDevicePropertyStreams, on: id, scope: outputScope) ?? []

        let selectors = [kAudioDevicePropertyVolumeScalar, kAudioHardwareServiceDeviceProperty_VirtualMainVolume]
        let selector = selectors.first { selector in
            var address = property(selector, scope: kAudioDevicePropertyScopeOutput)
            var writable: DarwinBoolean = false
            return AudioObjectIsPropertySettable(id, &address, &writable) == noErr && writable.boolValue
        }
        return OutputDevice(
            id: id,
            route: OutputRoute(uid: uid, source: source),
            name: string(kAudioObjectPropertyName, on: id) ?? "",
            transport: word(kAudioDevicePropertyTransportType, on: id),
            terminals: streams.compactMap { word(kAudioStreamPropertyTerminalType, on: $0) },
            volumeSelector: selector
        )
    }

    private func string(_ selector: AudioObjectPropertySelector, on id: AudioObjectID) -> String? {
        var address = property(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private func word(
        _ selector: AudioObjectPropertySelector,
        on id: AudioObjectID,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32? {
        var address = property(selector, scope: scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private func objectIDs(
        _ selector: AudioObjectPropertySelector,
        on id: AudioObjectID,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID]? {
        var address = property(selector, scope: scope)
        var size: UInt32 = 0
        let stride = MemoryLayout<AudioObjectID>.stride
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr,
              Int(size) % stride == 0 else { return nil }
        if size == 0 { return [] }

        var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        let status = ids.withUnsafeMutableBytes { buffer in
            guard let bytes = buffer.baseAddress else { return kAudioHardwareBadPropertySizeError }
            return AudioObjectGetPropertyData(id, &address, 0, nil, &size, bytes)
        }
        return status == noErr ? Array(ids.prefix(Int(size) / stride)) : nil
    }

    private func property(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}
