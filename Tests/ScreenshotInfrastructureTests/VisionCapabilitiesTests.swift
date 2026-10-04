import ScreenshotInfrastructure
import Testing

@Test func appleVisionSupportsEnglishRecognition() throws {
  let languages = try VisionCapabilities.recognitionLanguages()
  #expect(languages.contains { $0.hasPrefix("en") })
}
