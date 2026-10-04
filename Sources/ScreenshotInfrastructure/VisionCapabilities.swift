import Vision

/// A read-only framework probe using the same accuracy level as AppleOCR.
public enum VisionCapabilities {
  public static func recognitionLanguages() throws -> [String] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    return try request.supportedRecognitionLanguages().sorted()
  }
}
