import ArgumentParser
import Foundation
import ScreenshotCore
import ScreenshotInfrastructure

struct Organize: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract:
      "Generate titles and immediately rename screenshots, with originals and an undo record.")

  @OptionGroup var options: DirectoryOptions
  @OptionGroup var naming: NamingOptions

  func run() async throws {
    let progress = PlanProgress(quiet: naming.quiet)
    defer { progress.stop() }
    let enricher = try naming.enricher()
    let session = try RenameSession(directory: URL(fileURLWithPath: options.directory))
    progress.update("Run record and originals: \(session.runDirectory.path)")
    progress.update("Scanning \(options.directory)")
    let inventory = try options.inventory()
    progress.update(
      "Found \(inventory.images.count) images; \(inventory.skipped.count) entries skipped. Renaming each usable title immediately."
    )
    var renamed = 0
    var retry = 0
    do {
      let plan = try await EnrichedPlanner(enricher: enricher, languages: naming.language)
        .plan(
          inventory, markRenamed: true, progress: progress.update,
          ready: { proposal, usable in
            guard usable else {
              retry += 1
              return
            }
            guard proposal.needsRename else { return }
            progress.update(
              "Preserving original and renaming: \(proposal.source.name) → \(proposal.destinationName)"
            )
            try session.apply(proposal)
            renamed += 1
            progress.update("Renamed: \(proposal.destinationName)")
          })
      print(
        "Renamed \(renamed) images; \(retry) left for retry; \(plan.skipped.count) entries skipped; \(plan.warnings.count) warnings."
      )
      print("Run record: \(session.runDirectory.path)")
    } catch {
      throw ValidationError(
        "\(error.localizedDescription)\nRun record: \(session.runDirectory.path)\nUse resume or undo with this run directory; do not delete it."
      )
    }
  }
}

struct Resume: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Reconcile recorded renames after an interruption, without inference.")
  @Argument(help: "Run directory printed by organize.") var runDirectory: String

  func run() throws {
    let session = try RenameSession.open(runDirectory: URL(fileURLWithPath: runDirectory))
    let count = try session.recover { print($0) }
    print(
      "Reconciled \(count) recorded operations. Run organize again to process remaining unmarked images."
    )
  }
}

struct Undo: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Restore original names from a run record without overwriting files.")
  @Argument(help: "Run directory printed by organize.") var runDirectory: String

  func run() throws {
    let session = try RenameSession.open(runDirectory: URL(fileURLWithPath: runDirectory))
    let count = try session.recover(undo: true) { print($0) }
    print("Restored \(count) recorded operations. Originals and run records retained.")
  }
}
