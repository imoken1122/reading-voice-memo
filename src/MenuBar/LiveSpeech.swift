import AVFoundation
import Speech

enum LiveSpeechError: LocalizedError {
    case japaneseUnavailable, incompatibleFormat

    var errorDescription: String? {
        switch self {
        case .japaneseUnavailable: "このMacでは日本語のライブ文字起こしを利用できません。"
        case .incompatibleFormat: "ライブ文字起こしに対応する音声形式が見つかりませんでした。"
        }
    }
}

@MainActor
enum LiveSpeech {
    private static var preparation: Task<Locale, Error>?

    static func prepare(onLoading: () -> Void = {}) async throws -> Locale {
        if let preparation { return try await preparation.value }
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ja-JP"))
        else { throw LiveSpeechError.japaneseUnavailable }
        // Check again after the locale lookup, which can suspend.
        if let preparation { return try await preparation.value }
        let probe = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        onLoading()
        let task = Task {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
                try await request.downloadAndInstall()
            }
            return locale
        }
        preparation = task
        do { return try await task.value }
        catch {
            preparation = nil
            throw error
        }
    }

    static func transcribe(
        _ source: AsyncStream<AVAudioPCMBuffer>,
        onLoading: () -> Void = {},
        onReady: () -> Void = {},
        onUpdate: (String, String) -> Void
    ) async throws -> String {
        let locale = try await prepare(onLoading: onLoading)
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber], considering: RecordingWriter.format)
        else { throw LiveSpeechError.incompatibleFormat }
        let convert = try PCMConverter(from: RecordingWriter.format, to: format)
        let (inputs, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        try await analyzer.prepareToAnalyze(in: format)
        onReady()

        let feed = Task {
            defer { input.finish() }
            for await buffer in source {
                try Task.checkCancellation()
                if let pcm = try convert.convert(buffer) { input.yield(AnalyzerInput(buffer: pcm)) }
            }
        }
        let analysis = Task {
            do {
                try await analyzer.start(inputSequence: inputs)
                try await feed.value
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                feed.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        }
        defer {
            feed.cancel()
            analysis.cancel()
        }
        return try await withTaskCancellationHandler {
            var committed = ""
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    if result.isFinal {
                        committed += text
                        onUpdate(committed, "")
                    } else {
                        onUpdate(committed, text)
                    }
                }
                try await analysis.value
                try Task.checkCancellation()
                return committed.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            feed.cancel()
            analysis.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
