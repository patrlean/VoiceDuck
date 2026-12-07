import Foundation

struct CheckFailed: Error, CustomStringConvertible {
    let description: String
}

private struct SpeakerTestAudio: AudioSystem {
    let system: CoreAudioSystem
    let speaker: OutputDevice

    func microphoneIsActive() -> Bool? { system.microphoneIsActive() }
    func defaultOutput() -> OutputDevice? { speaker }
    func output(withUID uid: String) -> OutputDevice? { system.output(withUID: uid) }
    func volume(of device: OutputDevice) -> Float32? { system.volume(of: device) }
    func setVolume(_ value: Float32, of device: OutputDevice) -> Bool { system.setVolume(value, of: device) }
}

@main
struct CheckController {
    static func main() throws {
        let system = CoreAudioSystem()
        let audio: any AudioSystem
        if CommandLine.arguments.contains("--built-in-test") {
            guard let speaker = system.output(withUID: "BuiltInSpeakerDevice") else {
                throw CheckFailed(description: "Built-in speaker was not found")
            }
            audio = SpeakerTestAudio(system: system, speaker: speaker)
        } else {
            audio = system
        }
        if let argument = CommandLine.arguments.dropFirst().first, argument != "--built-in-test" {
            guard ["--expect-mic-active", "--expect-mic-inactive"].contains(argument) else {
                throw CheckFailed(description: "Unexpected argument: \(argument)")
            }
            let expected = argument == "--expect-mic-active"
            let actual = audio.microphoneIsActive()
            guard actual == expected else {
                throw CheckFailed(description: "Microphone: expected \(expected), got \(String(describing: actual))")
            }
            print("Microphone active: \(expected)")
            return
        }
        guard let output = audio.defaultOutput(), let original = audio.volume(of: output), original > 0.3 else {
            throw CheckFailed(description: "Current output requires an adjustable volume above 30%")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let journal = folder.appendingPathComponent("test.json")
        defer {
            _ = audio.setVolume(original, of: output)
            try? FileManager.default.removeItem(at: folder)
        }

        func expectVolume(_ expected: Float32, _ context: String) throws {
            let actual = audio.volume(of: output)
            guard let actual, abs(actual - expected) < 0.001 else {
                throw CheckFailed(description: "\(context): expected \(expected), got \(String(describing: actual))")
            }
            print("\(context): \(actual)")
        }

        func update(_ controller: DuckingController, input: Bool, time: Double, limit: Float32 = 0.125, enabled: Bool = true) {
            controller.update(enabled: enabled, limit: limit, input: input, now: time)
        }

        let controller = DuckingController(journalURL: journal, audio: audio)
        update(controller, input: true, time: 1)
        try expectVolume(original, "fade starts from the current level")
        controller.advanceFade(now: 1.03)
        let firstStep = audio.volume(of: output) ?? 0
        controller.advanceFade(now: 1.06)
        let secondStep = audio.volume(of: output) ?? 0
        guard original > firstStep, firstStep > secondStep, secondStep > 0.125, controller.isFading else {
            throw CheckFailed(description: "Fade must pass through descending intermediate levels")
        }
        print("intermediate volume levels: \(firstStep), \(secondStep)")
        controller.advanceFade(now: 1.1)
        try expectVolume(0.125, "fade reaches the limit at 100 milliseconds")
        update(controller, input: false, time: 1.3)
        try expectVolume(0.125, "brief microphone gap")
        update(controller, input: false, time: 1.6)
        try expectVolume(original, "voice input ended")

        update(controller, input: true, time: 2)
        controller.advanceFade(now: 2.05)
        update(controller, input: true, time: 2.06, enabled: false)
        try expectVolume(original, "monitor paused")
        controller.advanceFade(now: 2.1)
        try expectVolume(original, "paused fade cannot write again")

        update(controller, input: true, time: 3)
        controller.advanceFade(now: 3.04)
        _ = audio.setVolume(0.25, of: output)
        controller.advanceFade(now: 3.07)
        update(controller, input: false, time: 3.6)
        try expectVolume(0.25, "manual volume retained during a fade")

        update(controller, input: true, time: 4, limit: 0.25)
        try expectVolume(0.25, "volume already within limit")
        controller.finishSession()

        update(controller, input: true, time: 5, limit: 0)
        controller.advanceFade(now: 5.05)
        _ = DuckingController(journalURL: journal, audio: audio)
        try expectVolume(0.25, "relaunch restored a partially faded volume")
        controller.finishSession()

        update(controller, input: true, time: 6, limit: 0)
        controller.advanceFade(now: 6.1)
        try expectVolume(0, "mute preset")
        controller.finishSession()
        try expectVolume(0.25, "volume restored after mute")
        guard !FileManager.default.fileExists(atPath: journal.path) else {
            throw CheckFailed(description: "The recovery file was not cleared")
        }
    }
}
