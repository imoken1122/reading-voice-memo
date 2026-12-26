import AVFoundation
import Foundation

enum CaptureError: LocalizedError {
    case unavailableInput, empty, conversion

    var errorDescription: String? {
        switch self {
        case .unavailableInput: "マイクの入力形式を取得できませんでした。"
        case .empty: "音声フレームがありません。一時ファイルを保持しました。"
        case .conversion: "音声の形式変換に失敗しました。"
        }
    }
}

final class PCMConverter {
    private let converter: AVAudioConverter?
    private let format: AVAudioFormat

    init(from source: AVAudioFormat, to destination: AVAudioFormat) throws {
        format = destination
        if source == destination {
            converter = nil
        } else {
            guard let converter = AVAudioConverter(from: source, to: destination) else {
                throw CaptureError.conversion
            }
            self.converter = converter
        }
    }

    func convert(_ input: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer? {
        guard let converter else { return input }
        let frames = ceil(Double(input.frameLength) * format.sampleRate / input.format.sampleRate)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames) + 512) else {
            throw CaptureError.conversion
        }
        var sent = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, status in
            if sent {
                status.pointee = .noDataNow
                return nil
            }
            sent = true
            status.pointee = .haveData
            return input
        }
        if status == .error { throw error.map { $0 as Error } ?? CaptureError.conversion }
        return output.frameLength > 0 ? output : nil
    }
}

struct MemoLocation: Equatable {
    let audioDirectory: URL

    var sessionDirectory: URL {
        audioDirectory.deletingLastPathComponent()
    }

    var transcriptDirectory: URL {
        sessionDirectory.appendingPathComponent("transcripts", isDirectory: true)
    }

    var memoFile: URL {
        sessionDirectory.appendingPathComponent("memo.txt")
    }

    func transcript(for recording: URL) -> URL {
        transcriptDirectory.appendingPathComponent(recording.deletingPathExtension().lastPathComponent + ".txt")
    }

    func save(text: String, for recording: URL, updateMemo: Bool = true) throws {
        guard FileManager.default.fileExists(atPath: recording.path) else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: transcriptDirectory, withIntermediateDirectories: true)
        try text.write(to: transcript(for: recording), atomically: true, encoding: .utf8)
        if updateMemo, !text.isEmpty, FileManager.default.fileExists(atPath: memoFile.path) {
            let existing = try String(contentsOf: memoFile, encoding: .utf8)
            try Self.appendParagraph(existing, text).write(to: memoFile, atomically: true, encoding: .utf8)
        }
    }

    func saveMemo(_ text: String) throws {
        try FileManager.default.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)
        try text.write(to: memoFile, atomically: true, encoding: .utf8)
    }

    func archive() throws -> String {
        do {
            return try String(contentsOf: memoFile, encoding: .utf8)
        } catch CocoaError.fileReadNoSuchFile {
            // Fall back to joining per-recording transcripts until the memo is edited.
        }
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: transcriptDirectory,
                                                                includingPropertiesForKeys: nil,
                                                                options: .skipsHiddenFiles)
        } catch CocoaError.fileReadNoSuchFile {
            return ""
        }
        return try files.filter { $0.pathExtension == "txt" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { try String(contentsOf: $0, encoding: .utf8) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    static func paragraphSeparator(after existing: String) -> String {
        guard !existing.isEmpty else { return "" }
        if existing.hasSuffix("\n\n") { return "" }
        if existing.hasSuffix("\n") { return "\n" }
        return "\n\n"
    }

    static func appendParagraph(_ existing: String, _ addition: String) -> String {
        guard !addition.isEmpty else { return existing }
        guard !existing.isEmpty else { return addition }
        return existing + paragraphSeparator(after: existing) + addition
    }
}

final class RecordingWriter: @unchecked Sendable {
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    let destination: URL
    private let temporary: URL
    private let lock = NSLock()
    private let converter: PCMConverter
    private var file: AVAudioFile?
    private var writeError: Error?

    init(in location: MemoLocation, inputFormat: AVAudioFormat) throws {
        try FileManager.default.createDirectory(at: location.audioDirectory, withIntermediateDirectories: true)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let name = "\(formatter.string(from: Date()))_\(UUID().uuidString)"
        destination = location.audioDirectory.appendingPathComponent(name + ".wav")
        temporary = location.audioDirectory.appendingPathComponent("." + name + ".partial.wav")
        converter = try PCMConverter(from: inputFormat, to: Self.format)
        file = try AVAudioFile(forWriting: temporary, settings: Self.format.settings,
                               commonFormat: .pcmFormatInt16, interleaved: true)
    }

    func append(_ input: AVAudioPCMBuffer, deliver: (AVAudioPCMBuffer) -> Void) throws {
        try lock.withLock {
            guard let file, writeError == nil else { return }
            do {
                if let pcm = try converter.convert(input) {
                    try file.write(from: pcm)
                    if pcm === input {
                        guard let copy = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: pcm.frameLength),
                              let destination = copy.int16ChannelData?[0],
                              let source = pcm.int16ChannelData?[0] else { throw CaptureError.conversion }
                        copy.frameLength = pcm.frameLength
                        destination.update(from: source, count: Int(pcm.frameLength))
                        deliver(copy)
                    } else {
                        deliver(pcm)
                    }
                }
            } catch {
                writeError = error
                throw error
            }
        }
    }

    func finish() throws -> URL {
        try lock.withLock {
            file = nil
            if let writeError { throw writeError }
            guard try AVAudioFile(forReading: temporary).length > 0 else { throw CaptureError.empty }
            try FileManager.default.moveItem(at: temporary, to: destination)
            return destination
        }
    }
}

