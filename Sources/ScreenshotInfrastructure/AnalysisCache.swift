import Darwin
import Foundation
import SQLite3

public enum CacheError: Error, LocalizedError {
  case unavailable
  case database(operation: String, code: Int32)
  public var errorDescription: String? {
    switch self {
    case .unavailable: "Analysis cache unavailable; continuing without cached results."
    case .database(let operation, let code): "Analysis cache \(operation) failed (SQLite \(code))."
    }
  }
}

/// Small, disposable cache. Lock covers each complete SQLite operation across OCR/model threads.
public final class AnalysisCache: @unchecked Sendable {
  private let database: OpaquePointer
  private let lock = NSLock()

  public static var defaultDirectory: URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("screenshot-mess", isDirectory: true)
  }

  public init(directory: URL) throws {
    let directory = directory.resolvingSymlinksInPath().standardizedFileURL
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    // Foundation normalizes /private/tmp back to /tmp, which NOFOLLOW rejects.
    // Keep libc's canonical spelling as a String through sqlite3_open_v2.
    guard let resolved = realpath(directory.path, nil) else { throw CacheError.unavailable }
    let databasePath = String(cString: resolved) + "/analysis.sqlite3"
    free(resolved)
    let root = try ArchiveIO.directory(directory)
    defer { close(root) }
    let file = openat(
      root, "analysis.sqlite3", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    if file >= 0 {
      close(file)
    } else if errno != EEXIST {
      throw ArchiveError.system(operation: "Create analysis cache", code: errno)
    }
    // Do not open/close an existing SQLite file ourselves: that can release process-wide locks.
    var info = stat()
    guard fstatat(root, "analysis.sqlite3", &info, AT_SYMLINK_NOFOLLOW) == 0,
      info.st_mode & S_IFMT == S_IFREG
    else {
      throw CacheError.unavailable
    }
    var connection: OpaquePointer?
    let status = sqlite3_open_v2(
      databasePath, &connection,
      SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW, nil
    )
    guard status == SQLITE_OK, let connection else {
      let detail = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "no connection"
      if let connection { sqlite3_close(connection) }
      throw CacheError.database(operation: "open (\(detail))", code: status)
    }
    database = connection
    do {
      sqlite3_busy_timeout(database, 1000)
      // The default is local ~/Library/Caches, never the potentially cloud-synced image folder.
      try execute("PRAGMA journal_mode=WAL")
      try execute("PRAGMA synchronous=NORMAL")
      var statement: OpaquePointer?
      guard sqlite3_prepare_v2(database, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK
      else {
        throw CacheError.unavailable
      }
      let versionStatus = sqlite3_step(statement)
      let version = sqlite3_column_int(statement, 0)
      sqlite3_finalize(statement)
      guard versionStatus == SQLITE_ROW, [0, 1].contains(version)
      else { throw CacheError.unavailable }
      try execute("CREATE TABLE IF NOT EXISTS entries (key TEXT PRIMARY KEY, value BLOB NOT NULL)")
      try execute("PRAGMA user_version=1")
    } catch {
      sqlite3_close(database)
      throw error
    }
  }

  deinit { sqlite3_close(database) }

  /// JSON-encoded components avoid ambiguous keys; SHA keeps OCR and configuration out of keys.
  static func key(_ components: [String]) throws -> String {
    ArchiveIO.hash(try JSONEncoder().encode(components))
  }

  func value<T: Decodable>(_ type: T.Type, key: String) throws -> T? {
    try lock.withLock {
      let statement = try prepare("SELECT value FROM entries WHERE key=?", key: key)
      defer { sqlite3_finalize(statement) }
      let result = sqlite3_step(statement)
      if result == SQLITE_DONE { return nil }
      guard result == SQLITE_ROW else { throw CacheError.unavailable }
      let count = Int(sqlite3_column_bytes(statement, 0))
      guard count > 0, count <= 4 * 1024 * 1024,
        let bytes = sqlite3_column_blob(statement, 0)
      else { throw CacheError.unavailable }
      // Invalid cached JSON is a miss, not a reason to stop processing an image.
      return try? JSONDecoder().decode(type, from: Data(bytes: bytes, count: count))
    }
  }

  func store(_ value: some Encodable, key: String) throws {
    let data = try JSONEncoder().encode(value)
    guard data.count <= 4 * 1024 * 1024 else { throw CacheError.unavailable }
    try lock.withLock {
      let statement = try prepare(
        "INSERT OR REPLACE INTO entries (key,value) VALUES (?,?)", key: key)
      defer { sqlite3_finalize(statement) }
      let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      let bound = data.withUnsafeBytes {
        sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transient)
      }
      guard bound == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else {
        throw CacheError.unavailable
      }
    }
  }

  private func prepare(_ sql: String, key: String) throws -> OpaquePointer {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
      let statement
    else { throw CacheError.unavailable }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    guard sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK else {
      sqlite3_finalize(statement)
      throw CacheError.unavailable
    }
    return statement
  }

  private func execute(_ sql: String) throws {
    guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
      throw CacheError.database(operation: sql, code: sqlite3_errcode(database))
    }
  }
}
