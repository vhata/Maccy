import AppKit
import Testing
import Defaults
@testable import Maccy

private final class BundleToken {}

private func textImage(_ text: String) -> NSImage {
  let string = NSAttributedString(string: text, attributes: [
    .font: NSFont.boldSystemFont(ofSize: 48),
    .foregroundColor: NSColor.black
  ])
  let size = NSSize(width: string.size().width + 40, height: string.size().height + 40)
  return NSImage(size: size, flipped: false) { rect in
    NSColor.white.setFill()
    rect.fill()
    string.draw(at: NSPoint(x: 20, y: 20))
    return true
  }
}

private let stringTitleCases: [(input: String, title: String)] = [
  ("foo", "foo"),
  ("   foo bar   ", "···foo bar···"),
  ("\nfoo\nbar\n", "⏎foo⏎bar⏎"),
  ("\tfoo\tbar\t", "⇥foo⇥bar⇥")
]

private let objectReplacementTitleCases: [(input: String, title: String)] = [
  ("\u{FFFC}foo\u{FFFC}bar\u{FFFC}", "foobar"),
  ("\u{FFFC}\u{FFFC}", "")
]

struct HTMLPreviewTests {
  @Test("Preview preserves meaningful whitespace", arguments: [
    ("<pre>  if ok:\n\t<code>go()</code>\n    return 1</pre>", "  if ok:\n\tgo()\n    return 1"),
    ("<span style='white-space: pre-wrap'>a\n  b</span>", "a\n  b"),
    ("<span>one</span><div>two<div>three</div></div>four", "one\ntwo\nthree\nfour"),
    ("<ul><li><p>first</p></li><li>second</li></ul>", "• first\n• second"),
    ("<ul><li><span hidden>secret</span></li></ul>after", "after"),
    ("<table><tr><td><p>one</p></td><td><p></p></td><td><p>two</p></td></tr></table>", "one\t\ttwo"),
    (" one  <b> two</b> <br><br> three ", "one two\n\nthree"),
    ("1 < 2 &amp; 3", "1 < 2 & 3"),
    ("<p>if 0 < count &amp;&amp; count > 2</p>", "if 0 < count && count > 2"),
    ("x <- y, a <= b, <3 and <b>bold</b>", "x <- y, a <= b, <3 and bold"),
    ("<pre>\n  code\n</pre>", "  code"),
    ("<pre>\n\nkeep\n</pre><p>after</p>", "\nkeep\nafter")
  ])
  func whitespace(html: String, expected: String) {
    #expect(String(plainTextFromHTML: Data(html.utf8)) == expected)
  }

  @Test("Preview excludes hidden subtrees", arguments: [
    "<span hidden>secret</span>",
    "<div style='color:red; DISPLAY: none !important'><b>secret</b></div>",
    "<span style='visibility:hidden'>secret</span>",
    "<template>secret</template>"
  ])
  func hiddenContent(_ hidden: String) {
    let html = "first\(hidden)last"
    #expect(String(plainTextFromHTML: Data(html.utf8)) == "firstlast")
  }

  @Test("Preview respects byte order marks and declared character sets")
  func encodings() throws {
    let text = "<p>你好 👋 café</p>"
    for encoding in [String.Encoding.utf16, .utf16BigEndian, .utf16LittleEndian, .utf32] {
      let data = try #require(text.data(using: encoding))
      #expect(String(plainTextFromHTML: data) == "你好 👋 café")
    }
    let legacy = try #require("<meta charset=windows-1252><p>€10</p>".data(using: .windowsCP1252))
    #expect(String(plainTextFromHTML: legacy) == "€10")
    let utf8 = Data([0xEF, 0xBB, 0xBF]) + Data("<meta charset=windows-1252>日本語".utf8)
    #expect(String(plainTextFromHTML: utf8) == "日本語")
  }

  @Test("Sparse table cells do not stall preview generation")
  func sparseTable() {
    let count = 16_000
    let cells = String(repeating: "<td>&nbsp;</td>", count: count)
    let html = Data("<table><tr><td>A</td>\(cells)<td>B</td></tr></table>".utf8)
    let start = ContinuousClock.now
    let preview = String(plainTextFromHTML: html)
    // The former whitespace regex took over seven seconds on this row.
    #expect(start.duration(to: .now) < .seconds(2))
    #expect(preview == "A" + String(repeating: "\t", count: count + 1) + "B")
  }
}

extension SharedStateTests {
  @MainActor
  struct HistoryItemTests {
    @Test("Sorted pins place letters before symbols")
    func sortedPinsPlacesLettersBeforeSymbols() {
      #expect(
        HistoryItem.sortedPins(["/", "c", "[", "b", "-", "\\", "y"]) ==
        ["b", "c", "y", "-", "/", "[", "\\"]
      )
    }

    @Test("Title for string", arguments: stringTitleCases)
    func titleForString(input: String, title: String) {
      #expect(historyItem(input).title == title)
    }

    // U+FFFC arrives from rich text with inline attachments and hangs CoreText
    // on macOS 26. See https://github.com/p0deje/Maccy/issues/1520.
    @Test("Title without object replacement characters", arguments: objectReplacementTitleCases)
    func titleWithObjectReplacementCharacters(input: String, title: String) {
      #expect(historyItem(input).title == title)
    }

    @Test("Title for RTF")
    func titleWithRTF() {
      let rtf = NSAttributedString(string: "foo").rtf(
        from: NSRange(0...2),
        documentAttributes: [:]
      )
      #expect(historyItem(rtf, .rtf).title == "foo")
    }

