import CoreServices
import Darwin
import Foundation
import ScreenshotCore

public enum SearchMetadataError: Error, LocalizedError {
  case invalidComment
  case tooLarge
  case verificationFailed

  public var errorDescription: String? {
    switch self {
    case .invalidComment: "Existing search metadata is invalid; it was left untouched."
    case .tooLarge: "Search metadata exceeds the size limit; existing comments were retained."
    case .verificationFailed: "Search metadata could not be verified."
    }
  }
}

/// Spotlight-readable comments; no embedded image content is rewritten.
public struct SearchMetadata {
  static let commentAttribute = "com.apple.metadata:kMDItemFinderComment"
  static let managedAttribute = "com.screenshot-mess.search-comment-v1"
  private static let limit = 60 * 1024

  public struct Result {
    public let changed: Bool
    public let truncated: Bool
  }

  public init() {}

  public func write(
    image: ImageRecord, directory: URL, text: RecognizedText, enrichment: Enrichment?
  ) throws -> Result {
    guard !image.name.isEmpty, image.name != ".", image.name != "..",
      !image.name.contains("/"), !image.name.contains("\0")
    else { throw ArchiveError.invalidRecord }
    var parts = ["Screenshot-Mess"]
    if let title = enrichment?.title { parts.append("Title: " + title) }
    if let description = enrichment?.description { parts.append(description) }
    if let keywords = enrichment?.keywords, !keywords.isEmpty {
      parts.append("Keywords: " + keywords.joined(separator: ", "))
    }
    if !text.transcript.isEmpty { parts.append("OCR:\n" + text.transcript) }
    guard parts.count > 1 else { return Result(changed: false, truncated: false) }
    let full = parts.joined(separator: "\n\n").replacingOccurrences(of: "\0", with: "")
    let truncated = full.utf8.count > 32 * 1024
    let generated =
      truncated
      ? String(decoding: full.utf8.prefix(32 * 1024), as: UTF8.self) + "\n[OCR truncated]" : full
    let root = try ArchiveIO.directory(directory)
    defer { close(root) }
    let descriptor = try ArchiveIO.openEntry(root, image.name)
    defer { close(descriptor) }
    try verify(descriptor, image: image)
    let original = try Self.readAttribute(Self.commentAttribute, descriptor: descriptor)
    let previous = try Self.readAttribute(Self.managedAttribute, descriptor: descriptor)
    let current = try Self.decode(original) ?? ""
    let managed = try Self.decode(previous)
    let merged = Self.merge(current: current, previous: managed, generated: generated)
    let bytes = try PropertyListSerialization.data(
      fromPropertyList: merged, format: .binary, options: 0)
    let marker = try PropertyListSerialization.data(
      fromPropertyList: generated, format: .binary, options: 0)
    guard bytes.count <= Self.limit, marker.count <= Self.limit else {
      throw SearchMetadataError.tooLarge
    }
    guard try Self.readAttribute(Self.commentAttribute, descriptor: descriptor) == original,
      try Self.readAttribute(Self.managedAttribute, descriptor: descriptor) == previous
    else { throw SearchMetadataError.verificationFailed }
    if original != bytes {
      try Self.setAttribute(Self.commentAttribute, data: bytes, descriptor: descriptor)
    }
    // Store our exact contribution so a later update removes only an unchanged suffix we own.
    if previous != marker {
      try Self.setAttribute(Self.managedAttribute, data: marker, descriptor: descriptor)
    }
    guard try Self.readAttribute(Self.commentAttribute, descriptor: descriptor) == bytes,
      try Self.readAttribute(Self.managedAttribute, descriptor: descriptor) == marker
    else { throw SearchMetadataError.verificationFailed }
    try verify(descriptor, image: image)
    try ArchiveIO().flush(descriptor, full: true)
    return Result(changed: original != bytes || previous != marker, truncated: truncated)
  }

  static func merge(current: String, previous: String?, generated: String) -> String {
    if current == generated || current.hasSuffix("\n\n" + generated) { return current }
    var user = current
    if let previous, !previous.isEmpty {
      if user == previous {
        user = ""
      } else if user.hasSuffix("\n\n" + previous) {
        user.removeLast(previous.count + 2)
      }
    }
    return user.isEmpty ? generated : user + "\n\n" + generated
  }

  private func verify(_ descriptor: Int32, image: ImageRecord) throws {
    guard lseek(descriptor, 0, SEEK_SET) == 0 else {
      throw ArchiveError.system(operation: "Read image for metadata verification", code: errno)
    }
    guard ArchiveIO.matches(try ArchiveIO.info(descriptor), image.identity),
      try ArchiveIO.hash(ArchiveIO.read(descriptor, limit: 100 * 1024 * 1024))
        == image.identity.sha256
    else { throw ArchiveError.changedSource }
  }

  static func readAttribute(_ name: String, descriptor: Int32) throws -> Data? {
    let count = fgetxattr(descriptor, name, nil, 0, 0, 0)
    if count < 0 && errno == ENOATTR { return nil }
    guard count >= 0 else {
      throw ArchiveError.system(operation: "Read search metadata", code: errno)
    }
    guard count <= limit else { throw SearchMetadataError.tooLarge }
    var data = Data(count: count)
    let result = data.withUnsafeMutableBytes {
      fgetxattr(descriptor, name, $0.baseAddress, $0.count, 0, 0)
    }
    guard result == count else { throw SearchMetadataError.verificationFailed }
    return data
  }

  static func setAttribute(_ name: String, data: Data, descriptor: Int32) throws {
    let result = data.withUnsafeBytes {
      fsetxattr(descriptor, name, $0.baseAddress, $0.count, 0, 0)
    }
    guard result == 0 else {
      throw ArchiveError.system(operation: "Write search metadata", code: errno)
    }
  }

  static func decode(_ data: Data?) throws -> String? {
    guard let data else { return nil }
    guard let value = try PropertyListSerialization.propertyList(from: data, format: nil) as? String
    else {
      throw SearchMetadataError.invalidComment
    }
    return value
  }

  /// Reindexing is asynchronous; success here does not mean Spotlight has finished.
  public static func requestIndexing(directory: URL) throws {
    _ = try command("/usr/bin/mdimport", arguments: ["-i", directory.path])
  }

  public static func isIndexed(file: URL) throws -> Bool {
    let canonical = file.resolvingSymlinksInPath().standardizedFileURL
    let descriptor = try ArchiveIO.directory(canonical.deletingLastPathComponent())
    defer { close(descriptor) }
    let image = try ArchiveIO.openEntry(descriptor, canonical.lastPathComponent)
    defer { close(image) }
    guard let expected = try decode(readAttribute(commentAttribute, descriptor: image)),
      let item = MDItemCreate(kCFAllocatorDefault, canonical.path as CFString),
      let actual = MDItemCopyAttribute(item, kMDItemFinderComment) as? String,
      expected == actual
    else { return false }
    let matches = try command(
      "/usr/bin/mdfind",
      arguments: [
        "-0", "-onlyin", canonical.deletingLastPathComponent().path,
        "kMDItemFinderComment == '*Screenshot-Mess*'cd",
      ])
    return matches.split(separator: 0).contains {
      String(decoding: $0, as: UTF8.self) == canonical.path
    }
  }

  private static func command(_ executable: String, arguments: [String]) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw SearchMetadataError.verificationFailed }
    return data
  }
}
