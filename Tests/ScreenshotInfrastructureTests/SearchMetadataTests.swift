import Darwin
import Foundation
import ScreenshotCore
import Testing

@testable import ScreenshotInfrastructure

@Test func searchMetadataPreservesBytesIdentityAndExistingComments() throws {
  try withFixtureFolder { root in
    let file = root.appendingPathComponent("image.png")
    try makePNG(file)
    let before = try Data(contentsOf: file)
    let image = try #require(
      DirectoryScanner(minimumAge: 0).scan(directory: root, timeZone: .gmt).images.first)
    let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW)
    defer { close(descriptor) }
    let original = "My existing comment — keep this."
    try SearchMetadata.setAttribute(
      SearchMetadata.commentAttribute,
      data: PropertyListSerialization.data(fromPropertyList: original, format: .binary, options: 0),
      descriptor: descriptor)
    let writer = SearchMetadata()
    let text = RecognizedText(lines: ["Searchable unique OCR", "日本語"])
    let enrichment = Enrichment(
      title: "Project Overview", description: nil, keywords: [], provider: "test")
    #expect(
      try writer.write(image: image, directory: root, text: text, enrichment: enrichment).changed)
    let stored = try SearchMetadata.decode(
      SearchMetadata.readAttribute(SearchMetadata.commentAttribute, descriptor: descriptor))
    let comment = try #require(stored)
    #expect(comment.hasPrefix(original + "\n\n"))
    #expect(comment.contains("Project Overview"))
    #expect(comment.contains("Searchable unique OCR\n日本語"))
    #expect(
      try !writer.write(image: image, directory: root, text: text, enrichment: enrichment).changed)
    _ = try writer.write(
      image: image, directory: root, text: RecognizedText(lines: ["Updated OCR"]),
      enrichment: enrichment)
    let revised = try SearchMetadata.decode(
      SearchMetadata.readAttribute(SearchMetadata.commentAttribute, descriptor: descriptor))
    let updated = try #require(revised)
    #expect(updated.hasPrefix(original + "\n\n"))
    #expect(updated.contains("Updated OCR"))
    #expect(!updated.contains("Searchable unique OCR"))
    #expect(try Data(contentsOf: file) == before)
    #expect(
      try DirectoryScanner(minimumAge: 0).scan(directory: root, timeZone: .gmt).images.first?
        .identity == image.identity)
    let proposal = try #require(
      RenamePlanner.plan(
        DirectoryScanner(minimumAge: 0).scan(directory: root, timeZone: .gmt),
        titles: [image.name: "Title"]
      ).proposals.first)
    let session = try RenameSession(directory: root)
    try session.apply(proposal)
    #expect(try session.recover(undo: true) == 1)
    #expect(
      try SearchMetadata.decode(
        SearchMetadata.readAttribute(SearchMetadata.commentAttribute, descriptor: descriptor))
        == updated)
  }
}

@Test func metadataMergePreservesUserEditsAndBoundsOCR() throws {
  #expect(
    SearchMetadata.merge(current: "User edited old block", previous: "old", generated: "new")
      == "User edited old block\n\nnew")
  #expect(
    SearchMetadata.merge(current: "User\n\nnew", previous: "old", generated: "new") == "User\n\nnew"
  )
  try withFixtureFolder { root in
    try makePNG(root.appendingPathComponent("image.png"))
    let image = try #require(
      DirectoryScanner(minimumAge: 0).scan(directory: root, timeZone: .gmt).images.first)
    let result = try SearchMetadata().write(
      image: image, directory: root,
      text: RecognizedText(lines: [String(repeating: "界", count: 30_000)]), enrichment: nil)
    #expect(result.truncated)
    let descriptor = open(root.appendingPathComponent(image.name).path, O_RDONLY)
    defer { close(descriptor) }
    let attribute = try SearchMetadata.readAttribute(
      SearchMetadata.commentAttribute, descriptor: descriptor)
    let data = try #require(attribute)
    #expect(data.count <= 60 * 1024)
    #expect(try SearchMetadata.decode(data)?.hasSuffix("[OCR truncated]") == true)
  }
}

@Test func metadataRefusesChangedSourceAndInvalidExistingComment() throws {
  try withFixtureFolder { root in
    let file = root.appendingPathComponent("image.png")
    try makePNG(file)
    let image = try #require(
      DirectoryScanner(minimumAge: 0).scan(directory: root, timeZone: .gmt).images.first)
    let descriptor = open(file.path, O_RDONLY)
    defer { close(descriptor) }
    let invalid = Data("not a plist".utf8)
    try SearchMetadata.setAttribute(
      SearchMetadata.commentAttribute, data: invalid, descriptor: descriptor)
    #expect(throws: (any Error).self) {
      try SearchMetadata().write(
        image: image, directory: root, text: RecognizedText(lines: ["OCR"]), enrichment: nil)
    }
    #expect(
      try SearchMetadata.readAttribute(SearchMetadata.commentAttribute, descriptor: descriptor)
        == invalid)
    try Data("changed".utf8).write(to: file)
    #expect(throws: ArchiveError.self) {
      try SearchMetadata().write(
        image: image, directory: root, text: RecognizedText(lines: ["OCR"]), enrichment: nil)
    }
  }
}
