import Foundation

final class DuckingController {
    enum Status: String {
        case paused = "已暂停"
        case waiting = "等待语音输入"
        case lowered = "麦克风使用中 · 已降低音量"
        case alreadyQuiet = "麦克风使用中 · 音量已低于上限"
        case manualVolume = "麦克风使用中 · 已保留手动音量"
        case headphones = "耳机输出 · 保持原音量"
        case unknownOutput = "输出类型未识别 · 保持原音量"
        case noVolumeControl = "当前输出设备无法调节音量"
        case adjustmentFailed = "暂时无法降低音量"
        case detectionUnavailable = "暂时无法读取麦克风状态"
    }

    private struct RestorePoint: Codable {
        let original: Float32
        var lowered: Float32
        var pending: Float32?
        var route: OutputRoute?
    }

    private struct Fade {
        let route: OutputRoute
        let start: TimeInterval
        let original: Float32
        let limit: Float32
    }

    let audio: any AudioSystem
    var outputOverrides: [String: OutputKind] = [:]
    private let bluetooth = BluetoothOutputCatalog()
    private let journalURL: URL
    private var restorePoints: [String: RestorePoint] = [:]
    private var lastInputAt: TimeInterval?
    private var attemptedOutput: OutputRoute?
    private var fade: Fade?
    private(set) var status: Status = .waiting
    var isFading: Bool { fade != nil }

    init(journalURL: URL, audio: any AudioSystem = CoreAudioSystem()) {
        self.journalURL = journalURL
        self.audio = audio
        if let data = try? Data(contentsOf: journalURL),
           let saved = try? JSONDecoder().decode([String: RestorePoint].self, from: data) {
            restorePoints = saved.filter { _, point in
                (0...1).contains(point.lowered) && (point.lowered...1).contains(point.original)
            }
        }
        restoreVolumes()
    }

    func automaticKind(for output: OutputDevice) -> OutputKind {
        output.inferredKind(bluetoothKind: bluetooth.kind(for: output))
    }

    private func kind(for output: OutputDevice) -> OutputKind {
        outputOverrides[output.route.preferenceKey] ?? automaticKind(for: output)
    }

    func update(enabled: Bool, limit: Float32) {
        let input = enabled ? audio.microphoneIsActive() : false
        update(enabled: enabled, limit: limit, input: input, now: ProcessInfo.processInfo.systemUptime)
    }

    func update(enabled: Bool, limit: Float32, input: Bool?, now: TimeInterval) {
        if input == true { lastInputAt = now }
        let inputRecentlyActive = lastInputAt.map { now - $0 < 0.5 } ?? false
        let output = enabled ? audio.defaultOutput() : nil
        let outputKind = output.map { kind(for: $0) }

        guard enabled, inputRecentlyActive else {
            finishSession()
            status = enabled ? (input == nil ? .detectionUnavailable : .waiting) : .paused
            if enabled, input != nil, outputKind == .headphones { status = .headphones }
            return
        }

        if attemptedOutput != output?.route {
            attemptedOutput = nil
            fade = nil
        }
        guard let output else {
            restoreVolumes()
            status = .noVolumeControl
            return
        }
        guard outputKind == .speaker else {
            fade = nil
            attemptedOutput = nil
            restoreVolumes()
            status = outputKind == .headphones ? .headphones : .unknownOutput
            return
        }

        let key = output.route.preferenceKey
        restoreVolumes(except: key)

        if attemptedOutput == output.route {
            if isFading { return }
            if let point = restorePoints[key], let current = audio.volume(of: output),
               !matches(current, point.lowered) {
                forget(key)
                status = .manualVolume
            }
            return
        }

        if restorePoints[key] != nil { restoreVolumes() }
        guard restorePoints[key] == nil else {
            status = .adjustmentFailed
            return
        }
        guard output.volumeSelector != nil else {
            status = .noVolumeControl
            return
        }
        guard let original = audio.volume(of: output) else {
            status = .adjustmentFailed
            return
        }

        attemptedOutput = output.route
        guard original > limit else {
            status = .alreadyQuiet
            return
        }

        fade = Fade(route: output.route, start: now, original: original, limit: limit)
    }

    func advanceFade(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let fade else { return }
        guard let output = audio.defaultOutput(), output.route == fade.route, kind(for: output) == .speaker else {
            self.fade = nil
            attemptedOutput = nil
            restoreVolumes()
            return
        }

        let key = output.route.preferenceKey
        let previousPoint = restorePoints[key]
        var point = previousPoint ?? RestorePoint(original: fade.original, lowered: fade.original, route: output.route)
        guard let current = audio.volume(of: output) else {
            self.fade = nil
            status = .adjustmentFailed
            return
        }
        guard matches(current, point.lowered) else {
            self.fade = nil
            forget(key)
            status = .manualVolume
            return
        }

        let duration = 0.1
        let finished = now >= fade.start + duration
        let fraction = Float32(min(1, max(0, (now - fade.start) / duration)))
        let blend = fraction * fraction * (3 - 2 * fraction)
        let target = finished ? fade.limit : fade.original + (fade.limit - fade.original) * blend

        // Either the last value or the in-flight value may still be on the device after a crash.
        point.pending = target
        restorePoints[key] = point
        guard saveJournal(), audio.setVolume(target, of: output) else {
            restorePoints[key] = previousPoint
            _ = saveJournal()
            self.fade = nil
            status = .adjustmentFailed
            return
        }

        point.lowered = audio.volume(of: output) ?? target
        point.pending = nil
        restorePoints[key] = point
        if finished || !matches(point.lowered, target) {
            _ = saveJournal()
        }
        if finished {
            self.fade = nil
            status = .lowered
        }
    }

    func finishSession() {
        fade = nil
        lastInputAt = nil
        attemptedOutput = nil
        restoreVolumes()
    }

    private func restoreVolumes(except currentKey: String? = nil) {
        var changed = false
        for (key, point) in restorePoints where key != currentKey {
            guard let device = audio.output(withUID: point.route?.uid ?? key),
                  point.route == nil || device.route == point.route,
                  let volume = audio.volume(of: device) else { continue }
            // When someone changes the volume, their new setting takes precedence.
            let isPending = point.pending.map { matches(volume, $0) } ?? false
            if matches(volume, point.lowered) || isPending {
                if !matches(volume, point.original), !audio.setVolume(point.original, of: device) { continue }
            }
            restorePoints.removeValue(forKey: key)
            changed = true
        }
        if changed { _ = saveJournal() }
    }

    private func forget(_ uid: String) {
        restorePoints.removeValue(forKey: uid)
        _ = saveJournal()
    }

    @discardableResult
    private func saveJournal() -> Bool {
        do {
            if restorePoints.isEmpty {
                if FileManager.default.fileExists(atPath: journalURL.path) {
                    try FileManager.default.removeItem(at: journalURL)
                }
            } else {
                try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(restorePoints).write(to: journalURL, options: .atomic)
            }
            return true
        } catch {
            return false
        }
    }

    private func matches(_ a: Float32, _ b: Float32) -> Bool { abs(a - b) < 0.001 }
}
