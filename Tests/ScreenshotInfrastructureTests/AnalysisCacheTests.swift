import Foundation
import ScreenshotCore
import Testing

@testable import ScreenshotInfrastructure

private final class OCRCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var calls: Int { lock.withLock { count } }
  func recognize(_ data: Data) -> RecognizedText {
    lock.withLock { count += 1 }
    return RecognizedText(lines: ["Private OCR evidence"])
  }
}

private actor CountingEnricher: ScreenshotEnricher {
  nonisolated let cacheIdentifier: String?
  private(set) var calls = 0
  let title: String?
  init(id: String = "model-v1", title: String? = "Useful title") {
    cacheIdentifier = id
    self.title = title
  }
  func enrich(image: [UInt8], text: RecognizedText) async throws -> Enrichment? {
    calls += 1
    return Enrichment(title: title, description: nil, keywords: [], provider: "fixture")
  }
}

@Test func cachePersistsTypedResultsAndRejectsWrongPayloads() throws {
  try withFixtureFolder { root in
    let key = try AnalysisCache.key(["ocr", "hash", "settings"])
    let text = RecognizedText(lines: ["Unicode: Grüße 日本語", "second line"])
    do {
      let cache = try AnalysisCache(directory: root)
      try cache.store(text, key: key)
      #expect(try cache.value(RecognizedText.self, key: key) == text)
      #expect(try cache.value(Enrichment.self, key: key) == nil)
    }
    let reopened = try AnalysisCache(directory: root)
    #expect(try reopened.value(RecognizedText.self, key: key) == text)
    #expect(try reopened.value(RecognizedText.self, key: "missing") == nil)
    #expect(try AnalysisCache.key(["a", "bc"]) != AnalysisCache.key(["ab", "c"]))
  }
}

@Test func cacheSurvivesRenameAndInvalidatesAnalysisSettings() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try makePNG(root.appendingPathComponent("2026-10-05_12-00-00.png"))
  let cache = try AnalysisCache(directory: root.appendingPathComponent(".cache"))
  let counter = OCRCounter()
  let model = CountingEnricher()
  let planner = EnrichedPlanner(enricher: model, cache: cache, recognize: counter.recognize)
  let original = try DirectoryScanner(minimumAge: 0).scan(directory: root, timeZone: .gmt)
  let session = try RenameSession(directory: root)
  _ = try await planner.plan(
    original, markRenamed: true, ready: { proposal, _ in try session.apply(proposal) })
  let renamed = try DirectoryScanner(minimumAge: 0).scan(directory: root, timeZone: .gmt)
  let events = ProgressEvents()
  _ = try await planner.plan(renamed, progress: events.append)
  #expect(counter.calls == 1)
  #expect(await model.calls == 1)
  #expect(events.values.contains { $0.contains("OCR cache hit") })
  #expect(events.values.contains { $0.contains("model/title cache hit") })
  let other = CountingEnricher(id: "model-v2")
  _ = try await EnrichedPlanner(enricher: other, cache: cache, recognize: counter.recognize).plan(
    renamed)
  #expect(counter.calls == 1)
  #expect(await other.calls == 1)
  _ = try await EnrichedPlanner(
    enricher: other, cache: cache, ocrKey: "changed-languages", recognize: counter.recognize
  ).plan(renamed)
  #expect(counter.calls == 2)
  #expect(await other.calls == 2)
  _ = try await EnrichedPlanner(
    enricher: other, cache: cache, refreshCache: true, recognize: counter.recognize
  ).plan(renamed)
  #expect(counter.calls == 3)
  #expect(await other.calls == 3)
  // A cached result must never bypass revalidation of the actual file.
  let source = try #require(renamed.images.first)
  try Data("changed since scan".utf8).write(to: root.appendingPathComponent(source.name))
  let stale = try await planner.plan(renamed)
  #expect(stale.warnings.contains { $0.reason.contains("Source changed") })
  #expect(counter.calls == 3)
  #expect(await model.calls == 1)
}

@Test func cacheRejectsCorruptDatabaseAndDatabaseSymlinks() throws {
  try withFixtureFolder { root in
    let original = Data("not a SQLite database".utf8)
    let target = root.appendingPathComponent("existing")
    try original.write(to: target)
    let cacheDirectory = root.appendingPathComponent("cache")
    try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: cacheDirectory.appendingPathComponent("analysis.sqlite3"), withDestinationURL: target)
    #expect(throws: CacheError.self) { try AnalysisCache(directory: cacheDirectory) }
    #expect(try Data(contentsOf: target) == original)
    let corruptDirectory = root.appendingPathComponent("corrupt")
    try FileManager.default.createDirectory(at: corruptDirectory, withIntermediateDirectories: true)
    let corrupt = corruptDirectory.appendingPathComponent("analysis.sqlite3")
    try original.write(to: corrupt)
    #expect(throws: CacheError.self) { try AnalysisCache(directory: corruptDirectory) }
    #expect(try Data(contentsOf: corrupt) == original)
  }
}

@Test func unusableModelResultsAreRetriedButOCRIsCached() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try makePNG(root.appendingPathComponent("image.png"))
  let cache = try AnalysisCache(directory: root.appendingPathComponent(".cache"))
  let counter = OCRCounter()
  let model = CountingEnricher(title: nil)
  let planner = EnrichedPlanner(enricher: model, cache: cache, recognize: counter.recognize)
  let inventory = try DirectoryScanner(minimumAge: 0).scan(directory: root, timeZone: .gmt)
  _ = try await planner.plan(inventory)
  _ = try await planner.plan(inventory)
  #expect(counter.calls == 1)
  #expect(await model.calls == 2)
}

@Test func modelCacheIdentityIncludesPromptSettingsButNotSecrets() throws {
  let first = try OMLXEnricher(model: "model", apiKey: "one")
  let second = try OMLXEnricher(model: "model", apiKey: "two", timeout: 999)
  #expect(first.cacheIdentifier == second.cacheIdentifier)
  #expect(first.cacheIdentifier != (try OMLXEnricher(model: "other")).cacheIdentifier)
  #expect(
    first.cacheIdentifier
      != (try OMLXEnricher(baseURL: "http://127.0.0.1:9000/v1", model: "model")).cacheIdentifier)
}
