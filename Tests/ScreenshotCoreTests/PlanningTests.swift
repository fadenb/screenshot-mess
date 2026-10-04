import Foundation
import ScreenshotCore
import Testing

private func utc() throws -> TimeZone {
  try #require(TimeZone(identifier: "UTC"))
}

private func record(_ name: String, hash: String = "same-content") -> ImageRecord {
  ImageRecord(
    name: name,
    identity: FileIdentity(
      device: 1, inode: 2, byteCount: 10, modifiedSeconds: 0,
      modifiedNanoseconds: 0, sha256: hash),
    capturedAt: Date(timeIntervalSince1970: 0), timestampSource: .creationTime)
}

private func inventory(_ names: [String], occupied: [String] = []) -> FolderInventory {
  FolderInventory(
    directory: "/screenshots", timeZone: "GMT", images: names.map { record($0) },
    skipped: [], occupiedNames: names + occupied)
}

@Test func namesRetainTimestampAndUseSafeFallback() throws {
  let name = NamingPolicy.filename(
    capturedAt: Date(timeIntervalSince1970: 0), timeZone: try utc(),
    title: "../\n\0", fileExtension: "PNG")
  #expect(name == "1970-01-01_00-00-00_screenshot.PNG")
  #expect(NamingPolicy.safeTitle("  ERROR: ../Path\\name\nDenied  ") == "error-path-name-denied")
}

@Test func unicodeTitleFitsFilesystemByteLimit() throws {
  let name = NamingPolicy.filename(
    capturedAt: Date(timeIntervalSince1970: 0), timeZone: try utc(),
    title: String(repeating: "截图", count: 200), fileExtension: "png", sequence: 999)
  #expect(name.utf8.count <= 255)
  #expect(!name.contains("/"))
  #expect(name.hasSuffix("_999.png"))
}

@Test func nativeFilenameUsesExplicitZoneAndTwentyFourHourClock() throws {
  let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
  let date = try #require(
    NamingPolicy.timestamp(in: "Screenshot 2026-10-04 at 21.31.08.png", timeZone: zone))
  #expect(
    NamingPolicy.filename(capturedAt: date, timeZone: try utc(), fileExtension: "png")
      == "2026-10-04_19-31-08_screenshot.png")
}

@Test func markedNamesKeepCaptureDateIndependentOfTitle() throws {
  let date = try #require(
    NamingPolicy.timestamp(in: "Screenshot 2026-07-14 at 19.24.31 (2).png", timeZone: utc()))
  let name = NamingPolicy.filename(
    capturedAt: date, timeZone: try utc(),
    title: "Meeting in 2030", fileExtension: "png", sequence: 2, markRenamed: true)
  #expect(name == "2026-07-14_19-24-31_meeting-in-2030_002_SM-renamed.png")
}

@Test(arguments: [
  "Screenshot 2026-02-30 at 10.00.00.png",
  "Screenshot 2026-10-04 at 25.00.00.png",
  "Screenshot 2026-10-04 at 13.00.00 PM.png",
  "Screenshot 2026-10-04 at 09.00.00 AM.png",
  "Screenshot 2026-10-04 at 9.31.08\u{202F}PM.png",
  "Screenshot 2026-03-29 at 02.30.00.png",  // Nonexistent Berlin DST wall time.
  "ordinary-image.png",
])
func invalidFilenameTimestampsFallBack(name: String) throws {
  let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
  #expect(NamingPolicy.timestamp(in: name, timeZone: zone) == nil)
}

@Test func duplicatesAreRetainedAndPlanningIgnoresInputOrder() throws {
  let left = try RenamePlanner.plan(inventory(["b.png", "a.png"]))
  let right = try RenamePlanner.plan(inventory(["a.png", "b.png"]))
  #expect(left.proposals == right.proposals)
  #expect(left.proposals.count == 2)
  #expect(left.proposals[0].destinationName == "1970-01-01_00-00-00_screenshot.png")
  #expect(left.proposals[1].destinationName == "1970-01-01_00-00-00_screenshot_002.png")
}

@Test func existingEntriesReserveNamesEvenWhenTheyAreNotImages() throws {
  let plan = try RenamePlanner.plan(
    inventory(["original.png"], occupied: ["1970-01-01_00-00-00_SCREENSHOT.PNG"]))
  #expect(plan.proposals[0].destinationName == "1970-01-01_00-00-00_screenshot_002.png")
}

@Test func alreadyNamedImageIsNotRenamed() throws {
  let plan = try RenamePlanner.plan(inventory(["1970-01-01_00-00-00_screenshot.png"]))
  #expect(!plan.proposals[0].needsRename)
}

@Test func canonicalUnicodeNamesCollide() {
  #expect(NamingPolicy.collisionKey("CAFÉ.PNG") == NamingPolicy.collisionKey("cafe\u{301}.png"))
}

@Test func plannerRejectsPathTraversal() {
  #expect(throws: PlanningError.self) {
    try RenamePlanner.plan(inventory(["../outside.png"]))
  }
}
