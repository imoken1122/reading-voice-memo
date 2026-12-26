import AVFoundation
import Foundation

@main
struct LiveSpeechSmoke {
    @MainActor
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 2 else { throw CocoaError(.fileReadInvalidFileName) }
        let source = URL(fileURLWithPath: args[1])
        let audio = try AVAudioFile(forReading: source, commonFormat: .pcmFormatInt16, interleaved: true)
        precondition(audio.length > 0 && audio.processingFormat == LiveCapture.format)
        print("Preparing Japanese on-device transcription")
        _ = try await LiveSpeech.prepare()
        print("Japanese assets ready")

        let (stream, input) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)
        var captureStopped = false
        var provisionalWhileRecording = false
        let playback = Task {
            defer { input.finish() }
            while audio.framePosition < audio.length {
                let size: AVAudioFrameCount = 1_600
                let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: size)!
                try audio.read(into: buffer, frameCount: size)
                guard buffer.frameLength > 0 else { break }
                input.yield(buffer)
                try await Task.sleep(for: .milliseconds(100))
            }
            captureStopped = true
        }
        defer { playback.cancel() }
        let text = try await LiveSpeech.transcribe(stream) { _, draft in
            if !captureStopped && !draft.isEmpty { provisionalWhileRecording = true }
        }
        try await playback.value
        precondition(provisionalWhileRecording, "Expected provisional text before capture stopped.")
        precondition(!text.isEmpty)
        print("Received provisional text during input.")
        print(text)
    }
}
