/// OCR remains independent of optional model-generated interpretation.
public struct RecognizedText: Codable, Sendable, Equatable {
  public let lines: [String]

  public init(lines: [String]) {
    self.lines = lines
  }

  public var transcript: String { lines.joined(separator: "\n") }
}

public struct Enrichment: Codable, Sendable, Equatable {
  public let title: String?
  public let description: String?
  public let keywords: [String]
  public let provider: String

  public init(title: String?, description: String?, keywords: [String], provider: String) {
    self.title = title
    self.description = description
    self.keywords = keywords
    self.provider = provider
  }
}

/// Image bytes and OCR are inputs only; an enricher cannot mutate screenshot files.
public protocol ScreenshotEnricher: Sendable {
  /// Change when model, prompt, or inference settings change. Nil disables result caching.
  var cacheIdentifier: String? { get }
  func enrich(image: [UInt8], text: RecognizedText) async throws -> Enrichment?
}

extension ScreenshotEnricher {
  public var cacheIdentifier: String? { nil }
}

public struct NoEnrichment: ScreenshotEnricher {
  public init() {}

  public func enrich(image: [UInt8], text: RecognizedText) async throws -> Enrichment? {
    nil
  }
}
