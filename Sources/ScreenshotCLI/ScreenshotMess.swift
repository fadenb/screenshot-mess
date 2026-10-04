import ArgumentParser
import Foundation
import ScreenshotCore
import ScreenshotInfrastructure

@main
struct ScreenshotMess: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "screenshot-mess",
    abstract: "Preserve and organize screenshots locally.",
    discussion:
      "Local Apple OCR, read-only scan, and rename planning. No screenshots are modified.",
    subcommands: [Doctor.self, Scan.self, Plan.self, OCR.self])
}

struct DirectoryOptions: ParsableArguments {
  @Argument(help: "Directory containing PNG/JPEG screenshots (top-level files only).")
  var directory: String

  @Option(help: "Time zone for filename timestamps. Defaults to the system time zone.")
  var timeZone: String = TimeZone.current.identifier

  func inventory() throws -> FolderInventory {
    guard let zone = TimeZone(identifier: timeZone) else {
      throw ValidationError("Unknown time zone: \(timeZone)")
    }
    return try DirectoryScanner().scan(
      directory: URL(fileURLWithPath: directory, isDirectory: true), timeZone: zone)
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

struct Plan: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Print a JSON rename plan; no files are renamed.",
    discussion:
      "Uses timestamp names. Redirect stdout to save a plan outside the screenshot directory."
  )

  @OptionGroup var options: DirectoryOptions

  func run() throws {
    try writeJSON(RenamePlanner.plan(options.inventory()))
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

private func writeJSON(_ value: some Encodable) throws {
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
    print("Vision-model enrichment: disabled; no inference server required")
  }
}
