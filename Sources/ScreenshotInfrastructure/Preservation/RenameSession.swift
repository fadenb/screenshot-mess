import Darwin
import Foundation
import ScreenshotCore

public enum RenameError: Error, LocalizedError {
  case conflict(String)
  case busy
  case invalidJournal

  public var errorDescription: String? {
    switch self {
    case .conflict(let name):
      "Rename conflict or changed file: \(name). Files retained; inspect the run record."
    case .busy: "Another organizer is using this directory. Wait for it to finish."
    case .invalidJournal: "Invalid or incomplete run record; files were retained."
    }
  }
}

/// Durable per-image intent plus independent archives. Never removes a file or overwrites a name.
public final class RenameSession {
  struct Manifest: Codable {
    let schemaVersion: Int
    let directory: String
    let device: Int64
    let inode: UInt64
  }

  struct Operation: Codable {
    let schemaVersion: Int
    let archiveID: UUID
    let proposal: RenameProposal
  }

  enum Checkpoint { case archived, prepared, willRename, renamed, synced }

  public let runDirectory: URL
  private let directory: URL
  private let root: Int32
  private let lockFile: Int32
  private let run: Int32
  private let operations: Int32
  private let io: ArchiveIO
  private let checkpoint: (Checkpoint) throws -> Void
  private let identity: Manifest

  public convenience init(directory: URL) throws {
    try self.init(directory: directory, existingRun: nil)
  }

  public static func open(runDirectory: URL) throws -> RenameSession {
    let run = try ArchiveIO.directory(runDirectory)
    defer { close(run) }
    let manifest: Manifest = try read("run.json", parent: run)
    guard manifest.schemaVersion == 1 else { throw RenameError.invalidJournal }
    return try RenameSession(
      directory: URL(fileURLWithPath: manifest.directory), existingRun: runDirectory)
  }

