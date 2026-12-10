import Observation

/// Volume e luminosità regolabili dall'isola (slider compatti e HUD trascinabile).
/// Il volume è osservato da CoreAudio; la luminosità viene letta solo quando un controllo compare.
@MainActor
@Observable
final class SystemControls {
    private(set) var brightness: Double = 0

    @ObservationIgnored private let audio: AudioOutputController
    @ObservationIgnored private let display: DisplayBrightnessController

    init(audio: AudioOutputController, display: DisplayBrightnessController) {
        self.audio = audio
        self.display = display
    }

    var volume: Double { Double(audio.state.volume) }
    var isMuted: Bool { audio.state.isMuted }
    var supportsVolume: Bool { audio.supportsVolume }
    var supportsBrightness: Bool { display.isAvailable }
    var outputSymbol: String { audio.outputSymbol }
    var outputName: String { audio.outputName }
    var isBluetoothOutput: Bool { audio.isBluetoothOutput }

    func setVolume(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        if clamped > 0, audio.state.isMuted {
            audio.setMuted(false)
        }
        audio.setVolume(Float(clamped))
    }

    func refreshBrightness() {
        if let level = display.level() {
            brightness = Double(level)
        }
    }

    func setBrightness(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        display.setLevel(Float(clamped))
        brightness = clamped
    }
}
