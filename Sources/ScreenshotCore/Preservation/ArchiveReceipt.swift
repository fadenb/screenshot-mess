import Foundation

/// Records a byte-preserved original. It is not authorization to mutate its source.
public struct ArchiveReceipt: Codable, Sendable, Equatable {
  public let schemaVersion: Int
  public let entryID: UUID
  public let sourceDirectory: String
  public let image: ImageRecord
  public let archivedAt: Date

  public init(entryID: UUID, sourceDirectory: String, image: ImageRecord, archivedAt: Date) {
    self.schemaVersion = 1
    self.entryID = entryID
    self.sourceDirectory = sourceDirectory
    self.image = image
    self.archivedAt = archivedAt
  }
}
