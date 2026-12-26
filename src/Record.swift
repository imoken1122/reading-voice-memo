import AVFoundation
import Darwin
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard CommandLine.arguments.count == 3,
      let seconds = Double(CommandLine.arguments[2]),
      seconds.isFinite, (1...120).contains(seconds) else {
    fail("Usage: ReadingMemoRecord OUTPUT.wav SECONDS (1–120)")
}

let output = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
guard output.pathExtension.lowercased() == "wav",
      !FileManager.default.fileExists(atPath: output.path) else {
    fail("Specify a new .wav file in an existing directory.")
}
let temporary = output.deletingLastPathComponent()
    .appendingPathComponent(".recording-\(UUID().uuidString).wav")

let consent = DispatchSemaphore(value: 0)
AVCaptureDevice.requestAccess(for: .audio) { allowed in
    guard allowed else {
        fail("Enable microphone access for the invoking app in System Settings → Privacy & Security → Microphone.")
    }
    consent.signal()
}
consent.wait()

do {
    let recorder = try AVAudioRecorder(url: temporary, settings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 16_000,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
    ])
    guard recorder.record(forDuration: seconds) else {
        fail("Recording could not start. Check the microphone and output directory.")
    }
    print("Recording for \(seconds) seconds…")
    Thread.sleep(forTimeInterval: seconds)
    recorder.stop()
    let audio = try AVAudioFile(forReading: temporary)
    guard Double(audio.length) / audio.fileFormat.sampleRate >= seconds - 0.5 else {
        fail("Recording ended early. Partial audio is at \(temporary.path)")
    }
    try FileManager.default.moveItem(at: temporary, to: output)
    print(output.path)
} catch {
    fail("Recording failed: \(error). Temporary path: \(temporary.path)")
}
