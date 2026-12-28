import Foundation
import libxml2

/// Use the system HTML parser without a browser, scripts or subresource loads.
nonisolated struct WebPage {
  var title = ""
  var links: [(URL, String)] = []
  var paragraphs: [String] = []
  var examples: [String] = []
  var indexable = true

  init?(_ data: Data, at url: URL) {
    let flags =
      HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
    guard
      let doc = data.withUnsafeBytes({
        htmlReadMemory(
          $0.bindMemory(to: CChar.self).baseAddress, Int32(data.count), nil, "UTF-8", Int32(flags))
      })
    else { return nil }
    defer { xmlFreeDoc(doc) }
    guard let context = xmlXPathNewContext(doc) else { return nil }
    defer { xmlXPathFreeContext(context) }
    func value(_ pointer: UnsafeMutablePointer<xmlChar>?) -> String {
      guard let pointer else { return "" }
      defer { xmlFree(pointer) }
      return String(cString: pointer).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func each(_ xpath: String, _ limit: Int, _ visit: (xmlNodePtr) -> Void) {
      guard let result = xmlXPathEvalExpression(xpath, context) else { return }
      defer { xmlXPathFreeObject(result) }
      guard let nodes = result.pointee.nodesetval?.pointee else { return }
      for i in 0..<min(limit, Int(nodes.nodeNr)) {
        if let node = nodes.nodeTab[i] { visit(node) }
      }
    }
    var follow = true
    each("//meta[@name='robots']", 8) { node in
      let rules = value(xmlGetProp(node, "content")).lowercased()
      if rules.contains("noindex") || rules.contains("nosnippet") || rules.contains("none") {
        indexable = false
      }
      if rules.contains("nofollow") || rules.contains("none") { follow = false }
    }
    each("//title | //h1", 2) { node in
      if title.isEmpty { title = String(value(xmlNodeGetContent(node)).prefix(180)) }
    }
    if follow {
      each("//a[@href]", 600) { node in
        guard !value(xmlGetProp(node, "rel")).lowercased().contains("nofollow"),
          let link = URL(string: value(xmlGetProp(node, "href")), relativeTo: url)?.absoluteURL,
          let clean = WebCrawler.clean(link), clean != url
        else { return }
        links.append((clean, String(value(xmlNodeGetContent(node)).prefix(160))))
      }
    }
    each("//p | //h2 | //h3", 200) { node in
      let text = value(xmlNodeGetContent(node))
      if text.count > 30 {
        for offset in stride(from: 0, to: min(text.count, 12000), by: 700) {
          paragraphs.append(String(text.dropFirst(offset).prefix(700)))
        }
      }
    }
    each("//pre", 30) { node in
      let code = value(xmlNodeGetContent(node))
      if !code.isEmpty { examples.append(String(code.prefix(900))) }
    }
  }
}
