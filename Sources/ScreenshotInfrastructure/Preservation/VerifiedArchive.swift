import Darwin
import Foundation
import ScreenshotCore

/// Copy-only preservation. Never deletes files, including failed/incomplete archive entries.
public struct VerifiedArchive {
  public let maximumBytes: Int
  private let io: ArchiveIO
  private let checkpoint: (Checkpoint) throws -> Void

  enum Checkpoint: CaseIterable {
    case sourceRead, entryCreated, originalWritten, originalSynced, originalVerified
    case receiptWritten, receiptSynced, directoriesSynced
  }

  public init(maximumBytes: Int = 100 * 1024 * 1024) {
    self.init(maximumBytes: maximumBytes, io: ArchiveIO(), checkpoint: { _ in })
  }

  init(
    maximumBytes: Int = 100 * 1024 * 1024, io: ArchiveIO = ArchiveIO(),
    checkpoint: @escaping (Checkpoint) throws -> Void
  ) {
    self.maximumBytes = max(1, maximumBytes)
    self.io = io
    self.checkpoint = checkpoint
  }

  /// Both directories must already exist. A fresh UUID directory is reserved atomically.
  public func preserve(
    _ image: ImageRecord, sourceDirectory: URL, archiveDirectory: URL,
    entryID: UUID = UUID(), now: Date = Date()
  ) throws -> ArchiveReceipt {
    guard Self.valid(image), image.identity.byteCount <= maximumBytes else {
      throw ArchiveError.invalidRecord
    }
    let sourceRoot = try ArchiveIO.directory(sourceDirectory)
    defer { close(sourceRoot) }
    let source = try ArchiveIO.openEntry(sourceRoot, image.name)
    defer { close(source) }
    let before = try ArchiveIO.info(source)
    guard ArchiveIO.matches(before, image.identity) else { throw ArchiveError.changedSource }
    let bytes = try ArchiveIO.read(source, limit: maximumBytes)
    guard ArchiveIO.hash(bytes) == image.identity.sha256 else { throw ArchiveError.changedSource }
    try revalidate(source, parent: sourceRoot, image: image, before: before)
    try checkpoint(.sourceRead)

    let root = try ArchiveIO.directory(archiveDirectory)
    defer { close(root) }
    _ = try ArchiveIO.checked(mkdirat(root, entryID.uuidString, 0o700), "Reserve archive entry")
    let entry = try ArchiveIO.openEntry(root, entryID.uuidString, directory: true)
    defer { close(entry) }
    try checkpoint(.entryCreated)
    let original = try io.create(bytes, name: "original", parent: entry)
    defer { close(original) }
    try checkpoint(.originalWritten)
    try io.flush(original, full: true)
    try checkpoint(.originalSynced)
    let copied = try ArchiveIO.openEntry(entry, "original")
    defer { close(copied) }
    guard try ArchiveIO.hash(ArchiveIO.read(copied, limit: maximumBytes)) == image.identity.sha256
    else {
      throw ArchiveError.invalidArchive
    }
    try checkpoint(.originalVerified)
    try revalidate(source, parent: sourceRoot, image: image, before: before)

    let receipt = ArchiveReceipt(
      entryID: entryID, sourceDirectory: sourceDirectory.standardizedFileURL.path,
      image: image, archivedAt: now)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let manifest = try io.create(encoder.encode(receipt), name: "receipt.json", parent: entry)
    defer { close(manifest) }
    try checkpoint(.receiptWritten)
    try io.flush(manifest, full: true)
    try checkpoint(.receiptSynced)
    try io.flush(entry)
    try io.flush(root)
    // Flush directory changes through the drive too, after syncing both directories.
    try io.flush(manifest, full: true)
    try checkpoint(.directoriesSynced)
    try revalidate(source, parent: sourceRoot, image: image, before: before)
    return receipt
  }

  /// Re-read bytes and receipt; a receipt alone never proves the original is intact.
  public func verify(entryID: UUID, archiveDirectory: URL) throws -> ArchiveReceipt {
    let root = try ArchiveIO.directory(archiveDirectory)
    defer { close(root) }
    let entry = try ArchiveIO.openEntry(root, entryID.uuidString, directory: true)
    defer { close(entry) }
    let manifest = try ArchiveIO.openEntry(entry, "receipt.json")
    defer { close(manifest) }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let receipt = try decoder.decode(
      ArchiveReceipt.self, from: ArchiveIO.read(manifest, limit: 64 * 1024))
    guard receipt.schemaVersion == 1, receipt.entryID == entryID, Self.valid(receipt.image),
      receipt.image.identity.byteCount <= maximumBytes
    else { throw ArchiveError.invalidArchive }
    let original = try ArchiveIO.openEntry(entry, "original")
    defer { close(original) }
    let bytes = try ArchiveIO.read(original, limit: maximumBytes)
    guard bytes.count == receipt.image.identity.byteCount,
      ArchiveIO.hash(bytes) == receipt.image.identity.sha256
    else { throw ArchiveError.invalidArchive }
    return receipt
  }

  private static func valid(_ image: ImageRecord) -> Bool {
    !image.name.isEmpty && image.name != "." && image.name != ".."
      && !image.name.contains("/") && !image.name.contains("\0")
      && image.identity.byteCount > 0 && image.identity.sha256.utf8.count == 64
      && image.identity.sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  private func revalidate(_ source: Int32, parent: Int32, image: ImageRecord, before: stat) throws {
    var current = stat()
    guard fstatat(parent, image.name, &current, AT_SYMLINK_NOFOLLOW) == 0,
      ArchiveIO.unchanged(before, current), ArchiveIO.unchanged(before, try ArchiveIO.info(source))
    else { throw ArchiveError.changedSource }
  }
}
