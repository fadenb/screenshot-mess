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

@Test func renameArchivesPreservesIdentityAndUndoIsRepeatable() throws {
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
    let archives = try FileManager.default.contentsOfDirectory(
      atPath: run.appendingPathComponent("archives").path)
    let id = try #require(archives.first.flatMap(UUID.init(uuidString:)))
    #expect(
      try VerifiedArchive().verify(
        entryID: id, archiveDirectory: run.appendingPathComponent("archives")
      ).image == proposal.source)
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
    #expect(throws: ArchiveError.self) { try session.apply(different) }
    #expect(throws: RenameError.self) {
      try session.apply(RenameProposal(source: proposal.source, destinationName: "../outside.png"))
    }
  }
}

private enum Interrupted: Error { case simulated }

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

@Test func undoRefusesChangedImageAndKeepsArchivedOriginal() throws {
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
    let archive = session.runDirectory.appendingPathComponent("archives")
    let entries = try FileManager.default.contentsOfDirectory(atPath: archive.path)
    let id = try #require(entries.first.flatMap(UUID.init(uuidString:)))
    #expect(
      try VerifiedArchive().verify(entryID: id, archiveDirectory: archive).image == proposal.source)
  }
}
