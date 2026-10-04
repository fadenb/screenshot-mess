import Foundation

public enum NamingPolicy {
  /// Conservative equivalence also protects case-insensitive macOS volumes.
  public static func collisionKey(_ name: String) -> String {
    name.precomposedStringWithCanonicalMapping.folding(
      options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
  }

  public static func filename(
    capturedAt: Date, timeZone: TimeZone, title: String? = nil, fileExtension: String,
    sequence: Int = 1, markRenamed: Bool = false
  ) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
    let suffix = sequence > 1 ? "_\(String(format: "%03d", sequence))" : ""
    let marker = markRenamed ? "_SM-renamed" : ""
    return
      "\(formatter.string(from: capturedAt))_\(safeTitle(title))\(suffix)\(marker).\(fileExtension)"
  }

  /// Only letters/numbers survive; path syntax and control characters become separators.
  /// Limit by UTF-8 bytes so multi-byte titles remain comfortably below NAME_MAX.
  public static func safeTitle(_ title: String?) -> String {
    let raw = (title ?? "").precomposedStringWithCanonicalMapping.lowercased()
    var result = ""
    var separatorPending = false
    for character in raw {
      if character.isLetter || character.isNumber {
        let next = (separatorPending && !result.isEmpty ? "-" : "") + String(character)
        guard result.utf8.count + next.utf8.count <= 120 else { break }
        result += next
        separatorPending = false
      } else {
        separatorPending = true
      }
    }
    return result.isEmpty ? "screenshot" : result
  }

  /// Recognizes 24-hour macOS names and this tool's ISO-style timestamp prefix.
  /// Filename timestamps are wall-clock values interpreted in the selected zone.
  public static func timestamp(in name: String, timeZone: TimeZone) -> Date? {
    let stem = (name as NSString).deletingPathExtension
    let pattern =
      #"^(?:Screenshot |Screen Shot )?(\d{4})-(\d{2})-(\d{2})[ _](?:at )?(\d{2})[.:_-](\d{2})[.:_-](\d{2})(?:_.*| \(\d+\))?$"#
    guard let expression = try? NSRegularExpression(pattern: pattern),
      let match = expression.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem))
    else { return nil }
    let parts = (1...6).compactMap { index -> Int? in
      guard let range = Range(match.range(at: index), in: stem) else { return nil }
      return Int(stem[range])
    }
    guard parts.count == 6 else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let components = DateComponents(
      year: parts[0], month: parts[1], day: parts[2], hour: parts[3],
      minute: parts[4], second: parts[5])
    guard let date = calendar.date(from: components) else { return nil }
    let roundTrip = calendar.dateComponents(
      [.year, .month, .day, .hour, .minute, .second], from: date)
    return roundTrip == components ? date : nil
  }
}
