import CoreGraphics
import CoreText
import Foundation
import ImageIO
import ScreenshotInfrastructure
import Testing

private func makeTextImage(_ url: URL, type: String = "public.png", blank: Bool = false) throws {
  let context = try #require(
    CGContext(
      data: nil, width: 1200, height: 320, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  )
  context.setFillColor(CGColor(gray: 1, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: 1200, height: 320))
  if !blank {
    let font = CTFontCreateWithName("Helvetica" as CFString, 48, nil)
    let attributes: [NSAttributedString.Key: Any] = [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
    ]
    for (index, text) in ["LOCAL SCREENSHOT", "Project notes 2026-10-04"].enumerated() {
      context.textPosition = CGPoint(x: 40, y: 210 - index * 90)
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(string: text, attributes: attributes))
      CTLineDraw(line, context)
    }
  }
  let destination = try #require(
    CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
  CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
  #expect(CGImageDestinationFinalize(destination))
}

@Test(arguments: ["png", "jpeg"])
func appleOCRRecognizesGeneratedTextWithoutChangingImage(ext: String) throws {
  try withFixtureFolder { root in
    let file = root.appendingPathComponent("text.\(ext)")
    try makeTextImage(file, type: ext == "png" ? "public.png" : "public.jpeg")
    let before = try Data(contentsOf: file)
    let result = try AppleOCR().recognize(file: file, languages: ["en-US"])
    #expect(result.transcript.contains("LOCAL SCREENSHOT"))
    #expect(result.transcript.contains("2026-10-04"))
    #expect(result.lines.allSatisfy { (0...1).contains($0.confidence) })
    #expect(result.recognizedText.transcript == result.transcript)
    #expect(try Data(contentsOf: file) == before)
  }
}

@Test func appleOCRSupportsAutomaticLanguageAndBlankImages() throws {
  try withFixtureFolder { root in
    let file = root.appendingPathComponent("text.png")
    try makeTextImage(file)
    #expect(try AppleOCR().recognize(file: file).transcript.contains("LOCAL SCREENSHOT"))
    let blank = root.appendingPathComponent("blank.png")
    try makeTextImage(blank, blank: true)
    let result = try AppleOCR().recognize(file: blank)
    #expect(result.lines.isEmpty)
    #expect(result.transcript.isEmpty)
  }
}

@Test func appleOCRValidatesOptionsAndInput() throws {
  try withFixtureFolder { root in
    let file = root.appendingPathComponent("text.png")
    try makeTextImage(file)
    let ocr = AppleOCR()
    for confidence: Float in [-1, 2, .nan, .infinity] {
      #expect(throws: OCRError.self) {
        try ocr.recognize(file: file, minimumConfidence: confidence)
      }
    }
    #expect(throws: OCRError.self) {
      try ocr.recognize(file: file, languages: ["invalid-language"])
    }
    #expect(throws: OCRError.self) { try AppleOCR(maximumBytes: 1).recognize(file: file) }
    #expect(throws: OCRError.self) { try ocr.recognize(file: root) }
    #expect(throws: OCRError.self) {
      try ocr.recognize(file: root.appendingPathComponent("missing.png"))
    }
    let link = root.appendingPathComponent("link.png")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    #expect(throws: OCRError.self) { try ocr.recognize(file: link) }
    try Data("not an image".utf8).write(to: file)
    #expect(throws: OCRError.self) { try ocr.recognize(file: file) }
  }
}
