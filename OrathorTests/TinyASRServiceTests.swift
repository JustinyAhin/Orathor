import AVFoundation
import XCTest
@testable import Orathor

final class TinyASRServiceTests: XCTestCase {
    @MainActor
    func testFrenchDictationAndSessionReset() async throws {
        let recording = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("aiff")
        let speech = Process()
        speech.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        speech.arguments = [
            "-v", "Thomas", "-o", recording.path,
            "Bonjour tout le monde. Je voudrais prendre un café demain matin à Paris."
        ]
        try speech.run()
        speech.waitUntilExit()
        try XCTSkipUnless(speech.terminationStatus == 0, "The French system voice Thomas is unavailable.")
        defer {
            do { try FileManager.default.removeItem(at: recording) }
            catch { XCTFail(error.localizedDescription) }
        }

        let service = TinyASRService(language: .french)
        try await service.startTranscribing()
        let file = try AVAudioFile(forReading: recording)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024))
        while file.framePosition < file.length {
            try file.read(into: buffer)
            service.processAudioBuffer(buffer)
        }
        let result = await service.stopTranscribing()
        XCTAssertEqual(result, .completed)
        XCTAssertTrue(service.transcribedText.localizedCaseInsensitiveContains("bonjour"))
        XCTAssertTrue(service.transcribedText.localizedCaseInsensitiveContains("Paris"))

        try await service.startTranscribing()
        let secondResult = await service.stopTranscribing()
        XCTAssertEqual(secondResult, .completed)
        XCTAssertEqual(service.transcribedText, "")
    }
}
