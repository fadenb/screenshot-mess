import Darwin
import Foundation
import ScreenshotCore
import Testing

@testable import ScreenshotInfrastructure

private func renameFixture(_ root: URL) throws -> RenameProposal {
  try makePNG(root.appendingPathComponent("Screenshot 2026-10-04 at 18.30.00.png"))
  let scan = try DirectoryScanner(minimumAge: 0).scan(directory: root, timeZone: .gmt)
  return try #require(
    RenamePlanner.plan(scan, titles: [scan.images[0].name: "Project Notes"], markRenamed: true)
      .proposals.first)
}

@Test func renameWithoutBackupPreservesIdentityAndUndoIsRepeatable() throws {
  try withFixtureFolder { root in
    let proposal = try renameFixture(root)
    #expect(proposal.destinationName == "2026-10-04_18-30-00_project-notes_SM-renamed.png")
    let before = try Data(contentsOf: root.appendingPathComponent(proposal.source.name))
    var session: RenameSession? = try RenameSession(directory: root)
    let run = try #require(session?.runDirectory)
    try session?.apply(proposal)
    #expect(
      !FileManager.default.fileExists(
        atPath: root.appendingPathComponent(proposal.source.name).path))
    #expect(try Data(contentsOf: root.appendingPathComponent(proposal.destinationName)) == before)
    let renamed = try DirectoryScanner(minimumAge: 0).scan(directory: root, timeZone: .gmt)
    #expect(renamed.images.first?.identity == proposal.source.identity)
    #expect(try session?.recover() == 1)
    session = nil
    let reopened = try RenameSession.open(runDirectory: run)
    #expect(try reopened.recover(undo: true) == 1)
    #expect(try reopened.recover() == 1)  // Resume honors durable undo intent.
    #expect(try Data(contentsOf: root.appendingPathComponent(proposal.source.name)) == before)
    #expect(
      !FileManager.default.fileExists(
        atPath: root.appendingPathComponent(proposal.destinationName).path))
    #expect(!FileManager.default.fileExists(atPath: run.appendingPathComponent("archives").path))
    let records = try FileManager.default.contentsOfDirectory(atPath: run.path)
    #expect(Set(records) == ["run.json", "operations", "undo.json"])
  }
}

@Test func renameRejectsCollisionsChangedSourcesAndConcurrentRuns() throws {
  try withFixtureFolder { root in
    let proposal = try renameFixture(root)
    let session = try RenameSession(directory: root)
    #expect(throws: RenameError.self) { try RenameSession(directory: root) }
    let occupied = root.appendingPathComponent(proposal.destinationName)
    try Data("existing".utf8).write(to: occupied)
    #expect(throws: RenameError.self) { try session.apply(proposal) }
    #expect(try Data(contentsOf: occupied) == Data("existing".utf8))
    let different = RenameProposal(
      source: proposal.source, destinationName: "2026-10-04_18-30-00_different_SM-renamed.png")
    try Data("changed".utf8).write(to: root.appendingPathComponent(proposal.source.name))
    #expect(throws: RenameError.self) { try session.apply(different) }
    #expect(throws: RenameError.self) {
      try session.apply(RenameProposal(source: proposal.source, destinationName: "../outside.png"))
    }
  }
}

private enum Interrupted: Error { case simulated }

@Test func legacyRunRecoversWithoutRequiringAnArchive() throws {
  try withFixtureFolder { root in
    let proposal = try renameFixture(root)
    var session: RenameSession? = try RenameSession(directory: root)
    let run = try #require(session?.runDirectory)
    try session?.apply(proposal)
    session = nil
    let operations = run.appendingPathComponent("operations")
    let name = try #require(FileManager.default.contentsOfDirectory(atPath: operations.path).first)
    let record = operations.appendingPathComponent(name)
    var json = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
    json["schemaVersion"] = 1
    json["archiveID"] = json.removeValue(forKey: "id")
    try JSONSerialization.data(withJSONObject: json).write(to: record)
    let reopened = try RenameSession.open(runDirectory: run)
    #expect(try reopened.recover() == 1)
    #expect(try reopened.recover(undo: true) == 1)
    #expect(
      FileManager.default.fileExists(atPath: root.appendingPathComponent(proposal.source.name).path)
    )
    #expect(!FileManager.default.fileExists(atPath: run.appendingPathComponent("archives").path))
  }
}

