import ArgumentParser
import Foundation
import ScreenshotCore
import ScreenshotInfrastructure

struct Metadata: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract:
      "Add searchable OCR/title comments without renaming, including already-renamed images.")

  @OptionGroup var options: DirectoryOptions
  @OptionGroup var naming: NamingOptions

  func run() async throws {
    let progress = PlanProgress(quiet: naming.quiet)
    defer { progress.stop() }
    let enricher = try naming.enricher()
    // Share the organizer lock so this tool cannot modify metadata alongside another run.
    let session = try RenameSession(directory: URL(fileURLWithPath: options.directory))
    defer { withExtendedLifetime(session) {} }
    progress.update("Scanning \(options.directory) for metadata (including renamed images)")
    let inventory = try options.inventory(includingRenamed: true)
    let reporter = MetadataReporter(
      directory: URL(fileURLWithPath: inventory.directory), progress: progress)
    let plan = try await EnrichedPlanner(
      enricher: enricher, languages: naming.language,
      cache: naming.cache(progress: progress), refreshCache: naming.refreshCache
    ).plan(
      inventory, progress: progress.update,
      analysisReady: { image, text, enrichment in
        reporter.write(image: image, text: text, enrichment: enrichment)
      })
    reporter.finish()
    print("Analysis warnings: \(plan.warnings.count). No files renamed.")
  }
}

struct MetadataCheck: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "metadata-check",
    abstract: "Verify that Spotlight has indexed a screenshot's current search comment.")

  @Argument(help: "Image with metadata previously written by Screenshot-Mess.")
  var image: String

  func run() throws {
    guard try SearchMetadata.isIndexed(file: URL(fileURLWithPath: image)) else {
      throw ValidationError(
        "Search metadata is not yet confirmed in Spotlight. Indexing may be pending or disabled for this location; retry after indexing finishes."
      )
    }
    print("Verified: current search comment is indexed and the image is returned by Spotlight.")
  }
}

final class MetadataReporter {
  private let directory: URL
  private let progress: PlanProgress
  private var written = 0
  private var unchanged = 0
  private(set) var warnings = 0

  init(directory: URL, progress: PlanProgress) {
    self.directory = directory
    self.progress = progress
  }

  func write(image: ImageRecord, text: RecognizedText, enrichment: Enrichment?) {
    do {
      let result = try SearchMetadata().write(
        image: image, directory: directory, text: text, enrichment: enrichment)
      if result.changed { written += 1 } else { unchanged += 1 }
      progress.update("\(image.name): search metadata \(result.changed ? "written" : "unchanged")")
      if result.truncated {
        warnings += 1
        progress.update(
          "\(image.name): search comment truncated to 32 KiB; full OCR remains in cache when enabled."
        )
      }
    } catch {
      warnings += 1
      progress.update(
        "\(image.name): metadata warning: \(error.localizedDescription) Retry with the metadata command."
      )
    }
  }

  func finish() {
    if written + unchanged > 0 {
      do {
        try SearchMetadata.requestIndexing(directory: directory)
        progress.update("Spotlight import requested; indexing completes asynchronously.")
      } catch {
        warnings += 1
        progress.update(
          "Metadata stored, but Spotlight import could not be requested. Use metadata-check to verify indexing."
        )
      }
    }
    print("Search metadata: \(written) updated, \(unchanged) unchanged, \(warnings) warnings.")
  }
}
