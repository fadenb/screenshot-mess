public struct OCRLine: Encodable, Sendable, Equatable {
  public let text: String
  public let confidence: Float

  public init(text: String, confidence: Float) {
    self.text = text
    self.confidence = confidence
  }
}

public struct OCRResult: Encodable, Sendable, Equatable {
  public let lines: [OCRLine]
  public let transcript: String

  public init(lines: [OCRLine]) {
    self.lines = lines
    self.transcript = lines.map(\.text).joined(separator: "\n")
  }

  public var recognizedText: RecognizedText { RecognizedText(lines: lines.map(\.text)) }
}
