import Foundation
import libxml2

nonisolated extension String {
  // NSAttributedString(html:) can synchronously wait for WebKit to fetch an image
  // on every history load. Parse the original bytes locally so libxml2 can use the
  // document's charset and preserve whitespace in preformatted text.
  init?(plainTextFromHTML data: Data) {
    let encoding = HTMLText.encodingHint(data)
    let data = encoding == nil ? HTMLText.prepareFragment(data) : data
    guard !data.isEmpty, let count = Int32(exactly: data.count) else { return nil }

    let options = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
    let document = data.withUnsafeBytes { bytes in
      htmlReadMemory(bytes.bindMemory(to: CChar.self).baseAddress, count, nil, encoding, Int32(options))
    }
    guard let document else { return nil }
    defer { xmlFreeDoc(document) }

    guard let root = xmlDocGetRootElement(document) else { return nil }
    var preview = HTMLText()
    preview.append(root)
    // A newline that ends preformatted text adds no visible line.
    var text = preview.text
    while text.last?.isNewline == true { text.removeLast() }
    self = text
  }
}

private nonisolated struct HTMLText {
  private static let skippedElements: Set<String> = [
    "head", "noscript", "script", "style", "template", "title"
  ]

  private static let blockElements: Set<String> = [
    "address", "article", "aside", "blockquote", "dd", "div", "dl", "dt", "figcaption", "figure",
    "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "nav",
    "ol", "p", "pre", "section", "table", "tr", "ul"
  ]

  private(set) var text = ""
  // Defer separators until more text arrives. This avoids rescanning long runs
  // of empty table cells and keeps generated whitespace out of the last line.
  private var separator = ""
  private var pendingBullet = false
  // Browsers drop a newline that immediately follows <pre>.
  private var skipNewline = false

  static func prepareFragment(_ data: Data) -> Data {
    guard data.contains(0x3C), let html = String(data: data, encoding: .utf8) else { return data }
    // libxml2 consumes a "<" that cannot open a tag, as in "1 < 2" or "x <- y",
    // as a malformed tag and drops the text after it.
    let escaped = html.replacingOccurrences(of: #"<(?![A-Za-z/!?])"#, with: "&lt;", options: .regularExpression)
    // Without an explicit body, libxml2 wraps leading text in a paragraph
    // even when the next block is hidden and should leave no line break.
    if html.first(where: { !$0.isWhitespace }) != "<" {
      return Data("<body>\(escaped)</body>".utf8)
    }
    return escaped == html ? data : Data(escaped.utf8)
  }

  // BOMs take precedence over meta tags. Also recognize UTF-16 markup
  // without a BOM by its opening angle bracket.
  static func encodingHint(_ data: Data) -> String? {
    if data.starts(with: [0xEF, 0xBB, 0xBF]) { return "UTF-8" }
    if data.starts(with: [0xFF, 0xFE, 0, 0]) || data.starts(with: [0, 0, 0xFE, 0xFF]) { return "UTF-32" }
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return "UTF-16" }
    if data.starts(with: [0x3C, 0]) { return "UTF-16LE" }
    if data.starts(with: [0, 0x3C]) { return "UTF-16BE" }
    return nil
  }

  mutating func append(_ node: xmlNodePtr, preformatted: Bool = false) {
    if node.pointee.type == XML_TEXT_NODE, let content = node.pointee.content {
      appendText(String(cString: content), preformatted: preformatted)
      return
    }
    guard node.pointee.type == XML_ELEMENT_NODE, let tag = node.pointee.name else { return }
    let name = String(cString: tag)
    guard !Self.skippedElements.contains(name), xmlHasProp(node, "hidden") == nil else { return }

    let style = Self.inlineStyle(node)
    guard style["display"] != "none", style["visibility"] != "hidden", style["visibility"] != "collapse" else {
      return
    }
    if name == "br" {
      if !separator.hasSuffix("\n") { separator = "" }
      separator += "\n"
      return
    }

    let block = Self.blockElements.contains(name)
    if block && !separator.hasSuffix("\t") { breakLine() }
    if name == "li" { pendingBullet = true }

    let start = text.utf8.count
    let preserve = preformatted || name == "pre" || style["white-space"] == "pre" || style["white-space"] == "pre-wrap"
    var child = node.pointee.children
    skipNewline = name == "pre"
    while let current = child {
      append(current, preformatted: preserve)
      skipNewline = false
      child = current.pointee.next
    }

    if name == "li" { pendingBullet = false }
    if name == "td" || name == "th" {
      // A paragraph inside the cell may have queued its own line break.
      if text.utf8.count > start { separator = "" }
      separator += "\t"
    } else if block && (text.utf8.count > start || name == "tr") {
      breakLine()
    }
  }

  private mutating func breakLine() {
    if !text.isEmpty && !text.hasSuffix("\n") && !separator.hasSuffix("\n") {
      separator = "\n"
    }
  }

  private mutating func flushSeparator() {
    text += separator
    separator = ""
    if pendingBullet {
      text += "• "
      pendingBullet = false
    }
  }

  private mutating func appendText(_ value: String, preformatted: Bool) {
    if preformatted {
      flushSeparator()
      text += skipNewline && value.hasPrefix("\n") ? String(value.dropFirst()) : value
      return
    }

    for scalar in value.unicodeScalars {
      if scalar.properties.isWhitespace {
        if !text.isEmpty && separator.isEmpty && !text.hasSuffix("\n") { separator = " " }
      } else {
        if !separator.isEmpty || pendingBullet { flushSeparator() }
        text.unicodeScalars.append(scalar)
      }
    }
  }

  // Only explicit inline styles are available without a CSS renderer.
  private static func inlineStyle(_ node: xmlNodePtr) -> [String: String] {
    guard let style = xmlHasProp(node, "style")?.pointee.children?.pointee.content else { return [:] }
    var properties: [String: String] = [:]
    for declaration in String(cString: style).lowercased().split(separator: ";") {
      let parts = declaration.split(separator: ":", maxSplits: 1)
      guard parts.count == 2 else { continue }
      let name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
      properties[name] = parts[1].prefix { $0 != "!" }.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return properties
  }
}