  init(
    directory: URL, existingRun: URL? = nil, io: ArchiveIO = ArchiveIO(),
    checkpoint: @escaping (Checkpoint) throws -> Void = { _ in }
  ) throws {
    self.io = io
    self.checkpoint = checkpoint
    self.directory = directory.resolvingSymlinksInPath().standardizedFileURL
    let root = try ArchiveIO.directory(self.directory)
    var opened = [root]
    do {
      let meta = try Self.subdirectory(".screenshot-mess", parent: root)
      opened.append(meta)
      let lockFile = try ArchiveIO.checked(
        openat(meta, "lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600),
        "Open organizer lock")
      opened.append(lockFile)
      guard flock(lockFile, LOCK_EX | LOCK_NB) == 0 else { throw RenameError.busy }
      let runURL =
        existingRun?.standardizedFileURL
        ?? self.directory.appendingPathComponent(".screenshot-mess/\(UUID().uuidString)")
      guard UUID(uuidString: runURL.lastPathComponent) != nil,
        runURL.deletingLastPathComponent().path
          == self.directory.appendingPathComponent(".screenshot-mess").path
      else { throw RenameError.invalidJournal }
      if existingRun == nil {
        _ = try ArchiveIO.checked(
          mkdirat(meta, runURL.lastPathComponent, 0o700), "Create run record")
      }
      let run = try ArchiveIO.openEntry(meta, runURL.lastPathComponent, directory: true)
      opened.append(run)
      let info = try ArchiveIO.info(root)
      let manifest: Manifest
      if existingRun == nil {
        manifest = Manifest(
          schemaVersion: 1, directory: self.directory.path, device: Int64(info.st_dev),
          inode: info.st_ino)
        try Self.write(manifest, name: "run.json", parent: run, io: io)
      } else {
        manifest = try Self.read("run.json", parent: run)
        guard manifest.schemaVersion == 1, manifest.directory == self.directory.path,
          manifest.device == Int64(info.st_dev), manifest.inode == info.st_ino
        else { throw RenameError.invalidJournal }
      }
      let operations = try Self.subdirectory("operations", parent: run)
      opened.append(operations)
      let archives = try Self.subdirectory("archives", parent: run)
      close(archives)
      try io.flush(run)
      try io.flush(meta)
      try io.flush(root)
      self.root = root
      self.lockFile = lockFile
      self.run = run
      self.operations = operations
      self.runDirectory = runURL
      self.identity = manifest
      close(meta)
    } catch {
      for descriptor in opened.reversed() { close(descriptor) }
      throw error
    }
  }

  deinit {
    close(operations)
    close(run)
    close(lockFile)
    close(root)
  }

  public func apply(_ proposal: RenameProposal) throws {
    guard proposal.needsRename else { return }
    try Self.validate(proposal)
    guard !(try exists("undo.json", parent: run)) else { throw RenameError.invalidJournal }
    try validateDirectory()
    guard !(try exists(proposal.destinationName, parent: root)) else {
      throw RenameError.conflict(proposal.destinationName)
    }
    let id = UUID()
    _ = try VerifiedArchive().preserve(
      proposal.source, sourceDirectory: directory,
      archiveDirectory: runDirectory.appendingPathComponent("archives"), entryID: id)
    try checkpoint(.archived)
    let operation = Operation(schemaVersion: 1, archiveID: id, proposal: proposal)
    try Self.write(operation, name: id.uuidString + ".json", parent: operations, io: io)
    try checkpoint(.prepared)
    try reconcile(operation, undo: false)
  }

  /// Reconcile only recorded operations; does not rerun OCR or inference.
  public func recover(undo: Bool = false, progress: (String) -> Void = { _ in }) throws -> Int {
    try validateDirectory()
    if undo, !(try exists("undo.json", parent: run)) {
      try Self.write(["undo": true], name: "undo.json", parent: run, io: io)
    }
    let reversing = try exists("undo.json", parent: run)
    if reversing {
      let intent: [String: Bool] = try Self.read("undo.json", parent: run)
      guard intent == ["undo": true] else { throw RenameError.invalidJournal }
    }
    let names = try FileManager.default.contentsOfDirectory(
      atPath: runDirectory.appendingPathComponent("operations").path
    ).sorted()
    var count = 0
    for name in names {
      guard name.hasSuffix(".json"), let id = UUID(uuidString: String(name.dropLast(5))) else {
        throw RenameError.invalidJournal
      }
      let operation: Operation = try Self.read(name, parent: operations)
      guard operation.schemaVersion == 1, operation.archiveID == id else {
        throw RenameError.invalidJournal
      }
      try reconcile(operation, undo: reversing)
      count += 1
      progress(
        "\(reversing ? "Restored" : "Reconciled"): \(reversing ? operation.proposal.source.name : operation.proposal.destinationName)"
      )
    }
    return count
  }

  private func reconcile(_ operation: Operation, undo: Bool) throws {
    let proposal = operation.proposal
    try Self.validate(proposal)
    try validateDirectory()
    let receipt = try VerifiedArchive().verify(
      entryID: operation.archiveID,
      archiveDirectory: runDirectory.appendingPathComponent("archives"))
    guard receipt.image == proposal.source, receipt.sourceDirectory == directory.path else {
      throw RenameError.invalidJournal
    }
    let from = undo ? proposal.destinationName : proposal.source.name
    let to = undo ? proposal.source.name : proposal.destinationName
    let fromExists = try exists(from, parent: root)
    let toExists = try exists(to, parent: root)
    guard fromExists != toExists else { throw RenameError.conflict(from) }
    if fromExists {
      try verify(from, identity: proposal.source.identity)
      var current = stat()
      guard fstatat(root, from, &current, AT_SYMLINK_NOFOLLOW) == 0,
        ArchiveIO.matches(current, proposal.source.identity)
      else { throw RenameError.conflict(from) }
      try checkpoint(.willRename)
      _ = try ArchiveIO.checked(
        renameatx_np(root, from, root, to, UInt32(RENAME_EXCL)), "Rename without overwriting")
      try checkpoint(.renamed)
    }
    try verify(to, identity: proposal.source.identity)
    try io.flush(root)
    let target = try ArchiveIO.openEntry(root, to)
    defer { close(target) }
    try io.flush(target, full: true)
    try checkpoint(.synced)
  }

  private func verify(_ name: String, identity: FileIdentity) throws {
    let descriptor = try ArchiveIO.openEntry(root, name)
    defer { close(descriptor) }
    guard ArchiveIO.matches(try ArchiveIO.info(descriptor), identity),
      try ArchiveIO.hash(ArchiveIO.read(descriptor, limit: 100 * 1024 * 1024)) == identity.sha256
    else { throw RenameError.conflict(name) }
  }

  private func validateDirectory() throws {
    let descriptor = try ArchiveIO.directory(directory)
    defer { close(descriptor) }
    let info = try ArchiveIO.info(descriptor)
    guard Int64(info.st_dev) == identity.device, info.st_ino == identity.inode else {
      throw RenameError.invalidJournal
    }
  }

  private func exists(_ name: String, parent: Int32) throws -> Bool {
    var info = stat()
    if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return true }
    guard errno == ENOENT else {
      throw ArchiveError.system(operation: "Inspect rename path", code: errno)
    }
    return false
  }

  private static func validate(_ proposal: RenameProposal) throws {
    for name in [proposal.source.name, proposal.destinationName] {
      guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0"),
        name.utf8.count <= 255
      else { throw RenameError.invalidJournal }
    }
    guard proposal.source.name != proposal.destinationName,
      (proposal.source.name as NSString).pathExtension.lowercased()
        == (proposal.destinationName as NSString).pathExtension.lowercased()
    else { throw RenameError.invalidJournal }
  }

  private static func subdirectory(_ name: String, parent: Int32) throws -> Int32 {
    if mkdirat(parent, name, 0o700) != 0 && errno != EEXIST {
      throw ArchiveError.system(operation: "Create run directory", code: errno)
    }
    return try ArchiveIO.openEntry(parent, name, directory: true)
  }

  private static func write(_ value: some Encodable, name: String, parent: Int32, io: ArchiveIO)
    throws
  {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let descriptor = try io.create(encoder.encode(value), name: name, parent: parent)
    defer { close(descriptor) }
    try io.flush(descriptor, full: true)
    try io.flush(parent)
    try io.flush(descriptor, full: true)
  }

  private static func read<T: Decodable>(_ name: String, parent: Int32) throws -> T {
    let descriptor = try ArchiveIO.openEntry(parent, name)
    defer { close(descriptor) }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(T.self, from: ArchiveIO.read(descriptor, limit: 64 * 1024))
  }
}
