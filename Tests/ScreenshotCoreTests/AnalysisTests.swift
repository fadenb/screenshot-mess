import ScreenshotCore
import Testing

@Test func disabledEnrichmentAcceptsEmptyOrUnrecognizableImages() async throws {
  let recognizerOutput = RecognizedText(lines: ["error: permission denied", "  file.swift:12"])
  let result = try await NoEnrichment().enrich(image: [], text: recognizerOutput)
  #expect(result == nil)
  #expect(recognizerOutput.transcript == "error: permission denied\n  file.swift:12")
}

@Test func emptyOCRTranscriptIsValid() {
  #expect(RecognizedText(lines: []).transcript.isEmpty)
}
