import CryptoKit
import Darwin
import Foundation
import ImageIO
import ScreenshotCore

public enum ScanError: Error, LocalizedError {
  case invalidDirectory(String)
  case unreadable(String)

  public var errorDescription: String? {
    switch self {
    case .invalidDirectory(let path): "Not a directory: \(path)"
    case .unreadable(let message): message
    }
  }
}

/// Top-level only. Reads a bounded snapshot through a no-follow descriptor.
public struct DirectoryScanner {
  public let minimumAge: TimeInterval
  public let maximumBytes: Int

  public init(minimumAge: TimeInterval = 2, maximumBytes: Int = 100 * 1024 * 1024) {
    self.minimumAge = max(0, minimumAge)
    self.maximumBytes = max(1, maximumBytes)
  }

  public func scan(
    directory: URL, timeZone: TimeZone, now: Date = Date()
  ) throws -> FolderInventory {
    // Follow the explicitly selected folder (e.g. Documents linked to OneDrive),
    // while retaining no-follow reads for individual image entries.
    let root = directory.resolvingSymlinksInPath().standardizedFileURL
    var info = stat()
    guard lstat(root.path, &info) == 0 else {
      let code = errno
      throw ScanError.unreadable(
        "Cannot access directory \(root.path): \(String(cString: strerror(code))) (POSIX \(code))")
    }
    guard info.st_mode & S_IFMT == S_IFDIR else {
      throw ScanError.invalidDirectory(root.path)
    }
    let names = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
    var images: [ImageRecord] = []
    var skipped: [SkippedFile] = []
    for name in names {
      do {
        images.append(try inspect(root.appendingPathComponent(name), timeZone: timeZone, now: now))
      } catch {
        skipped.append(SkippedFile(name: name, reason: error.localizedDescription))
      }
    }
    return FolderInventory(
      directory: root.path, timeZone: timeZone.identifier, images: images, skipped: skipped,
      occupiedNames: names)
  }

  private func inspect(_ url: URL, timeZone: TimeZone, now: Date) throws -> ImageRecord {
    guard !url.lastPathComponent.hasPrefix("."),
      ["png", "jpg", "jpeg"].contains(url.pathExtension.lowercased())
    else { throw ScanError.unreadable("Hidden entry or unsupported image extension") }

    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard descriptor >= 0 else {
      throw ScanError.unreadable("Cannot open as a regular image (symlink or access error)")
    }
    defer { close(descriptor) }
    var before = stat()
    guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG else {
      throw ScanError.unreadable("Not a regular file")
    }
    guard before.st_size > 0, before.st_size <= maximumBytes else {
      throw ScanError.unreadable("Empty image or image exceeds \(maximumBytes) byte limit")
    }
    let modified = Date(
      timeIntervalSince1970: Double(before.st_mtimespec.tv_sec)
        + Double(before.st_mtimespec.tv_nsec) / 1_000_000_000)
    guard now.timeIntervalSince(modified) >= minimumAge else {
      throw ScanError.unreadable("Recently modified image; retry once writing has finished")
    }
    let data = try readSnapshot(descriptor, expectedSize: Int(before.st_size))
    var after = stat()
    var current = stat()
    guard fstat(descriptor, &after) == 0, lstat(url.path, &current) == 0,
      sameSnapshot(before, after), sameSnapshot(before, current)
    else { throw ScanError.unreadable("Image changed while scanning; retry later") }

    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let type = CGImageSourceGetType(source) as String?,
      type == "public.png" || type == "public.jpeg",
      CGImageSourceGetStatus(source) == .statusComplete,
      let thumbnail = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: 64,
          kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary),
      thumbnail.width > 0, thumbnail.height > 0
    else { throw ScanError.unreadable("Image cannot be decoded as a complete PNG or JPEG") }
    let matchesExtension =
      type == "public.png"
      ? url.pathExtension.lowercased() == "png"
      : ["jpg", "jpeg"].contains(url.pathExtension.lowercased())
    guard matchesExtension else {
      throw ScanError.unreadable("Image content and extension disagree")
    }

    let dateFromName = NamingPolicy.timestamp(in: url.lastPathComponent, timeZone: timeZone)
    let created =
      before.st_birthtimespec.tv_sec > 0
      ? Date(timeIntervalSince1970: Double(before.st_birthtimespec.tv_sec)) : nil
    let identity = FileIdentity(
      device: Int64(before.st_dev), inode: before.st_ino, byteCount: before.st_size,
      modifiedSeconds: Int64(before.st_mtimespec.tv_sec),
      modifiedNanoseconds: Int64(before.st_mtimespec.tv_nsec),
      sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    return ImageRecord(
      name: url.lastPathComponent, identity: identity,
      capturedAt: dateFromName ?? created ?? modified,
      timestampSource: dateFromName != nil
        ? .filename : (created != nil ? .creationTime : .modificationTime))
  }

  private func readSnapshot(_ descriptor: Int32, expectedSize: Int) throws -> Data {
    var data = Data()
    var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = chunk.withUnsafeMutableBytes { buffer in
        Darwin.read(descriptor, buffer.baseAddress, buffer.count)
      }
      if count < 0 && errno == EINTR { continue }
      guard count >= 0 else { throw ScanError.unreadable("Cannot read image bytes") }
      if count == 0 { break }
      guard data.count + count <= expectedSize else {
        throw ScanError.unreadable("Image grew while scanning; retry later")
      }
      data.append(contentsOf: chunk.prefix(count))
    }
    guard data.count == expectedSize else {
      throw ScanError.unreadable("Image changed size while scanning; retry later")
    }
    return data
  }

  private func sameSnapshot(_ lhs: stat, _ rhs: stat) -> Bool {
    lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino && lhs.st_size == rhs.st_size
      && lhs.st_mode == rhs.st_mode
      && lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec
      && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
      && lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec
      && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
  }
}
