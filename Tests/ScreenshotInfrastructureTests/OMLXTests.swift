import Foundation
import ImageIO
import ScreenshotCore
import Testing

@testable import ScreenshotInfrastructure

private func completion(_ content: String, finish: String = "stop") throws -> Data {
  try JSONSerialization.data(withJSONObject: [
    "choices": [["message": ["content": content], "finish_reason": finish]]
  ])
}

@Test func modelTitlesRejectMalformedAndTruncatedOutput() throws {
  #expect(
    try OMLXEnricher.title(from: completion(#"{"title":"Nix development tools"}"#))
      == "Nix development tools")
  #expect(try OMLXEnricher.title(from: completion(#"{"title":null}"#)) == nil)
  #expect(
    try OMLXEnricher.title(from: completion("```json\n{\"title\": \"Rack layout\"}\n```"))
      == "Rack layout")
  #expect(
    try OMLXEnricher.title(from: completion("```\n{\"title\": \"Rack layout\"}\n```"))
      == "Rack layout")
  #expect(
    try OMLXEnricher.title(from: completion(#"{"title":"IT/OT integration"}"#))
      == "IT/OT integration")
  for content in [
    "not JSON", #"{"title":"../../secret"}"#, #"{"title":"/etc/passwd"}"#,
    #"{"title":"~/notes"}"#, #"{"title":""}"#,
    "```json\n{\"title\":\"A\"}\n``` trailing", "Here: ```json\n{\"title\":\"A\"}\n```",
    #"{"title":"123"}"#, #"{"title":"line\nbreak"}"#,
    "<think>reasoning</think>{\"title\":\"Title\"}",
  ] {
    #expect(throws: InferenceError.self) { try OMLXEnricher.title(from: completion(content)) }
  }
  #expect(throws: InferenceError.self) {
    try OMLXEnricher.title(from: completion(#"{"title":"Valid title"}"#, finish: "length"))
  }
}

@Test func rejectionsNameTheFailedCheckAndOnlyEchoOutputOnRequest() throws {
  func reason(_ data: Data, showOutput: Bool = false) -> String {
    do {
      _ = try OMLXEnricher.title(from: data, showOutput: showOutput)
      return "accepted"
    } catch {
      return error.localizedDescription
    }
  }
  let prose = "Title: Deploy settings"
  #expect(reason(try completion(prose)).contains("not exactly a JSON"))
  #expect(!reason(try completion(prose)).contains("Deploy settings"))
  #expect(
    reason(try completion(prose), showOutput: true)
      .contains(#"model output: "Title: Deploy settings""#))
  #expect(
    reason(try completion(#"{"title":"Valid"}"#, finish: "length")).contains("128-token limit"))
  #expect(reason(try completion(#"{"title":"../up"}"#)).contains("looked like a path"))
  #expect(reason(try completion("  ")).contains("content was empty"))
  #expect(reason(Data("oops".utf8), showOutput: true).contains(#"model output: "oops""#))
  #expect(OMLXEnricher.excerpt(String(repeating: "a", count: 400)).hasSuffix("…\""))
}

@Test func inferenceConfigurationStaysLocal() throws {
  for url in [
    "https://example.com/v1", "http://127.0.0.1.example.com/v1", "http://localhost/v1",
    "http://user:password@127.0.0.1/v1", "http://127.0.0.1/v1?remote=true",
  ] {
    #expect(throws: InferenceError.self) { try OMLXEnricher(baseURL: url, model: "local") }
  }
  #expect(throws: InferenceError.self) { try OMLXEnricher(model: "") }
  #expect(throws: InferenceError.self) { try OMLXEnricher(model: "local", timeout: 0) }
  #expect(throws: InferenceError.self) { try OMLXEnricher(model: "local", apiKey: "bad\nheader") }
  _ = try OMLXEnricher(baseURL: "http://[::1]:8000/v1", model: "local")
}

@Test func inferenceSendsPreviewOCRAndAuthentication() async throws {
  let png = try withFixtureFolder { root in
    let file = root.appendingPathComponent("image.png")
    try makePNG(file)
    return try Data(contentsOf: file)
  }
  let client = try OMLXEnricher(model: "local-model", apiKey: "test-key") { request in
    #expect(request.url?.absoluteString == "http://127.0.0.1:8000/v1/chat/completions")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
    let requestData = try #require(request.httpBody)
    let body = try #require(
      JSONSerialization.jsonObject(with: requestData) as? [String: Any])
    #expect(body["model"] as? String == "local-model")
    let messages = try #require(body["messages"] as? [[String: Any]])
    let parts = try #require(messages.last?["content"] as? [[String: Any]])
    #expect((parts.first?["text"] as? String)?.contains("Project notes") == true)
    let image = try #require(parts.last?["image_url"] as? [String: String])
    #expect(image["url"]?.hasPrefix("data:image/jpeg;base64,") == true)
    return (try completion(#"{"title":"Local project notes"}"#), 200)
  }
  let result = try await client.enrich(
    image: Array(png), text: RecognizedText(lines: ["Project notes"]))
  #expect(result?.title == "Local project notes")
  #expect(result?.provider == "omlx/local-model")
  let failing = try OMLXEnricher(model: "local") { _ in (Data(), 401) }
  await #expect(throws: InferenceError.self) {
    try await failing.enrich(image: Array(png), text: RecognizedText(lines: []))
  }
}

private struct FixtureEnricher: ScreenshotEnricher {
  var fail = false
  func enrich(image: [UInt8], text: RecognizedText) async throws -> Enrichment? {
    if fail { throw InferenceError.invalidResponse }
    return Enrichment(
      title: "Useful Project Notes", description: nil, keywords: [], provider: "fixture")
  }
}

@Test func enrichedPlansPreserveFilesAndFallbackOnFailures() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("2026-10-04_18-30-00.png")
  try makePNG(file)
  let before = try Data(contentsOf: file)
  let selected = root.appendingPathComponent("Documents")
  try FileManager.default.createSymbolicLink(at: selected, withDestinationURL: root)
  let inventory = try DirectoryScanner(minimumAge: 0).scan(directory: selected, timeZone: .gmt)
  let planner = EnrichedPlanner(enricher: FixtureEnricher()) { _ in RecognizedText(lines: []) }
  let events = ProgressEvents()
  let plan = try await planner.plan(inventory, progress: events.append)
  #expect(plan.proposals.first?.destinationName == "2026-10-04_18-30-00_useful-project-notes.png")
  #expect(plan.warnings.isEmpty)
  #expect(events.values.count == 5)
  #expect(events.values.allSatisfy { $0.hasPrefix("[1/1] \(file.lastPathComponent):") })
  #expect(events.values[1].hasSuffix("Apple OCR"))
  #expect(events.values[2].contains("OCR ready"))
  #expect(events.values[3].contains("generating title"))
  #expect(events.values[4].contains("title: Useful Project Notes"))
  let failing = EnrichedPlanner(enricher: FixtureEnricher(fail: true)) { _ in
    RecognizedText(lines: [])
  }
  events.clear()
  let fallback = try await failing.plan(inventory, progress: events.append)
  #expect(fallback.proposals == (try RenamePlanner.plan(inventory)).proposals)
  #expect(fallback.warnings.count == 1)
  #expect(events.values.contains { $0.contains("oMLX did not return") })
  #expect(events.values.last?.contains("timestamp fallback") == true)
  #expect(try Data(contentsOf: file) == before)
  try Data("changed".utf8).write(to: file)
  events.clear()
  let stale = try await planner.plan(inventory, progress: events.append)
  #expect(stale.proposals == fallback.proposals)
  #expect(stale.warnings.first?.reason.contains("Source changed") == true)
  #expect(!events.values.contains { $0.contains("generating title") })
}

final class ProgressEvents: @unchecked Sendable {
  private let lock = NSLock()
  private var messages: [String] = []
  var values: [String] { lock.withLock { messages } }
  func append(_ message: String) { lock.withLock { messages.append(message) } }
  func clear() { lock.withLock { messages.removeAll() } }
}
