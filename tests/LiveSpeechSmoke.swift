import AVFoundation
import Foundation

@main
struct LiveSpeechSmoke {
    @MainActor
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { throw CocoaError(.fileReadInvalidFileName) }
        let source = URL(fileURLWithPath: args[1])
        let root = URL(fileURLWithPath: args[2], isDirectory: true)
        let location = MemoLocation(audioDirectory: root.appendingPathComponent("audio"))
        let audio = try AVAudioFile(forReading: source, commonFormat: .pcmFormatInt16, interleaved: true)
        precondition(audio.length > 0 && audio.processingFormat == RecordingWriter.format)
        print("Preparing Japanese on-device transcription")
        _ = try await LiveSpeech.prepare()
        print("Japanese assets ready")

        let writer = try RecordingWriter(in: location, inputFormat: audio.processingFormat)
        let (stream, input) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)
        var captureStopped = false
        var resultWhileRecording = false
        var provisionalWhileRecording = false
        let playback = Task {
            defer { input.finish() }
            while audio.framePosition < audio.length {
                let size: AVAudioFrameCount = 1_600
                let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: size)!
                try audio.read(into: buffer, frameCount: size)
                guard buffer.frameLength > 0 else { break }
                try writer.append(buffer) { input.yield($0) }
                try await Task.sleep(for: .milliseconds(100))
            }
            captureStopped = true
            return try writer.finish()
        }
        defer { playback.cancel() }
        let text = try await LiveSpeech.transcribe(stream) { confirmed, draft in
            if !captureStopped && !(confirmed + draft).isEmpty { resultWhileRecording = true }
            if !captureStopped && !draft.isEmpty { provisionalWhileRecording = true }
        }
        let recorded = try await playback.value
        precondition(resultWhileRecording, "Expected a transcription update before capture stopped.")
        precondition(provisionalWhileRecording, "Expected provisional text before capture stopped.")
        precondition(!text.isEmpty)
        try location.save(text: text, for: recorded)
        let saved = try String(contentsOf: location.transcript(for: recorded), encoding: .utf8)
        precondition(saved == text)
        let original = try AVAudioFile(forReading: recorded)
        precondition(original.length == audio.length)
        let reopened = try location.archive()
        precondition(reopened == text)
        print("Received provisional text during input; saved matching WAV and text.")
        print(text)
    }
}
