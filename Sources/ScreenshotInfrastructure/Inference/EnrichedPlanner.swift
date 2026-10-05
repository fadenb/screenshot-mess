import Darwin
import Foundation
import ScreenshotCore

/// One OCR lookahead overlaps one model request. No unbounded task or image queue.
public struct EnrichedPlanner: Sendable {
  private let enricher: any ScreenshotEnricher
  private let recognize: @Sendable (Data) throws -> RecognizedText
  private let cache: AnalysisCache?
  private let ocrKey: String
  private let refreshCache: Bool

  public init(
    enricher: any ScreenshotEnricher, languages: [String] = [],
    cache: AnalysisCache? = nil, refreshCache: Bool = false
  ) {
    self.enricher = enricher
    self.cache = cache
    self.refreshCache = refreshCache
    ocrKey =
      "vision-accurate-autodetect-correction-v1/\(ProcessInfo.processInfo.operatingSystemVersionString)/\(languages.joined(separator: ","))"
    recognize = { try AppleOCR().recognize(data: $0, languages: languages).recognizedText }
  }

  init(
    enricher: any ScreenshotEnricher, cache: AnalysisCache? = nil,
    ocrKey: String = "fixture", refreshCache: Bool = false,
    recognize: @escaping @Sendable (Data) throws -> RecognizedText
  ) {
    self.enricher = enricher
    self.recognize = recognize
    self.cache = cache
    self.ocrKey = ocrKey
    self.refreshCache = refreshCache
  }

  private struct Prepared: Sendable {
    let data: Data
    let text: RecognizedText
    let ocrFailed: Bool
  }

