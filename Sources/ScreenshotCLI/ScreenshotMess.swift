import ArgumentParser
import Foundation
import ScreenshotCore
import ScreenshotInfrastructure

@main
struct ScreenshotMess: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "screenshot-mess",
    abstract: "Preserve and organize screenshots locally.",
    discussion:
      "Organize screenshots immediately, or use plan for a read-only preview.",
    subcommands: [
      Organize.self, Doctor.self, Scan.self, Plan.self, OCR.self, Resume.self, Undo.self,
      Metadata.self, MetadataCheck.self,
    ],
    defaultSubcommand: Organize.self)
}

struct DirectoryOptions: ParsableArguments {
  @Argument(help: "Directory containing PNG/JPEG screenshots (top-level files only).")
  var directory: String

  @Option(help: "Time zone for filename timestamps. Defaults to the system time zone.")
  var timeZone: String = TimeZone.current.identifier

  @Flag(help: "Reprocess files ending in _SM-renamed instead of skipping them.")
  var includeRenamed = false

  func inventory(includingRenamed: Bool = false) throws -> FolderInventory {
    guard let zone = TimeZone(identifier: timeZone) else {
      throw ValidationError("Unknown time zone: \(timeZone)")
    }
    let inventory = try DirectoryScanner().scan(
      directory: URL(fileURLWithPath: directory, isDirectory: true), timeZone: zone)
    guard !includeRenamed && !includingRenamed else { return inventory }
    let done = inventory.images.filter {
      ($0.name as NSString).deletingPathExtension.hasSuffix("_SM-renamed")
    }
    return FolderInventory(
      directory: inventory.directory, timeZone: inventory.timeZone,
      images: inventory.images.filter {
        !($0.name as NSString).deletingPathExtension.hasSuffix("_SM-renamed")
      },
      skipped: inventory.skipped
        + done.map { SkippedFile(name: $0.name, reason: "Already renamed by Screenshot-Mess") },
      occupiedNames: inventory.occupiedNames)
  }
}

struct Scan: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Inspect images and print a JSON inventory without modifying files.")

  @OptionGroup var options: DirectoryOptions

  func run() throws {
    try writeJSON(options.inventory())
  }
}

struct Plan: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Print a JSON rename plan; no files are renamed.",
    discussion:
      "Uses Apple OCR, or local image + OCR titles with --model. No files are modified."
  )

  @OptionGroup var options: DirectoryOptions

  @OptionGroup var naming: NamingOptions

  func run() async throws {
    let progress = PlanProgress(quiet: naming.quiet)
    defer { progress.stop() }
    let enricher = try naming.enricher()
    progress.update("Scanning \(options.directory) (preview only)")
    let inventory = try options.inventory()
    progress.update(
      "Found \(inventory.images.count) images; \(inventory.skipped.count) entries skipped")
    let plan = try await EnrichedPlanner(enricher: enricher, languages: naming.language)
      .plan(inventory, markRenamed: true, progress: progress.update)
    try writeJSON(plan)
    progress.update(
      "Done: \(plan.proposals.count) proposals; \(plan.warnings.count) warnings. Preview only: no files renamed."
    )
  }
}

struct NamingOptions: ParsableArguments {

  @Flag(help: "Disable analysis caching (plan always runs without a cache).")
  var noCache = false

  @Flag(help: "Recompute analysis and replace cached results.")
  var refreshCache = false

  @Option(help: "Local cache directory. Defaults to ~/Library/Caches/screenshot-mess.")
  var cacheDirectory: String?

  func cache(progress: PlanProgress) -> AnalysisCache? {
    guard !noCache else { return nil }
    do {
      return try AnalysisCache(
        directory: cacheDirectory.map { URL(fileURLWithPath: $0) } ?? AnalysisCache.defaultDirectory
      )
    } catch {
      progress.update("Analysis cache unavailable; continuing without caching.")
      return nil
    }
  }

  @Option(help: "oMLX model ID. Omit to use Apple OCR titles without a server.")
  var model: String?

  @Option(help: "Local oMLX API base URL (numeric loopback only).")
  var omlxURL = "http://127.0.0.1:8000/v1"

  @Option(help: "API key file. Alternatively set SCREENSHOT_MESS_OMLX_API_KEY.")
  var apiKeyFile: String?

  @Option(help: "Maximum seconds per local inference request, including model loading.")
  var timeout: Double = 120

  @Flag(
    help:
      "Include an excerpt of rejected model output in warnings. It may contain screenshot text."
  )
  var showModelOutput = false

  @Option(name: .long, help: "Apple OCR language; repeat for multiple languages.")
  var language: [String] = []

  @Flag(help: "Hide progress messages on stderr. JSON output and errors are unchanged.")
  var quiet = false

  func enricher() throws -> any ScreenshotEnricher {
    if !language.isEmpty {
      let supported = try VisionCapabilities.recognitionLanguages()
      for value in language where !supported.contains(value) {
        throw ValidationError("Unsupported OCR language: \(value)")
      }
    }
    guard let model else { return OCRTitleEnricher() }
    let key: String?
    if let apiKeyFile {
      do {
        key = try String(contentsOfFile: apiKeyFile, encoding: .utf8)
          .trimmingCharacters(in: .whitespacesAndNewlines)
      } catch {
        throw ValidationError("Cannot read the specified oMLX API key file.")
      }
    } else {
      key = ProcessInfo.processInfo.environment["SCREENSHOT_MESS_OMLX_API_KEY"]
    }
    return try OMLXEnricher(
      baseURL: omlxURL, model: model, apiKey: key, timeout: timeout, showOutput: showModelOutput)
  }
}

struct OCR: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "ocr", abstract: "Extract text from a PNG/JPEG using on-device Apple Vision.")

  @Argument(help: "Image to read. The original is never modified.")
  var image: String

  @Option(
    name: .long,
    help:
      "Recognition language, e.g. en-US or de-DE. Repeat for multiple languages; defaults to automatic detection."
  )
  var language: [String] = []

  @Option(
    help: "Discard lines below this confidence (0–1). Defaults to keeping all recognized lines.")
  var minimumConfidence: Float = 0

  @Flag(help: "Print JSON with transcript and per-line confidence instead of plain text.")
  var json = false

  func run() throws {
    let result = try AppleOCR().recognize(
      file: URL(fileURLWithPath: image), languages: language, minimumConfidence: minimumConfidence)
    if json {
      try writeJSON(result)
    } else if !result.transcript.isEmpty {
      print(result.transcript)
    }
  }
}

func writeJSON(_ value: some Encodable) throws {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
  encoder.dateEncodingStrategy = .iso8601
  var data = try encoder.encode(value)
  data.append(0x0A)
  try FileHandle.standardOutput.write(contentsOf: data)
}

struct Doctor: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Check Apple Vision availability without reading or modifying screenshots.")

  func run() throws {
    let languages = try VisionCapabilities.recognitionLanguages()
    guard !languages.isEmpty else {
      throw ValidationError("Apple Vision reported no supported recognition languages.")
    }
    print("Apple Vision: available (accurate text recognition)")
    print("Languages: \(languages.joined(separator: ", "))")
    print("Vision-model enrichment: optional via plan --model; no server required for OCR")
  }
}
