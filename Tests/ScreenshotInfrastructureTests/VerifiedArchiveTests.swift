import Darwin
import Foundation
import ScreenshotCore
import Testing

@testable import ScreenshotInfrastructure

private struct ArchiveFixture {
  let source: URL
  let archive: URL
  let image: ImageRecord
  let bytes: Data

  init(_ root: URL) throws {
    source = root.appendingPathComponent("source")
    archive = root.appendingPathComponent("archive")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
    let url = source.appendingPathComponent("Screenshot 2026-10-04 at 21.30.00.png")
    try makePNG(url)
    bytes = try Data(contentsOf: url)
    let inventory = try DirectoryScanner(minimumAge: 0).scan(
      directory: source, timeZone: #require(TimeZone(identifier: "UTC")), now: .distantFuture)
    image = try #require(inventory.images.first)
  }

  var sourceFile: URL { source.appendingPathComponent(image.name) }
  func entry(_ id: UUID) -> URL { archive.appendingPathComponent(id.uuidString) }

  func preserve(_ store: VerifiedArchive = VerifiedArchive(), id: UUID = UUID()) throws
    -> ArchiveReceipt
  {
    try store.preserve(
      image, sourceDirectory: source, archiveDirectory: archive, entryID: id,
      now: Date(timeIntervalSince1970: 1_791_147_600))
  }

  func expectSourceUnchanged() throws {
    #expect(try Data(contentsOf: sourceFile) == bytes)
    #expect(try FileManager.default.contentsOfDirectory(atPath: source.path) == [image.name])
  }
}

@Test func archiveIsIndependentVerifiedAndUsesISOTimestamps() throws {
  try withFixtureFolder { root in
    let fixture = try ArchiveFixture(root)
    let receipt = try fixture.preserve()
    let store = VerifiedArchive()
    #expect(
      try store.verify(entryID: receipt.entryID, archiveDirectory: fixture.archive) == receipt)
    let original = fixture.entry(receipt.entryID).appendingPathComponent("original")
    #expect(try Data(contentsOf: original) == fixture.bytes)
    var archivedInfo = stat()
    #expect(lstat(original.path, &archivedInfo) == 0)
    #expect(archivedInfo.st_ino != fixture.image.identity.inode)
    #expect(archivedInfo.st_mode & 0o777 == 0o600)
    let json = try String(
      contentsOf: fixture.entry(receipt.entryID).appendingPathComponent("receipt.json"),
      encoding: .utf8)
    #expect(json.contains("2026-10-04T21:30:00Z"))
    try fixture.expectSourceUnchanged()
    // A later source edit cannot alter the archived bytes (no hard-link backup).
    try Data("edited".utf8).write(to: fixture.sourceFile)
    #expect(
      try store.verify(entryID: receipt.entryID, archiveDirectory: fixture.archive) == receipt)
  }
}

@Test func archiveReservationNeverOverwritesAnExistingEntry() throws {
  try withFixtureFolder { root in
    let fixture = try ArchiveFixture(root)
    let receipt = try fixture.preserve()
    let manifest = fixture.entry(receipt.entryID).appendingPathComponent("receipt.json")
    let saved = try Data(contentsOf: manifest)
    #expect(throws: ArchiveError.self) { try fixture.preserve(id: receipt.entryID) }
    #expect(try Data(contentsOf: manifest) == saved)
    try fixture.expectSourceUnchanged()
  }
}

@Test func archiveRejectsStaleSourcesAndTraversal() throws {
  try withFixtureFolder { root in
    let fixture = try ArchiveFixture(root)
    let invalid = ImageRecord(
      name: "../outside.png", identity: fixture.image.identity,
      capturedAt: fixture.image.capturedAt,
      timestampSource: .filename)
    #expect(throws: ArchiveError.self) {
      try VerifiedArchive().preserve(
        invalid, sourceDirectory: fixture.source, archiveDirectory: fixture.archive)
    }
    #expect(throws: ArchiveError.self) { try fixture.preserve(VerifiedArchive(maximumBytes: 1)) }
    try Data("changed source".utf8).write(to: fixture.sourceFile)
    #expect(throws: ArchiveError.self) { try fixture.preserve() }
    #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.archive.path).isEmpty)
    #expect(try Data(contentsOf: fixture.sourceFile) == Data("changed source".utf8))
  }
}

@Test func archiveRejectsSourceAndDirectorySymlinks() throws {
  try withFixtureFolder { root in
    let fixture = try ArchiveFixture(root)
    let link = root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.archive)
    #expect(throws: ArchiveError.self) {
      try VerifiedArchive().preserve(
        fixture.image, sourceDirectory: fixture.source, archiveDirectory: link)
    }
    #expect(throws: ArchiveError.self) {
      try VerifiedArchive().preserve(
        fixture.image, sourceDirectory: link, archiveDirectory: fixture.archive)
    }
    let moved = fixture.source.appendingPathComponent("moved.png")
    try FileManager.default.moveItem(at: fixture.sourceFile, to: moved)
    try FileManager.default.createSymbolicLink(at: fixture.sourceFile, withDestinationURL: moved)
    #expect(throws: ArchiveError.self) { try fixture.preserve() }
    #expect(try Data(contentsOf: moved) == fixture.bytes)
  }
}

