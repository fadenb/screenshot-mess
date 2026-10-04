import Darwin
import Foundation
import ImageIO
import ScreenshotCore
import Vision

public enum OCRError: Error, LocalizedError {
  case invalidConfidence
  case unsupportedLanguage(String)
  case unreadableImage

  public var errorDescription: String? {
    switch self {
    case .invalidConfidence: "Minimum confidence must be between 0 and 1"
    case .unsupportedLanguage(let language):
      "Unsupported OCR language: \(language). See doctor for supported languages."
    case .unreadableImage:
      "Cannot read a complete PNG/JPEG image within the byte limit (symlinks are excluded)"
    }
  }
}

/// Accurate on-device Apple Vision recognition. No model server or image writes.
public struct AppleOCR {
  public let maximumBytes: Int

  public init(maximumBytes: Int = 100 * 1024 * 1024) {
    self.maximumBytes = max(1, maximumBytes)
  }

  public func recognize(
    file: URL, languages: [String] = [], minimumConfidence: Float = 0
  ) throws -> OCRResult {
    try recognize(data: readImage(file), languages: languages, minimumConfidence: minimumConfidence)
  }

  public func recognize(
    data bytes: Data, languages: [String] = [], minimumConfidence: Float = 0
  ) throws -> OCRResult {
    guard !bytes.isEmpty, bytes.count <= maximumBytes else { throw OCRError.unreadableImage }
    guard minimumConfidence.isFinite, (0...1).contains(minimumConfidence) else {
      throw OCRError.invalidConfidence
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    if languages.isEmpty {
      request.automaticallyDetectsLanguage = true
    } else {
      let supported = try request.supportedRecognitionLanguages()
      for language in languages where !supported.contains(language) {
        throw OCRError.unsupportedLanguage(language)
      }
      request.recognitionLanguages = languages
    }
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
      let type = CGImageSourceGetType(source) as String?,
      ["public.png", "public.jpeg"].contains(type),
      CGImageSourceGetStatus(source) == .statusComplete
    else { throw OCRError.unreadableImage }
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let orientationValue = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
    let orientation = CGImagePropertyOrientation(rawValue: orientationValue) ?? .up
    let handler = VNImageRequestHandler(data: bytes, orientation: orientation, options: [:])
    try handler.perform([request])
    let lines = (request.results ?? []).compactMap { observation -> OCRLine? in
      guard let candidate = observation.topCandidates(1).first,
        candidate.confidence >= minimumConfidence, !candidate.string.isEmpty
      else { return nil }
      return OCRLine(text: candidate.string, confidence: candidate.confidence)
    }
    return OCRResult(lines: lines)
  }

  private func readImage(_ file: URL) throws -> Data {
    let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw OCRError.unreadableImage }
    defer { close(descriptor) }
    do {
      return try ArchiveIO.read(descriptor, limit: maximumBytes)
    } catch {
      throw OCRError.unreadableImage
    }
  }
}
