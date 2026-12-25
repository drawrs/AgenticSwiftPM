import SwiftUI
import UIKit

struct Editor: UIViewRepresentable {
  let doc: Document
  let space: Workspace
  @Environment(\.colorScheme) var scheme
  func makeCoordinator() -> Delegate { Delegate(doc, space) }
  func makeUIView(context: Context) -> UITextView {
    let v = UITextView()
    v.backgroundColor = .clear
    v.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
    v.textContainerInset = UIEdgeInsets(top: 18, left: 14, bottom: 80, right: 14)
    v.autocapitalizationType = .none
    v.autocorrectionType = .no
    v.smartDashesType = .no
    v.smartQuotesType = .no
    v.smartInsertDeleteType = .no
    v.keyboardType = .asciiCapable
    v.inlinePredictionType = .no
    v.alwaysBounceVertical = true
    v.delegate = context.coordinator
    return v
  }
  func updateUIView(_ v: UITextView, context: Context) {
    let delegate = context.coordinator
    if v.text != doc.text && v.markedTextRange == nil {
      let range = doc.selection
      v.text = doc.text
      v.selectedRange =
        NSMaxRange(range) <= v.textStorage.length ? range : NSRange(location: 0, length: 0)
      v.scrollRangeToVisible(v.selectedRange)
      delegate.color(v)
    }
    if delegate.scheme != scheme {
      delegate.scheme = scheme
      delegate.color(v)
    }
    if let line = doc.jump {
      let text = doc.text as NSString
      var offset = 0
      for _ in 1..<max(line, 1) where offset < text.length {
        offset = NSMaxRange(text.lineRange(for: NSRange(location: offset, length: 0)))
      }
      v.selectedRange = text.lineRange(for: NSRange(location: offset, length: 0))
      v.scrollRangeToVisible(v.selectedRange)
      DispatchQueue.main.async { doc.jump = nil }
    }
  }
  final class Delegate: NSObject, UITextViewDelegate {
    let doc: Document
    let space: Workspace
    var scheme: ColorScheme?
    static let pattern = try! NSRegularExpression(
      pattern:
        #"(?s:/\*.*?\*/)|//[^\n]*|"(?:\\.|[^"\\])*"|\b(?:actor|func|var|let|struct|enum|case|class|import|private|public|internal|final|override|extension|protocol|return|some|any|if|else|switch|in|for|guard|while|try|throws|throw|catch|do|async|await|self|true|false|nil|init|static|typealias|where|as|is|mutating|inout|defer)\b|@\w+|\b[A-Z]\w*|\b\d+(?:\.\d+)?\b"#
    )
    init(_ doc: Document, _ space: Workspace) {
      self.doc = doc
      self.space = space
    }
    func textViewDidChangeSelection(_ v: UITextView) { doc.selection = v.selectedRange }
    func textViewDidChange(_ v: UITextView) {
      guard v.markedTextRange == nil else { return }
      space.edit(doc, v.text)
      color(v)
    }
    func color(_ v: UITextView) {
      let storage = v.textStorage
      let all = NSRange(location: 0, length: storage.length)
      let attrs: [NSAttributedString.Key: Any] = [
        .font: UIFont.monospacedSystemFont(ofSize: 15, weight: .regular),
        .foregroundColor: UIColor.label,
      ]
      storage.beginEditing()
      storage.setAttributes(attrs, range: all)
      if doc.path.hasSuffix(".swift") {
        let body = storage.string as NSString
        for match in Self.pattern.matches(in: storage.string, range: all) {
          let first = body.substring(with: match.range).first!
          let color: UIColor =
            first == "/"
            ? .secondaryLabel
            : first == "\""
              ? (scheme == .dark
                ? .systemOrange : UIColor(red: 0.74, green: 0.18, blue: 0.13, alpha: 1))
              : first.isUppercase
                ? (scheme == .dark
                  ? .systemTeal : UIColor(red: 0.01, green: 0.38, blue: 0.48, alpha: 1))
                : first.isNumber
                  ? .systemBlue
                  : (scheme == .dark
                    ? .systemPink : UIColor(red: 0.53, green: 0.13, blue: 0.66, alpha: 1))
          storage.addAttribute(.foregroundColor, value: color, range: match.range)
        }
      }
      storage.endEditing()
      v.typingAttributes = attrs
    }
  }
}
