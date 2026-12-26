import AppKit
import Foundation

@MainActor
final class SoundCue {
    private let startSound: NSSound?
    private let stopSound: NSSound?

    init() {
        startSound = Self.makeTone(frequency: 740.0, duration: 0.13, volume: 0.18)
        stopSound = Self.makeTone(frequency: 523.25, duration: 0.14, volume: 0.18)
    }

    func playStart() {
        play(startSound)
    }

    func playStop() {
        play(stopSound)
    }

    private func play(_ sound: NSSound?) {
        guard let sound else { return }
        if sound.isPlaying { sound.stop() }
        sound.play()
    }

    static func makeToneData(frequency: Double, duration: Double, volume: Double) -> Data {
        let sampleRate = 44_100
        let frameCount = Int(Double(sampleRate) * duration)
        let dataBytes = frameCount * 2
        var data = Data(capacity: 44 + dataBytes)

        func appendUInt32(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendUInt16(_ value: UInt16) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        // Standard 16-bit mono PCM WAV header
        data.append(contentsOf: "RIFF".utf8)
        appendUInt32(UInt32(36 + dataBytes))
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendUInt32(16)
        appendUInt16(1) // PCM
        appendUInt16(1) // mono
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(sampleRate * 2))
        appendUInt16(2)
        appendUInt16(16)
        data.append(contentsOf: "data".utf8)
        appendUInt32(UInt32(dataBytes))

        let attack = 0.005
        let release = 0.015
        let decayTau = 0.034
        let harmonicTau = 0.014
        let twoPi = 2.0 * Double.pi

        for i in 0..<frameCount {
            let t = Double(i) / Double(sampleRate)
            let envIn = t < attack ? 0.5 * (1.0 - cos(Double.pi * t / attack)) : 1.0
            let remaining = duration - t
            let envOut = remaining < release ? max(0.0, remaining / release) : 1.0
            let decay = exp(-t / decayTau)
            let fundamental = sin(twoPi * frequency * t)
            let overtone = 0.14 * sin(twoPi * frequency * 2.0 * t) * exp(-t / harmonicTau)
            let sample = (0.86 * fundamental + overtone) * envIn * envOut * decay * volume
            let clamped = max(-1.0, min(1.0, sample))
            let int16 = Int16((clamped * Double(Int16.max)).rounded())
            appendUInt16(UInt16(bitPattern: int16))
        }
        return data
    }

    private static func makeTone(frequency: Double, duration: Double, volume: Double) -> NSSound? {
        NSSound(data: makeToneData(frequency: frequency, duration: duration, volume: volume))
    }
}
