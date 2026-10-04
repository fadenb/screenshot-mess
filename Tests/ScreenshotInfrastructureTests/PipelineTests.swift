import Foundation
import ScreenshotCore
import Testing

@testable import ScreenshotInfrastructure

private final class PipelineGate: @unchecked Sendable {
  let modelStarted = DispatchSemaphore(value: 0)
  let secondOCR = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var count = 0
  private var renamed = false
  func nextOCR() -> Int {
    lock.withLock {
      count += 1
      return count
    }
  }
  func didRename() { lock.withLock { renamed = true } }
  var firstRenamed: Bool { lock.withLock { renamed } }
  func waitForSecondOCR() -> Bool { secondOCR.wait(timeout: .now() + 5) == .success }
}

private actor PipelineModel: ScreenshotEnricher {
  let gate: PipelineGate
  var calls = 0
  init(gate: PipelineGate) { self.gate = gate }
  func enrich(image: [UInt8], text: RecognizedText) async throws -> Enrichment? {
    calls += 1
    if calls == 1 {
      gate.modelStarted.signal()
      #expect(gate.waitForSecondOCR())
    } else {
      #expect(gate.firstRenamed)
    }
    return Enrichment(title: "Model Title", description: nil, keywords: [], provider: "fixture")
  }
}

@Test func ocrOverlapsModelAndEachRenamePrecedesNextModel() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try makePNG(root.appendingPathComponent("2026-10-04_18-00-00.png"))
  try makePNG(root.appendingPathComponent("2026-10-04_18-00-01.png"))
  let inventory = try DirectoryScanner(minimumAge: 0).scan(directory: root, timeZone: .gmt)
  let gate = PipelineGate()
  let planner = EnrichedPlanner(enricher: PipelineModel(gate: gate)) { _ in
    if gate.nextOCR() == 2 {
      gate.secondOCR.signal()
      #expect(gate.modelStarted.wait(timeout: .now() + 5) == .success)
    }
    return RecognizedText(lines: ["OCR text"])
  }
  let session = try RenameSession(directory: root)
  let plan = try await planner.plan(
    inventory, markRenamed: true,
    ready: { proposal, usable in
      #expect(usable)
      try session.apply(proposal)
      gate.didRename()
    })
  #expect(plan.proposals.count == 2)
  for proposal in plan.proposals {
    #expect(proposal.destinationName.hasSuffix("_SM-renamed.png"))
    #expect(proposal.destinationName.hasPrefix("2026-10-04_18-00-"))
    #expect(
      FileManager.default.fileExists(
        atPath: root.appendingPathComponent(proposal.destinationName).path))
  }
}