  public func plan(
    _ inventory: FolderInventory, markRenamed: Bool = false,
    progress: @escaping @Sendable (String) -> Void = { _ in },
    analysisReady: (ImageRecord, RecognizedText, Enrichment?) throws -> Void = { _, _, _ in },
    ready: (RenameProposal, Bool) throws -> Void = { _, _ in }
  ) async throws -> RenamePlan {
    _ = try RenamePlanner.plan(inventory)
    let images = inventory.images.sorted { $0.name < $1.name }
    var pending: Task<Prepared, Error>?
    defer { pending?.cancel() }
    if let first = images.first {
      pending = prepare(
        first, directory: inventory.directory, label: "[1/\(images.count)]", progress: progress)
    }
    var proposals: [RenameProposal] = []
    var occupied = inventory.occupiedNames
    var warnings: [SkippedFile] = []
    for (index, image) in images.enumerated() {
      try Task.checkCancellation()
      let label = "[\(index + 1)/\(images.count)] \(image.name)"
      let prepared: Result<Prepared, Error>
      if let task = pending {
        prepared = await task.result
      } else {
        throw ArchiveError.invalidRecord
      }
      try Task.checkCancellation()
      pending =
        index + 1 < images.count
        ? prepare(
          images[index + 1], directory: inventory.directory,
          label: "[\(index + 2)/\(images.count)]", progress: progress) : nil
      var title: String?
      var enrichment: Enrichment?
      let warningStart = warnings.count
      do {
        let input = try prepared.get()
        if input.ocrFailed {
          warnings.append(
            SkippedFile(name: image.name, reason: "Apple OCR failed; using image evidence only."))
        }
        let key = try AnalysisCache.key([
          "enrichment-v1", image.identity.sha256, enricher.cacheIdentifier ?? "",
          ocrKey, input.text.transcript,
        ])
        if enricher.cacheIdentifier != nil && !input.ocrFailed {
          enrichment = cached(Enrichment.self, key: key, progress: progress)
        }
        if enrichment != nil {
          progress("\(label): model/title cache hit")
        } else {
          progress("\(label): generating title (next image OCR may run alongside)")
          enrichment = try await enricher.enrich(image: Array(input.data), text: input.text)
          if let enrichment, let value = enrichment.title,
            NamingPolicy.safeTitle(value) != "screenshot",
            enricher.cacheIdentifier != nil, !input.ocrFailed
          {
            store(enrichment, key: key, progress: progress)
          }
        }
        title = enrichment?.title
        if let value = title, NamingPolicy.safeTitle(value) == "screenshot" { title = nil }
        if title == nil {
          warnings.append(
            SkippedFile(
              name: image.name,
              reason: "No usable title; timestamp fallback in preview. Original left for retry."))
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        try Task.checkCancellation()
        let reason =
          (error as? InferenceError)?.localizedDescription
          ?? (error is ArchiveError
            ? "Source changed or could not be read."
            : (error as? URLError).map {
              "Local inference request failed: \($0.localizedDescription)"
            }
              ?? "Local inference unavailable or timed out.")
        warnings.append(
          SkippedFile(
            name: image.name,
            reason: reason + " Timestamp fallback in preview; original left for retry."))
      }
      for warning in warnings.dropFirst(warningStart) { progress("\(label): \(warning.reason)") }
      if case .success(let input) = prepared {
        try analysisReady(image, input.text, enrichment)
      }
      let single = FolderInventory(
        directory: inventory.directory, timeZone: inventory.timeZone,
        images: [image], skipped: [], occupiedNames: occupied)
      let planned = try RenamePlanner.plan(
        single, titles: title.map { [image.name: $0] } ?? [:], markRenamed: markRenamed)
      guard let proposal = planned.proposals.first else { throw ArchiveError.invalidRecord }
      occupied.append(proposal.destinationName)
      proposals.append(proposal)
      if let title {
        progress("\(label): title: \(title) → \(proposal.destinationName)")
      } else {
        progress("\(label): timestamp fallback (no rename)")
      }
      try ready(proposal, title != nil)
    }
    return RenamePlan(
      directory: inventory.directory, timeZone: inventory.timeZone,
      proposals: proposals, skipped: inventory.skipped, warnings: warnings)
  }

  private func prepare(
    _ image: ImageRecord, directory: String, label: String,
    progress: @escaping @Sendable (String) -> Void
  ) -> Task<Prepared, Error> {
    Task.detached {
      try Task.checkCancellation()
      progress("\(label) \(image.name): reading image")
      let root = try ArchiveIO.directory(URL(fileURLWithPath: directory))
      defer { close(root) }
      let descriptor = try ArchiveIO.openEntry(root, image.name)
      defer { close(descriptor) }
      guard ArchiveIO.matches(try ArchiveIO.info(descriptor), image.identity) else {
        throw ArchiveError.changedSource
      }
      let data = try ArchiveIO.read(descriptor, limit: 100 * 1024 * 1024)
      guard ArchiveIO.hash(data) == image.identity.sha256 else { throw ArchiveError.changedSource }
      try Task.checkCancellation()
      let key = try AnalysisCache.key(["ocr-v1", image.identity.sha256, ocrKey])
      if let text = cached(RecognizedText.self, key: key, progress: progress) {
        progress("\(label) \(image.name): OCR cache hit")
        return Prepared(data: data, text: text, ocrFailed: false)
      }
      progress("\(label) \(image.name): Apple OCR")
      do {
        let text = try recognize(data)
        store(text, key: key, progress: progress)
        progress("\(label) \(image.name): OCR ready; title/rename pipeline continues")
        return Prepared(data: data, text: text, ocrFailed: false)
      } catch {
        progress("\(label) \(image.name): OCR failed; continuing with image evidence")
        return Prepared(data: data, text: RecognizedText(lines: []), ocrFailed: true)
      }
    }
  }

  private func cached<T: Decodable>(
    _ type: T.Type, key: String, progress: @Sendable (String) -> Void
  ) -> T? {
    guard !refreshCache else { return nil }
    do { return try cache?.value(type, key: key) } catch {
      progress("Cache read failed; recomputing analysis.")
      return nil
    }
  }

  private func store(_ value: some Encodable, key: String, progress: @Sendable (String) -> Void) {
    do { try cache?.store(value, key: key) } catch {
      progress("Cache write failed; analysis remains usable for this run.")
    }
  }
}

/// No server is required: use a short readable OCR line when a model is not selected.
public struct OCRTitleEnricher: ScreenshotEnricher {
  public init() {}
  public var cacheIdentifier: String? { "apple-ocr-title-first-line-eight-words-v1" }
  public func enrich(image: [UInt8], text: RecognizedText) async throws -> Enrichment? {
    let line = text.lines.first { $0.filter(\.isLetter).count >= 3 }
    let title = line.map {
      $0.split(whereSeparator: \.isWhitespace).prefix(8).joined(separator: " ")
    }
    return Enrichment(title: title, description: nil, keywords: [], provider: "apple-ocr")
  }
}
