import AVFoundation
import Foundation

enum CaptureError: LocalizedError {
    case unavailableInput, conversion

    var errorDescription: String? {
        switch self {
        case .unavailableInput: "マイクの入力形式を取得できませんでした。"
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

final class LiveCapture {
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    private struct StreamSession {
        let id: UUID
        let engine: AVAudioEngine
        let input: AsyncStream<AVAudioPCMBuffer>.Continuation
    }

    private var session: StreamSession?
    var isRecording: Bool { session != nil }
    var onFailure: ((String) -> Void)?

    func start() throws -> AsyncStream<AVAudioPCMBuffer> {
        let engine = AVAudioEngine()
        let source = engine.inputNode
        let inputFormat = source.outputFormat(forBus: 0)
        guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else { throw CaptureError.unavailableInput }
        let converter = try PCMConverter(from: inputFormat, to: Self.format)
        let id = UUID()
        let (stream, input) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)

        source.installTap(onBus: 0, bufferSize: 2_048, format: inputFormat) { [weak self] buffer, _ in
            do {
                guard let pcm = try converter.convert(buffer) else { return }
                if pcm === buffer {
                    guard let copy = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: pcm.frameLength),
                          let destination = copy.int16ChannelData?[0],
                          let sourceData = pcm.int16ChannelData?[0] else { throw CaptureError.conversion }
                    copy.frameLength = pcm.frameLength
                    destination.update(from: sourceData, count: Int(pcm.frameLength))
                    input.yield(copy)
                } else {
                    input.yield(pcm)
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self, self.session?.id == id else { return }
                    self.stop()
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

        session = StreamSession(id: id, engine: engine, input: input)
        return stream
    }

    func stop() {
        guard let current = session else { return }
        session = nil
        current.engine.stop()
        current.engine.inputNode.removeTap(onBus: 0)
        current.input.finish()
    }
}
