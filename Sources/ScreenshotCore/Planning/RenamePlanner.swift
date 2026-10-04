import Foundation

public struct RenameProposal: Codable, Sendable, Equatable {
  public let source: ImageRecord
  public let destinationName: String
  public var needsRename: Bool { source.name != destinationName }
}

public struct RenamePlan: Encodable, Sendable {
  public let schemaVersion = 1
  public let directory: String
  public let timeZone: String
  public let proposals: [RenameProposal]
  public let skipped: [SkippedFile]
  public let warnings: [SkippedFile]
}

public enum PlanningError: Error {
  case invalidTimeZone(String)
  case invalidSourceName(String)
  case duplicateSource(String)
}

public enum RenamePlanner {
  public static func plan(
    _ inventory: FolderInventory, titles: [String: String] = [:], warnings: [SkippedFile] = []
  ) throws -> RenamePlan {
    guard let timeZone = TimeZone(identifier: inventory.timeZone) else {
      throw PlanningError.invalidTimeZone(inventory.timeZone)
    }
    var occupied = Set(inventory.occupiedNames.map(NamingPolicy.collisionKey))
    var sources = Set<String>()
    for image in inventory.images {
      guard !image.name.isEmpty, !image.name.contains("/"), !image.name.contains("\0"),
        ["png", "jpg", "jpeg"].contains((image.name as NSString).pathExtension.lowercased())
      else { throw PlanningError.invalidSourceName(image.name) }
      let key = NamingPolicy.collisionKey(image.name)
      guard sources.insert(key).inserted else { throw PlanningError.duplicateSource(image.name) }
      occupied.insert(key)
    }

    // Never assume another source name will be freed by a future rename.
    var proposals: [RenameProposal] = []
    for image in inventory.images.sorted(by: { $0.name < $1.name }) {
      let fileExtension = (image.name as NSString).pathExtension
      var sequence = 1
      var destination: String
      repeat {
        destination = NamingPolicy.filename(
          capturedAt: image.capturedAt, timeZone: timeZone, title: titles[image.name],
          fileExtension: fileExtension, sequence: sequence)
        if destination == image.name || !occupied.contains(NamingPolicy.collisionKey(destination)) {
          break
        }
        sequence += 1
      } while true
      occupied.insert(NamingPolicy.collisionKey(destination))
      proposals.append(RenameProposal(source: image, destinationName: destination))
    }
    return RenamePlan(
      directory: inventory.directory, timeZone: inventory.timeZone, proposals: proposals,
      skipped: inventory.skipped, warnings: warnings)
  }
}
