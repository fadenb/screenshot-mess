import Foundation

/// A snapshot, not permission to mutate a file. Apply must revalidate it.
public struct FileIdentity: Codable, Sendable, Equatable {
  public let device: Int64
  public let inode: UInt64
  public let byteCount: Int64
  public let modifiedSeconds: Int64
  public let modifiedNanoseconds: Int64
  public let sha256: String

  public init(
    device: Int64, inode: UInt64, byteCount: Int64, modifiedSeconds: Int64,
    modifiedNanoseconds: Int64, sha256: String
  ) {
    self.device = device
    self.inode = inode
    self.byteCount = byteCount
    self.modifiedSeconds = modifiedSeconds
    self.modifiedNanoseconds = modifiedNanoseconds
    self.sha256 = sha256
  }
}

public enum TimestampSource: String, Codable, Sendable {
  case filename
  case creationTime
  case modificationTime
}

public struct ImageRecord: Codable, Sendable, Equatable {
  public let name: String
  public let identity: FileIdentity
  public let capturedAt: Date
  public let timestampSource: TimestampSource

  public init(
    name: String, identity: FileIdentity, capturedAt: Date, timestampSource: TimestampSource
  ) {
    self.name = name
    self.identity = identity
    self.capturedAt = capturedAt
    self.timestampSource = timestampSource
  }
}

public struct SkippedFile: Codable, Sendable, Equatable {
  public let name: String
  public let reason: String

  public init(name: String, reason: String) {
    self.name = name
    self.reason = reason
  }
}

public struct FolderInventory: Encodable, Sendable {
  public let schemaVersion = 1
  public let directory: String
  public let timeZone: String
  public let images: [ImageRecord]
  public let skipped: [SkippedFile]
  /// Includes directories, symlinks, and unsupported files to reserve their names.
  public let occupiedNames: [String]

  public init(
    directory: String, timeZone: String, images: [ImageRecord], skipped: [SkippedFile],
    occupiedNames: [String]
  ) {
    self.directory = directory
    self.timeZone = timeZone
    self.images = images
    self.skipped = skipped
    self.occupiedNames = occupiedNames
  }
}