@Test func archiveHandlesInterruptedAndShortWrites() throws {
  try withFixtureFolder { root in
    let fixture = try ArchiveFixture(root)
    var calls = 0
    let io = ArchiveIO(write: { descriptor, bytes, count in
      calls += 1
      if calls == 1 {
        errno = EINTR
        return -1
      }
      return Darwin.write(descriptor, bytes, min(count, 7))
    })
    let receipt = try fixture.preserve(VerifiedArchive(io: io, checkpoint: { _ in }))
    #expect(calls > 2)
    #expect(
      try VerifiedArchive().verify(entryID: receipt.entryID, archiveDirectory: fixture.archive)
        == receipt)
    try fixture.expectSourceUnchanged()
  }
}

@Test(arguments: [ENOSPC, EACCES, EIO])
func archiveRetainsPartialWritesOnFailure(code: Int32) throws {
  try withFixtureFolder { root in
    let fixture = try ArchiveFixture(root)
    let id = UUID()
    var calls = 0
    let io = ArchiveIO(write: { descriptor, bytes, count in
      calls += 1
      if calls == 1 { return Darwin.write(descriptor, bytes, min(count, 7)) }
      errno = code
      return -1
    })
    #expect(throws: ArchiveError.self) {
      try fixture.preserve(VerifiedArchive(io: io, checkpoint: { _ in }), id: id)
    }
    #expect(
      try Data(contentsOf: fixture.entry(id).appendingPathComponent("original"))
        == fixture.bytes.prefix(7))
    #expect(
      !FileManager.default.fileExists(
        atPath: fixture.entry(id).appendingPathComponent("receipt.json").path))
    #expect(throws: ArchiveError.self) {
      try VerifiedArchive().verify(entryID: id, archiveDirectory: fixture.archive)
    }
    try fixture.expectSourceUnchanged()
  }
}

@Test func archiveFailsClosedWhenFullSyncFails() throws {
  try withFixtureFolder { root in
    let fixture = try ArchiveFixture(root)
    let id = UUID()
    let io = ArchiveIO(sync: { _, _ in
      errno = EIO
      return -1
    })
    #expect(throws: ArchiveError.self) {
      try fixture.preserve(VerifiedArchive(io: io, checkpoint: { _ in }), id: id)
    }
    #expect(
      try Data(contentsOf: fixture.entry(id).appendingPathComponent("original")) == fixture.bytes)
    #expect(
      !FileManager.default.fileExists(
        atPath: fixture.entry(id).appendingPathComponent("receipt.json").path))
    try fixture.expectSourceUnchanged()
  }
}

private enum SimulatedInterruption: Error { case stopped }

@Test(arguments: VerifiedArchive.Checkpoint.allCases)
func archiveInterruptionNeverChangesSource(stage: VerifiedArchive.Checkpoint) throws {
  try withFixtureFolder { root in
    let fixture = try ArchiveFixture(root)
    let store = VerifiedArchive { current in
      if current == stage { throw SimulatedInterruption.stopped }
    }
    #expect(throws: SimulatedInterruption.self) { try fixture.preserve(store) }
    try fixture.expectSourceUnchanged()
  }
}

@Test func archiveDetectsSourceReplacementDuringPreservation() throws {
  try withFixtureFolder { root in
    let fixture = try ArchiveFixture(root)
    let replacement = Data("another writer's bytes".utf8)
    let store = VerifiedArchive { stage in
      if stage == .originalVerified {
        try replacement.write(to: fixture.sourceFile, options: .atomic)
      }
    }
    #expect(throws: ArchiveError.self) { try fixture.preserve(store) }
    #expect(try Data(contentsOf: fixture.sourceFile) == replacement)
  }
}

@Test(arguments: ["bytes", "receipt", "schema", "entryID", "symlink"])
func archiveVerificationRejectsTampering(kind: String) throws {
  try withFixtureFolder { root in
    let fixture = try ArchiveFixture(root)
    let receipt = try fixture.preserve()
    let entry = fixture.entry(receipt.entryID)
    let original = entry.appendingPathComponent("original")
    let manifest = entry.appendingPathComponent("receipt.json")
    switch kind {
    case "bytes": try Data("damaged".utf8).write(to: original)
    case "receipt": try Data("incomplete JSON".utf8).write(to: manifest)
    case "symlink":
      try FileManager.default.moveItem(at: original, to: entry.appendingPathComponent("saved"))
      try FileManager.default.createSymbolicLink(
        at: original, withDestinationURL: fixture.sourceFile)
    default:
      var json = try #require(
        JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
      if kind == "schema" {
        json["schemaVersion"] = 99
      } else {
        json["entryID"] = UUID().uuidString
      }
      try JSONSerialization.data(withJSONObject: json).write(to: manifest)
    }
    #expect(throws: (any Error).self) {
      try VerifiedArchive().verify(entryID: receipt.entryID, archiveDirectory: fixture.archive)
    }
    try fixture.expectSourceUnchanged()
  }
}
