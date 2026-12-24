import AudioToolbox
import Foundation

enum VoiceOpeningFeedback {
    @MainActor
    static func vibrate() {
        #if !targetEnvironment(simulator)
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        #endif
    }

    static let readyChimeDuration: TimeInterval = 0.18

    /// Two-tone ready chime at 48 kHz mono Float32 for playback through the VPIO audio engine,
    /// so hardware echo cancellation subtracts the chime instead of recording it.
    static let readyChime: [Float] = {
        let rate = 48_000.0
        return (0..<Int(rate * readyChimeDuration)).map { Float(readyChimeSample(at: Double($0) / rate)) }
    }()

    static func readyChimeSample(at t: Double) -> Double {
        let first = t < 0.075 ? tone(at: t, frequency: 587.33, gain: 0.18, decay: 28) : 0
        let second = t >= 0.065 ? tone(at: t - 0.065, frequency: 880, gain: 0.22, decay: 24) : 0
        return first + second
    }

    private static func tone(at t: Double, frequency: Double, gain: Double, decay: Double) -> Double {
        gain * min(1, t / 0.008) * exp(-t * decay) * sin(2 * .pi * frequency * t)
    }
}
