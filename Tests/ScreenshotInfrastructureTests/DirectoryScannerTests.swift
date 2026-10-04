import CoreGraphics
import Foundation
import ImageIO
import ScreenshotCore
import ScreenshotInfrastructure
import Testing

func withFixtureFolder<T>(_ body: (URL) throws -> T) throws -> T {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: folder) }
  return try body(folder)
}

/// Generate tiny synthetic images; no personal screenshot or external binary is needed.
func makePNG(_ url: URL) throws {
  let context = try #require(
    CGContext(
      data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  )
  context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
  let image = try #require(context.makeImage())
  let destination = try #require(
    CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
  CGImageDestinationAddImage(destination, image, nil)
  #expect(CGImageDestinationFinalize(destination))
}

private func zone() throws -> TimeZone { try #require(TimeZone(identifier: "UTC")) }

@Test func scanIsReadOnlyAndRetainsDuplicateImages() throws {
  try withFixtureFolder { folder in
    let first = folder.appendingPathComponent("Screenshot 2026-10-04 at 12.30.00.png")
    let second = folder.appendingPathComponent("copy.png")
    try makePNG(first)
    try FileManager.default.copyItem(at: first, to: second)
    let original = try Data(contentsOf: first)
    let scanner = DirectoryScanner(minimumAge: 0)
    let scan = try scanner.scan(directory: folder, timeZone: zone(), now: .distantFuture)
    #expect(scan.images.count == 2)
    #expect(Set(scan.images.map(\.identity.sha256)).count == 1)
    #expect(scan.images[0].timestampSource == .filename)
    #expect(scan.images[1].timestampSource == .creationTime)
    #expect(scan.images[0].identity.sha256.count == 64)
    let plan = try RenamePlanner.plan(scan)
    #expect(plan.proposals.count == 2)
    #expect(try Data(contentsOf: first) == original)
    #expect(try Data(contentsOf: second) == original)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
  }
}

@Test func scanSkipsSymlinksDirectoriesHiddenAndCorruptFiles() throws {
  try withFixtureFolder { folder in
    let image = folder.appendingPathComponent("image.png")
    try makePNG(image)
    try FileManager.default.createSymbolicLink(
      at: folder.appendingPathComponent("link.png"), withDestinationURL: image)
    try FileManager.default.createDirectory(
      at: folder.appendingPathComponent("directory.png"), withIntermediateDirectories: false)
    try Data("not an image".utf8).write(to: folder.appendingPathComponent("broken.png"))
    try makePNG(folder.appendingPathComponent(".hidden.png"))
    try makePNG(folder.appendingPathComponent("wrong-extension.jpg"))
    let scan = try DirectoryScanner(minimumAge: 0).scan(
      directory: folder, timeZone: zone(), now: .distantFuture)
    #expect(scan.images.map(\.name) == ["image.png"])
    #expect(scan.skipped.count == 5)
    #expect(scan.occupiedNames.count == 6)
  }
}

@Test func scanDefersRecentAndOversizedImages() throws {
  try withFixtureFolder { folder in
    try makePNG(folder.appendingPathComponent("image.png"))
    let recent = try DirectoryScanner().scan(directory: folder, timeZone: zone(), now: .distantPast)
    #expect(recent.images.isEmpty)
    #expect(recent.skipped[0].reason.contains("Recently modified"))
    let oversized = try DirectoryScanner(minimumAge: 0, maximumBytes: 1).scan(
      directory: folder, timeZone: zone(), now: .distantFuture)
    #expect(oversized.images.isEmpty)
    #expect(oversized.skipped[0].reason.contains("limit"))
  }
}

@Test func scanResolvesSelectedDirectoryLinksButSkipsImageLinks() throws {
  try withFixtureFolder { folder in
    let target = folder.appendingPathComponent("OneDrive Documents")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
    let image = target.appendingPathComponent("image.png")
    try makePNG(image)
    let original = try Data(contentsOf: image)
    try FileManager.default.createSymbolicLink(
      at: target.appendingPathComponent("image-link.png"), withDestinationURL: image)
    let link = folder.appendingPathComponent("Documents")
    try FileManager.default.createSymbolicLink(
      atPath: link.path, withDestinationPath: "OneDrive Documents")
    let chain = folder.appendingPathComponent("linked-documents")
    try FileManager.default.createSymbolicLink(at: chain, withDestinationURL: link)
    for selected in [link, chain] {
      let scan = try DirectoryScanner(minimumAge: 0).scan(directory: selected, timeZone: zone())
      #expect(scan.directory == target.resolvingSymlinksInPath().path)
      #expect(scan.images.map(\.name) == ["image.png"])
      #expect(scan.skipped.map(\.name) == ["image-link.png"])
      #expect(try RenamePlanner.plan(scan).directory == scan.directory)
    }
    #expect(try Data(contentsOf: image) == original)
  }
}

@Test func missingBrokenAndNonDirectoryRootsFail() throws {
  try withFixtureFolder { folder in
    let scanner = DirectoryScanner()
    let zone = try zone()
    let missing = folder.appendingPathComponent("missing")
    let broken = folder.appendingPathComponent("broken")
    try FileManager.default.createSymbolicLink(at: broken, withDestinationURL: missing)
    let file = folder.appendingPathComponent("file.png")
    try makePNG(file)
    let fileLink = folder.appendingPathComponent("file-link")
    try FileManager.default.createSymbolicLink(at: fileLink, withDestinationURL: file)
    for selected in [missing, broken, file, fileLink] {
      #expect(throws: ScanError.self) { try scanner.scan(directory: selected, timeZone: zone) }
    }
  }
}
