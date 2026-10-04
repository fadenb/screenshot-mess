import Darwin
import Foundation
import ScreenshotCore

/// Sequential inference keeps local model memory use predictable. All reads use the scanned snapshot.
public struct EnrichedPlanner {
  private let enricher: any ScreenshotEnricher
  private let recognize: (Data) throws -> RecognizedText

  public init(enricher: any ScreenshotEnricher, languages: [String] = []) {
    self.enricher = enricher
    recognize = { try AppleOCR().recognize(data: $0, languages: languages).recognizedText }
  }

  init(enricher: any ScreenshotEnricher, recognize: @escaping (Data) throws -> RecognizedText) {
    self.enricher = enricher
    self.recognize = recognize
  }

  public func plan(_ inventory: FolderInventory) async throws -> RenamePlan {
    // Validate inventory names before using them for filesystem access.
    _ = try RenamePlanner.plan(inventory)
    let directory = try ArchiveIO.directory(URL(fileURLWithPath: inventory.directory))
    defer { close(directory) }
    var titles: [String: String] = [:]
    var warnings: [SkippedFile] = []
    for image in inventory.images.sorted(by: { $0.name < $1.name }) {
      try Task.checkCancellation()
      do {
        let data = try Self.snapshot(image, directory: directory)
        let text: RecognizedText
        do {
          text = try recognize(data)
        } catch {
          text = RecognizedText(lines: [])
          warnings.append(
            SkippedFile(name: image.name, reason: "Apple OCR failed; using image evidence only."))
        }
        let result = try await enricher.enrich(image: Array(data), text: text)
        if let title = result?.title {
          titles[image.name] = title
        } else {
          warnings.append(
            SkippedFile(name: image.name, reason: "No model title; using timestamp fallback."))
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        try Task.checkCancellation()
        // Never echo a server response, screenshot text, or credentials into diagnostics.
        let reason: String
        if let inference = error as? InferenceError {
          reason = inference.localizedDescription
        } else if error is ArchiveError {
          reason = "Source changed or could not be read."
        } else {
          reason = "Local inference unavailable or timed out."
        }
        warnings.append(
          SkippedFile(name: image.name, reason: reason + " Using timestamp fallback."))
      }
    }
    return try RenamePlanner.plan(inventory, titles: titles, warnings: warnings)
  }

  private static func snapshot(_ image: ImageRecord, directory: Int32) throws -> Data {
    let descriptor = try ArchiveIO.openEntry(directory, image.name)
    defer { close(descriptor) }
    guard ArchiveIO.matches(try ArchiveIO.info(descriptor), image.identity) else {
      throw ArchiveError.changedSource
    }
    let data = try ArchiveIO.read(descriptor, limit: 100 * 1024 * 1024)
    guard ArchiveIO.hash(data) == image.identity.sha256 else { throw ArchiveError.changedSource }
    return data
  }
}