@Test(arguments: [false, true])
func interruptedRenameReconcilesBeforeOrAfterMutation(afterRename: Bool) throws {
  try withFixtureFolder { root in
    let proposal = try renameFixture(root)
    var session: RenameSession? = try RenameSession(
      directory: root,
      checkpoint: { point in
        switch point {
        case .prepared where !afterRename: throw Interrupted.simulated
        case .renamed where afterRename: throw Interrupted.simulated
        default: break
        }
      })
    let run = try #require(session?.runDirectory)
    #expect(throws: Interrupted.self) { try session?.apply(proposal) }
    session = nil
    let recovered = try RenameSession.open(runDirectory: run)
    #expect(try recovered.recover() == 1)
    #expect(
      FileManager.default.fileExists(
        atPath: root.appendingPathComponent(proposal.destinationName).path))
    #expect(try recovered.recover(undo: true) == 1)
    #expect(
      FileManager.default.fileExists(atPath: root.appendingPathComponent(proposal.source.name).path)
    )
  }
}

@Test func concurrentDestinationAndUndoCollisionNeverOverwrite() throws {
  try withFixtureFolder { root in
    let proposal = try renameFixture(root)
    var session: RenameSession? = try RenameSession(
      directory: root,
      checkpoint: { point in
        if case .prepared = point {
          try Data("racing destination".utf8).write(
            to: root.appendingPathComponent(proposal.destinationName))
        }
      })
    let run = try #require(session?.runDirectory)
    #expect(throws: RenameError.self) { try session?.apply(proposal) }
    session = nil
    let recovered = try RenameSession.open(runDirectory: run)
    #expect(throws: RenameError.self) { try recovered.recover(undo: true) }
    #expect(
      try Data(contentsOf: root.appendingPathComponent(proposal.destinationName))
        == Data("racing destination".utf8))
    #expect(
      FileManager.default.fileExists(atPath: root.appendingPathComponent(proposal.source.name).path)
    )
  }
}

@Test func journalWriteFailureLeavesSourceUntouched() throws {
  try withFixtureFolder { root in
    let proposal = try renameFixture(root)
    var failing = false
    var io = ArchiveIO()
    io.write = { descriptor, buffer, count in
      if failing {
        errno = ENOSPC
        return -1
      }
      return Darwin.write(descriptor, buffer, count)
    }
    let session = try RenameSession(directory: root, io: io)
    failing = true
    #expect(throws: ArchiveError.self) { try session.apply(proposal) }
    #expect(
      FileManager.default.fileExists(atPath: root.appendingPathComponent(proposal.source.name).path)
    )
    #expect(
      !FileManager.default.fileExists(
        atPath: root.appendingPathComponent(proposal.destinationName).path))
    #expect(throws: (any Error).self) { try session.recover() }
  }
}

@Test func exclusiveSyscallRejectsDestinationCreatedAfterValidation() throws {
  try withFixtureFolder { root in
    let proposal = try renameFixture(root)
    let source = root.appendingPathComponent(proposal.source.name)
    let destination = root.appendingPathComponent(proposal.destinationName)
    let bytes = try Data(contentsOf: source)
    let session = try RenameSession(
      directory: root,
      checkpoint: { point in
        if case .willRename = point { try Data("concurrent file".utf8).write(to: destination) }
      })
    #expect(throws: ArchiveError.self) { try session.apply(proposal) }
    #expect(try Data(contentsOf: source) == bytes)
    #expect(try Data(contentsOf: destination) == Data("concurrent file".utf8))
  }
}

@Test func undoRefusesChangedImageWithoutAlteringIt() throws {
  try withFixtureFolder { root in
    let proposal = try renameFixture(root)
    let session = try RenameSession(directory: root)
    try session.apply(proposal)
    let destination = root.appendingPathComponent(proposal.destinationName)
    try Data("edited image".utf8).write(to: destination)
    #expect(throws: RenameError.self) { try session.recover(undo: true) }
    #expect(try Data(contentsOf: destination) == Data("edited image".utf8))
    #expect(
      !FileManager.default.fileExists(
        atPath: root.appendingPathComponent(proposal.source.name).path))
  }
}
