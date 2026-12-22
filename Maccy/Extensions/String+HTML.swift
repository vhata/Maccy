import Foundation

nonisolated extension String {
  // Elements whose contents are not visible text.
  private static let htmlSkippedElements: Set<String> = [
    "head", "noscript", "script", "style", "template", "title"
  ]

  // Elements that start a new line when rendered.
  private static let htmlBlockElements: Set<String> = [
    "address", "article", "aside", "blockquote", "dd", "div", "dl", "dt", "figcaption", "figure",
    "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "nav",
    "ol", "p", "pre", "section", "table", "tr", "ul"
  ]

  // Extracts the visible text from HTML without using NSAttributedString's HTML importer.
  //
  // NSAttributedString(html:) runs WebKit out of process and must be called on the main thread.
  // It also loads subresources, so HTML with a remote <img src="https://..."> (which Chromium-based
  // apps put on the pasteboard when copying an image) blocks the main thread on a synchronous XPC
  // reply with no timeout. When the WebKit helper stalls, Maccy hangs.
  //
  // This uses libxml2's HTML parser instead, which runs in process and never touches the network.
  init?(plainTextFromHTML data: Data) {
    guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
          !html.isEmpty,
          let root = String.htmlRoot(html) ?? String.htmlRoot("<body>\(html)</body>") else {
      return nil
    }

    var text = ""
    String.appendPlainText(of: root, to: &text)

    self = text
      .replacingOccurrences(of: "[ \\t]*\\n[ \\t]*", with: "\n", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  // XMLDocument rejects fragments without any markup (e.g. "foo" or "a &amp; b"),
  // so callers retry those wrapped in a <body>.
  private static func htmlRoot(_ html: String) -> XMLElement? {
    (try? XMLDocument(xmlString: html, options: [.documentTidyHTML]))?.rootElement()
  }

  private static func appendPlainText(of node: XMLNode, to text: inout String) {
    guard node.kind == .element else {
      if node.kind == .text {
        text += (node.stringValue ?? "")
          .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
      } else {
        node.children?.forEach { appendPlainText(of: $0, to: &text) }
      }
      return
    }

    let name = node.name?.lowercased() ?? ""
    if htmlSkippedElements.contains(name) {
      return
    }

    if name == "br" {
      text += "\n"
      return
    }

    if name == "li" {
      text += "• "
    }

    node.children?.forEach { appendPlainText(of: $0, to: &text) }

    if name == "td" || name == "th" {
      text += "\t"
    } else if htmlBlockElements.contains(name) && !text.hasSuffix("\n") {
      text += "\n"
    }
  }
}
