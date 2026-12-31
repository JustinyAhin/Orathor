import AVFoundation
import CTinyASR
import os

@Observable
final class TinyASRService: TranscriptionService {
    private(set) var transcribedText = ""
    private(set) var isTranscribing = false

    private let decoder: TinyASRDecoder
    private nonisolated let input = OSAllocatedUnfairLock<AsyncStream<AVAudioPCMBuffer>.Continuation?>(
        initialState: nil)
    private var recognition: Task<TranscriptionStopResult, Never>?

    init(language: TinyASRLanguage) {
        decoder = TinyASRDecoder(language: language.rawValue, model: language.model)
    }

    func startTranscribing() async throws {
        guard !isTranscribing else { return }
        transcribedText = ""
        isTranscribing = true
        let (audio, continuation) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)
        input.withLock { $0 = continuation }
        recognition = Task { [weak self, decoder] in
            do {
                try await decoder.recognize(audio) { [weak self] text in
                    if !Task.isCancelled { self?.transcribedText = text }
                }
                return .completed
            } catch {
                DiagnosticLogger.shared.log("TinyASR: \(error.localizedDescription)")
                return .failed(TranscriptionFailure(kind: .nonRecoverable, message: error.localizedDescription))
            }
        }
    }

    nonisolated func processAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        guard let copy = buffer.copy() as? AVAudioPCMBuffer else { return }
        input.withLock { $0 }?.yield(copy)
    }

    func processAudioData(_ data: Data) {}

    func stopTranscribing() async -> TranscriptionStopResult {
        finishInput()
        let result = await recognition?.value ?? .completed
        recognition = nil
        isTranscribing = false
        return result
    }

    func shutdown() {
        recognition?.cancel()
        finishInput()
        recognition = nil
        isTranscribing = false
    }

    private func finishInput() {
        input.withLock {
            $0?.finish()
            $0 = nil
        }
    }
}

private actor TinyASRDecoder {
    private let language: String
    private let model: String
    private var models: OpaquePointer?

    init(language: String, model: String) {
        self.language = language
        self.model = model
    }

    deinit { tinyasr_free(models) }

    func recognize(
        _ audio: AsyncStream<AVAudioPCMBuffer>,
        update: @MainActor @Sendable (String) -> Void
    ) async throws {
        var error = [CChar](repeating: 0, count: 512)
        if models == nil {
            guard let pack = Bundle.main.path(forResource: model, ofType: "tzf"),
                  let vad = Bundle.main.path(forResource: "silero_vad", ofType: "onnx") else {
                throw failure("Missing TinyASR model files.")
            }
            models = tinyasr_load_file(pack, vad, &error, error.count)
            guard let models else { throw failure(String(cString: error)) }
            tinyasr_set_threads(models, 4)
        }
        guard let session = tinyasr_session_new(models, language, nil, 4, 0, &error, error.count) else {
            throw failure(String(cString: error))
        }
        defer { tinyasr_session_free(session) }
        var converter: AVAudioConverter?
        var transcript = TinyASRTranscript()
        for await buffer in audio {
            try Task.checkCancellation()
            if converter?.inputFormat != buffer.format {
                guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
                    throw failure("Invalid TinyASR audio format.")
                }
                converter = AVAudioConverter(from: buffer.format, to: format)
            }
            guard let converter else { throw failure("Unsupported microphone format.") }
            let pcm = try convert(buffer, using: converter)
            guard pcm.frameLength > 0, let samples = pcm.floatChannelData else { continue }
            let events = tinyasr_session_push(session, samples[0], Int(pcm.frameLength))
            if try transcript.apply(events) {
                await update(transcript.text)
            }
        }
        try Task.checkCancellation()
        _ = try transcript.apply(tinyasr_session_finish(session))
        await update(transcript.committed)
    }

    private func convert(_ input: AVAudioPCMBuffer, using converter: AVAudioConverter) throws -> AVAudioPCMBuffer {
        let frames = ceil(Double(input.frameLength) * 16_000 / input.format.sampleRate)
        guard let output = AVAudioPCMBuffer(
            pcmFormat: converter.outputFormat, frameCapacity: AVAudioFrameCount(frames) + 32
        ) else { throw failure("Could not allocate TinyASR audio buffer.") }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if supplied {
                state.pointee = .noDataNow
                return nil
            }
            supplied = true
            state.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard status != .error else { throw failure("Could not convert microphone audio.") }
        return output
    }

    private func failure(_ message: String) -> TranscriptionFailure {
        TranscriptionFailure(kind: .nonRecoverable, message: message)
    }
}

private nonisolated struct TinyASRTranscript {
    private struct Word: Decodable {
        let text: String
        let join: Bool?
    }

    private struct Event: Decodable {
        let type: String
        let words: [Word]?
        let open: [Word]?
        let tail: [Word]?
    }

    private(set) var committed = ""
    private(set) var text = ""

    mutating func apply(_ json: UnsafePointer<CChar>?) throws -> Bool {
        guard let json else {
            throw TranscriptionFailure(kind: .nonRecoverable, message: "TinyASR returned no result.")
        }
        let events = try JSONDecoder().decode([Event].self, from: Data(bytes: json, count: strlen(json)))
        guard !events.isEmpty else { return false }
        for event in events {
            switch event.type {
            case "commit", "replace":
                if event.type == "replace" { committed = "" }
                append(event.words, to: &committed)
                text = committed
            case "partial":
                text = committed
                append(event.open, to: &text)
                append(event.tail, to: &text)
            default:
                continue
            }
        }
        return true
    }

    private func append(_ words: [Word]?, to text: inout String) {
        for word in words ?? [] {
            if !text.isEmpty && word.join != true { text += " " }
            text += word.text
        }
    }
}
