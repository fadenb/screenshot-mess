import ArgumentParser
import ScreenshotInfrastructure

@main
struct ScreenshotMess: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "screenshot-mess",
    abstract: "Preserve and organize screenshots locally.",
    discussion: "Scaffold release: only read-only diagnostics are implemented.",
    subcommands: [Doctor.self])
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