    @Test("Title for HTML")
    func titleWithHTML() {
      let html = "<a href='#'>foo</a>".data(using: .utf8)
      #expect(historyItem(html, .html).title == "foo")
    }

    @Test("Title for HTML without markup", arguments: [("foo", "foo"), ("a &amp; b", "a & b")])
    func titleWithHTMLWithoutMarkup(input: String, title: String) {
      #expect(historyItem(input.data(using: .utf8), .html).title == title)
    }

    @Test("Title for HTML with entities, blocks and scripts")
    func titleWithHTMLEntitiesAndBlocks() {
      let html = "<p>caf&eacute; &amp; 10–12</p><ul><li>one</li><li>two</li></ul><script>x()</script>"
        .data(using: .utf8)
      #expect(historyItem(html, .html).previewableText == "café & 10–12\n• one\n• two")
    }

    // Chromium-based apps put this on the pasteboard when copying an image.
    // NSAttributedString(html:) would block the main thread fetching it.
    @Test("HTML with only a remote image has an empty title")
    func titleWithHTMLRemoteImageOnly() {
      let html = "<meta charset='utf-8'><img src=\"https://192.0.2.1/image.svg\"/>".data(using: .utf8)
      let item = historyItem(html, .html)
      #expect(item.title == "")
      #expect(item.previewableText == "")
    }

    @Test("Image has an empty title")
    func image() throws {
      let image = try #require(NSImage(named: "NSBluetoothTemplate"))
      #expect(historyItem(image).title == "")
    }

    @Test("Image title becomes the recognized text")
    func imageTitleBecomesRecognizedText() async throws {
      let item = historyItem(textImage("Hello Maccy"))
      let deadline = ContinuousClock.now + .seconds(10)
      while item.title.isEmpty && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(100))
      }
      #expect(item.title == "Hello Maccy")
    }

    @Test("Title for file", arguments: ["/tmp/foo.bar", "/tmp/产品培训/产品培训.txt"])
    func file(path: String) {
      let url = URL(fileURLWithPath: path)
      #expect(historyItem(url).title == "file://\(path)")
    }

    @Test("Text from Universal Clipboard")
    func textFromUniversalClipboard() {
      let url = URL(fileURLWithPath: "/tmp/foo.bar")
      let fileURLContent = HistoryItemContent(
        type: NSPasteboard.PasteboardType.fileURL.rawValue,
        value: url.dataRepresentation
      )
      let textContent = HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: url.lastPathComponent.data(using: .utf8)
      )
      let universalClipboardContent = HistoryItemContent(
        type: NSPasteboard.PasteboardType.universalClipboard.rawValue,
        value: "".data(using: .utf8)
      )
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = [fileURLContent, textContent, universalClipboardContent]
      item.title = item.generateTitle()
      #expect(item.title == "foo.bar")
    }

    @Test("Image from Universal Clipboard")
    func imageFromUniversalClipboard() throws {
      let url = try #require(Bundle(for: BundleToken.self).url(forResource: "guy", withExtension: "jpeg"))
      let fileURLContent = HistoryItemContent(
        type: NSPasteboard.PasteboardType.fileURL.rawValue,
        value: url.dataRepresentation
      )
      let universalClipboardContent = HistoryItemContent(
        type: NSPasteboard.PasteboardType.universalClipboard.rawValue,
        value: "".data(using: .utf8)
      )
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = [fileURLContent, universalClipboardContent]
      let image = try #require(item.image)
      let expected = try #require(NSImage(data: try Data(contentsOf: url)))
      #expect(image.tiffRepresentation == expected.tiffRepresentation)
    }

    @Test("File from Universal Clipboard")
    func fileFromUniversalClipboard() {
      let url = URL(fileURLWithPath: "/tmp/foo.bar")
      let fileURLContent = HistoryItemContent(
        type: NSPasteboard.PasteboardType.fileURL.rawValue,
        value: url.dataRepresentation
      )
      let universalClipboardContent = HistoryItemContent(
        type: NSPasteboard.PasteboardType.universalClipboard.rawValue,
        value: "".data(using: .utf8)
      )
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = [fileURLContent, universalClipboardContent]
      item.title = item.generateTitle()
      #expect(item.title == "file:///tmp/foo.bar")
    }

    @Test("Item without data has an empty title")
    func itemWithoutData() {
      #expect(historyItem(nil).title == "")
    }

    @Test("Several items can have an empty pin")
    func severalItemsCanHaveEmptyPin() {
      let item1 = historyItem("foo")
      item1.pin = ""
      let item2 = historyItem("bar")
      item2.pin = ""
      #expect(throws: Never.self) {
        try Storage.shared.context.save()
      }
      #expect(item1.pin == "")
      #expect(item2.pin == "")
    }

    private func historyItem(_ value: String?) -> HistoryItem {
      let contents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: value?.data(using: .utf8)
        )
      ]
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = contents
      item.title = item.generateTitle()

      return item
    }

    private func historyItem(_ data: Data?, _ type: NSPasteboard.PasteboardType) -> HistoryItem {
      let contents = [
        HistoryItemContent(
          type: type.rawValue,
          value: data
        )
      ]
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = contents
      item.title = item.generateTitle()

      return item
    }

    private func historyItem(_ value: NSImage) -> HistoryItem {
      let contents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.tiff.rawValue,
          value: value.tiffRepresentation
        )
      ]
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = contents
      item.title = item.generateTitle()

      return item
    }

    private func historyItem(_ value: URL) -> HistoryItem {
      let contents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.fileURL.rawValue,
          value: value.dataRepresentation
        ),
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: value.lastPathComponent.data(using: .utf8)
        )
      ]
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = contents
      item.title = item.generateTitle()

      return item
    }
  }
}
