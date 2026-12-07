import AppKit

@MainActor
final class VoiceDuckApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let defaults = UserDefaults.standard
    private let presets: [(label: String, limit: Float32)] = [("静音", 0), ("12.5%", 0.125), ("25%", 0.25)]
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let stateItem = NSMenuItem()
    private let enabledItem = NSMenuItem()
    private let outputItem = NSMenuItem()
    private let outputChoices: [OutputKind?] = [nil, .speaker, .headphones]
    private var levelItems: [NSMenuItem] = []
    private var timer: Timer?
    private var fadeTimer: DispatchSourceTimer?
    private var sleeping = false
    private var displayedStatus: DuckingController.Status?
    private lazy var controller: DuckingController = {
        let controller = DuckingController(journalURL: journalURL)
        let overrides = defaults.dictionary(forKey: "OutputKinds") as? [String: String] ?? [:]
        controller.outputOverrides = overrides.compactMapValues(OutputKind.init(rawValue:))
        return controller
    }()

    private var journalURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VoiceDuck/VolumeRecovery.json")
    }

    private var enabled: Bool { defaults.bool(forKey: "AutomaticDucking") }

    private var preset: Int {
        let value = defaults.integer(forKey: "VolumePreset")
        return presets.indices.contains(value) ? value : 1
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: ["AutomaticDucking": true, "VolumePreset": 1])
        installMenu()

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(willSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(didWake(_:)), name: NSWorkspace.didWakeNotification, object: nil)

        let timer = Timer(timeInterval: 0.2, target: self, selector: #selector(timerFired(_:)), userInfo: nil, repeats: true)
        timer.tolerance = 0.025
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        fadeTimer?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        controller.finishSession()
    }

    private func installMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        stateItem.isEnabled = false
        menu.addItem(stateItem)
        menu.addItem(.separator())

        enabledItem.title = "自动降低外放音量"
        enabledItem.target = self
        enabledItem.action = #selector(toggleEnabled)
        menu.addItem(enabledItem)

        let volumeMenu = NSMenu()
        for (index, option) in presets.enumerated() {
            let item = NSMenuItem(title: option.label, action: #selector(selectPreset(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            volumeMenu.addItem(item)
            levelItems.append(item)
        }
        let volumeItem = NSMenuItem()
        volumeItem.title = "语音输入时的音量上限"
        volumeItem.submenu = volumeMenu
        menu.addItem(volumeItem)

        outputItem.title = "当前输出设备"
        outputItem.submenu = NSMenu()
        menu.addItem(outputItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出语音降音", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.target = NSApp
        menu.addItem(quitItem)

        statusItem.menu = menu
        updateMenuSelections()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let submenu = outputItem.submenu else { return }
        submenu.removeAllItems()
        guard let output = controller.audio.defaultOutput() else {
            outputItem.title = "当前输出设备"
            outputItem.isEnabled = false
            return
        }

        outputItem.title = output.name.isEmpty ? "当前输出设备" : "当前输出：\(output.name)"
        outputItem.isEnabled = true
        let detected: String
        switch controller.automaticKind(for: output) {
        case .speaker: detected = "扬声器"
        case .headphones: detected = "耳机"
        case .unknown: detected = "未识别"
        }

        let key = output.route.preferenceKey
        let titles = ["自动识别（\(detected)）", "按扬声器处理", "按耳机处理"]
        for (index, title) in titles.enumerated() {
            let item = NSMenuItem(title: title, action: #selector(selectOutputKind(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.representedObject = key
            item.state = controller.outputOverrides[key] == outputChoices[index] ? .on : .off
            submenu.addItem(item)
        }
    }

    @objc private func selectOutputKind(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String,
              controller.audio.defaultOutput()?.route.preferenceKey == key,
              outputChoices.indices.contains(sender.tag) else { return }
        let selected = outputChoices[sender.tag]
        guard controller.outputOverrides[key] != selected else { return }

        controller.finishSession()
        controller.outputOverrides[key] = selected
        defaults.set(controller.outputOverrides.mapValues(\.rawValue), forKey: "OutputKinds")
        tick()
    }

    private func updateMenuSelections() {
        enabledItem.state = enabled ? .on : .off
        for item in levelItems { item.state = item.tag == preset ? .on : .off }
    }

    @objc private func toggleEnabled() {
        defaults.set(!enabled, forKey: "AutomaticDucking")
        updateMenuSelections()
        tick()
    }

    @objc private func selectPreset(_ sender: NSMenuItem) {
        guard sender.tag != preset else { return }
        defaults.set(sender.tag, forKey: "VolumePreset")
        controller.finishSession()
        updateMenuSelections()
        tick()
    }

    @objc private func willSleep(_ notification: Notification) {
        sleeping = true
        controller.finishSession()
        updateFadeTimer()
    }

    @objc private func didWake(_ notification: Notification) {
        sleeping = false
        tick()
    }

    @objc private func timerFired(_ timer: Timer) { tick() }

    private func tick() {
        guard !sleeping else { return }
        controller.update(enabled: enabled, limit: presets[preset].limit)
        updateFadeTimer()
        displayStatus()
    }

    private func updateFadeTimer() {
        if controller.isFading {
            guard fadeTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
            timer.schedule(deadline: .now() + .milliseconds(10), repeating: .milliseconds(10), leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in self?.fadeTimerFired() }
            fadeTimer = timer
            timer.activate()
        } else {
            fadeTimer?.cancel()
            fadeTimer = nil
        }
    }

    private func fadeTimerFired() {
        controller.advanceFade()
        updateFadeTimer()
        displayStatus()
    }

    private func displayStatus() {
        guard !controller.isFading else { return }
        let status = controller.status
        guard displayedStatus != status else { return }
        displayedStatus = status
        stateItem.title = status.rawValue

        let symbol: String
        switch status {
        case .paused: symbol = "mic.slash"
        case .lowered: symbol = "speaker.wave.1.fill"
        case .headphones: symbol = "headphones"
        default: symbol = "mic"
        }
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "语音降音")
        statusItem.button?.toolTip = status.rawValue
        statusItem.button?.setAccessibilityLabel("语音降音，\(status.rawValue)")
    }
}

@main
struct VoiceDuck {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = VoiceDuckApp()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
