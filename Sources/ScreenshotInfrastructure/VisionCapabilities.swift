import Vision

/// A read-only framework probe. OCR processing is a later milestone.
public enum VisionCapabilities {
  public static func recognitionLanguages() throws -> [String] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    return try request.supportedRecognitionLanguages().sorted()
  }
}
