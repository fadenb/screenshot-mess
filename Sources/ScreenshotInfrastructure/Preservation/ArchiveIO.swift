import CryptoKit
import Darwin
import Foundation
import ScreenshotCore

public enum ArchiveError: Error, LocalizedError {
  case invalidRecord
  case changedSource
  case invalidArchive
  case system(operation: String, code: Int32)

  public var errorDescription: String? {
    switch self {
    case .invalidRecord: "Invalid source record or byte limit exceeded"
    case .changedSource: "Source no longer matches the scanned image; scan again"
    case .invalidArchive: "Archive is incomplete, changed, or corrupt; files were retained"
    case .system(let operation, let code):
      "\(operation) failed (POSIX error \(code)); files were retained"
    }
  }
}

/// Small syscall seams allow short writes, disk failures, and sync failures to be tested.
struct ArchiveIO {
  var write: (Int32, UnsafeRawPointer, Int) -> Int = { Darwin.write($0, $1, $2) }
  var sync: (Int32, Bool) -> Int32 = { descriptor, full in
    full ? fcntl(descriptor, F_FULLFSYNC) : fsync(descriptor)
  }

  static func directory(_ url: URL) throws -> Int32 {
    try checked(open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), "Open directory")
  }

  static func openEntry(_ parent: Int32, _ name: String, directory: Bool = false) throws -> Int32 {
    try checked(
      openat(
        parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (directory ? O_DIRECTORY : 0)
      ),
      "Open archive/source entry")
  }

  static func checked(_ result: Int32, _ operation: String) throws -> Int32 {
    guard result >= 0 else { throw ArchiveError.system(operation: operation, code: errno) }
    return result
  }

  static func info(_ descriptor: Int32) throws -> stat {
    var value = stat()
    _ = try checked(fstat(descriptor, &value), "Read file identity")
    return value
  }

  static func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  static func matches(_ info: stat, _ identity: FileIdentity) -> Bool {
    info.st_mode & S_IFMT == S_IFREG && Int64(info.st_dev) == identity.device
      && info.st_ino == identity.inode && info.st_size == identity.byteCount
      && info.st_mtimespec.tv_sec == identity.modifiedSeconds
      && info.st_mtimespec.tv_nsec == identity.modifiedNanoseconds
  }

  static func unchanged(_ before: stat, _ after: stat) -> Bool {
    before.st_dev == after.st_dev && before.st_ino == after.st_ino
      && before.st_mode == after.st_mode && before.st_size == after.st_size
      && before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec
      && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
      && before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec
      && before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
  }

  static func read(_ descriptor: Int32, limit: Int) throws -> Data {
    let before = try info(descriptor)
    guard before.st_mode & S_IFMT == S_IFREG, before.st_size > 0, before.st_size <= limit else {
      throw ArchiveError.invalidArchive
    }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = buffer.withUnsafeMutableBytes {
        Darwin.read(descriptor, $0.baseAddress, $0.count)
      }
      if count < 0 && errno == EINTR { continue }
      guard count >= 0 else { throw ArchiveError.system(operation: "Read bytes", code: errno) }
      if count == 0 { break }
      guard data.count + count <= before.st_size else { throw ArchiveError.invalidArchive }
      data.append(contentsOf: buffer.prefix(count))
    }
    guard data.count == before.st_size, unchanged(before, try info(descriptor)) else {
      throw ArchiveError.invalidArchive
    }
    return data
  }

  func create(_ data: Data, name: String, parent: Int32) throws -> Int32 {
    let descriptor = try Self.checked(
      openat(parent, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600),
      "Create archive file exclusively")
    do {
      try data.withUnsafeBytes { bytes in
        guard let base = bytes.baseAddress else { throw ArchiveError.invalidArchive }
        var offset = 0
        while offset < bytes.count {
          let count = write(
            descriptor, base.advanced(by: offset), min(bytes.count - offset, 64 * 1024))
          if count < 0 && errno == EINTR { continue }
          guard count > 0 else {
            throw ArchiveError.system(
              operation: "Write archive bytes", code: count == 0 ? EIO : errno)
          }
          offset += count
        }
      }
      return descriptor
    } catch {
      close(descriptor)
      throw error
    }
  }

  func flush(_ descriptor: Int32, full: Bool = false) throws {
    while true {
      let result = sync(descriptor, full)
      if result < 0 && errno == EINTR { continue }
      _ = try Self.checked(result, full ? "Fully sync archive file" : "Sync archive directory")
      return
    }
  }
}