final class MemoCapture {
    private struct Recording {
        let id: UUID
        let engine: AVAudioEngine
        let writer: RecordingWriter?
        let input: AsyncStream<AVAudioPCMBuffer>.Continuation
    }

    private var recording: Recording?
    var isRecording: Bool { recording != nil }
    var onFailure: ((String) -> Void)?

    func start(in location: MemoLocation) throws -> (URL, AsyncStream<AVAudioPCMBuffer>) {
        let engine = AVAudioEngine()
        let source = engine.inputNode
        let format = source.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw CaptureError.unavailableInput }
        let writer = try RecordingWriter(in: location, inputFormat: format)
        let id = UUID()
        let (stream, input) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)
        source.installTap(onBus: 0, bufferSize: 2_048, format: format) { [weak self] buffer, _ in
            do { try writer.append(buffer) { input.yield($0) } }
            catch {
                DispatchQueue.main.async {
                    guard let self, self.recording?.id == id else { return }
                    _ = try? self.stop()
                    self.onFailure?("録音の書き込みに失敗しました。一時ファイルを保持しました。\(error.localizedDescription)")
                }
            }
        }
        do { try engine.start() }
        catch {
            source.removeTap(onBus: 0)
            input.finish()
            throw error
        }
        recording = Recording(id: id, engine: engine, writer: writer, input: input)
        return (writer.destination, stream)
    }

    func startLiveOnly() throws -> AsyncStream<AVAudioPCMBuffer> {
        let engine = AVAudioEngine()
        let source = engine.inputNode
        let format = source.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw CaptureError.unavailableInput }
        let converter = try PCMConverter(from: format, to: RecordingWriter.format)
        let id = UUID()
        let (stream, input) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)
        source.installTap(onBus: 0, bufferSize: 2_048, format: format) { [weak self] buffer, _ in
            do {
                if let pcm = try converter.convert(buffer) {
                    if pcm === buffer {
                        guard let copy = AVAudioPCMBuffer(pcmFormat: RecordingWriter.format, frameCapacity: pcm.frameLength),
                              let destination = copy.int16ChannelData?[0],
                              let sourceData = pcm.int16ChannelData?[0] else { throw CaptureError.conversion }
                        copy.frameLength = pcm.frameLength
                        destination.update(from: sourceData, count: Int(pcm.frameLength))
                        input.yield(copy)
                    } else {
                        input.yield(pcm)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self, self.recording?.id == id else { return }
                    _ = try? self.stop()
                    self.onFailure?("音声の形式変換に失敗しました。\(error.localizedDescription)")
                }
            }
        }
        do { try engine.start() }
        catch {
            source.removeTap(onBus: 0)
            input.finish()
            throw error
        }
        recording = Recording(id: id, engine: engine, writer: nil, input: input)
        return stream
    }

    func stopSpeechInput() { recording?.input.finish() }

    func stop() throws -> URL? {
        guard let current = recording else { return nil }
        recording = nil
        current.engine.stop()
        current.engine.inputNode.removeTap(onBus: 0)
        defer { current.input.finish() }
        return try current.writer?.finish()
    }
}
