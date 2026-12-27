import SwiftUI
import UIKit

enum SwiftHighlight {
  static let pattern = try! NSRegularExpression(
    pattern:
      #"(?s:/\*.*?\*/)|//[^\n]*|"(?:\\.|[^"\\])*"|\b(?:actor|func|var|let|struct|enum|case|class|import|private|public|internal|final|override|extension|protocol|return|some|any|if|else|switch|in|for|guard|while|try|throws|throw|catch|do|async|await|self|true|false|nil|init|static|typealias|where|as|is|mutating|inout|defer)\b|@\w+|\b[A-Z]\w*|\b\d+(?:\.\d+)?\b"#
  )

  static func color(for first: Character, scheme: ColorScheme) -> UIColor {
    let dark = scheme == .dark
    switch first {
    case "/":
      return UIColor(white: dark ? 0.72 : 0.38, alpha: 1)
    case "\"":
      return dark ? .systemOrange : UIColor(red: 0.70, green: 0.17, blue: 0.12, alpha: 1)
    case _ where first.isUppercase:
      return dark ? .systemTeal : UIColor(red: 0.01, green: 0.36, blue: 0.46, alpha: 1)
    case _ where first.isNumber:
      return dark
        ? UIColor(red: 0.47, green: 0.73, blue: 1, alpha: 1)
        : UIColor(red: 0.08, green: 0.32, blue: 0.72, alpha: 1)
    default:
      return dark
        ? UIColor(red: 1, green: 0.53, blue: 0.78, alpha: 1)
        : UIColor(red: 0.53, green: 0.13, blue: 0.66, alpha: 1)
    }
  }
}

struct Editor: UIViewRepresentable {
  let doc: Document
  let space: Workspace
  @Environment(\.colorScheme) var scheme
  @Environment(\.dynamicTypeSize) var typeSize
  func makeCoordinator() -> Delegate { Delegate(doc, space) }
  func makeUIView(context: Context) -> UITextView {
    let v = UITextView()
    v.backgroundColor = .clear
    v.font = Delegate.font
    v.isFindInteractionEnabled = true
    v.accessibilityLabel = "Code in " + doc.path
    v.textContainer.lineFragmentPadding = 0
    v.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
    v.autocapitalizationType = .none
    v.autocorrectionType = .no
    v.smartDashesType = .no
    v.smartQuotesType = .no
    v.smartInsertDeleteType = .no
    v.keyboardType = .asciiCapable
    v.inlinePredictionType = .no
    v.alwaysBounceVertical = true
    v.delegate = context.coordinator
    context.coordinator.addKeys(to: v)
    return v
  }
  func updateUIView(_ v: UITextView, context: Context) {
    let delegate = context.coordinator
    let textChanged = v.text != doc.text && v.markedTextRange == nil
    if textChanged {
      let range = doc.selection
      v.text = doc.text
      v.selectedRange =
        NSMaxRange(range) <= v.textStorage.length ? range : NSRange(location: 0, length: 0)
      v.scrollRangeToVisible(v.selectedRange)
    }
    if textChanged || delegate.scheme != scheme || delegate.typeSize != typeSize {
      delegate.scheme = scheme
      delegate.typeSize = typeSize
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
    if doc.finding {
      DispatchQueue.main.async {
        doc.finding = false
        v.findInteraction?.presentFindNavigator(showingReplace: false)
      }
    }
  }
  final class Delegate: NSObject, UITextViewDelegate {
    let doc: Document
    let space: Workspace
    var scheme: ColorScheme = .light
    var typeSize: DynamicTypeSize?
    static var font: UIFont {
      UIFontMetrics(forTextStyle: .body).scaledFont(
        for: .monospacedSystemFont(ofSize: 15, weight: .regular))
    }
    init(_ doc: Document, _ space: Workspace) {
      self.doc = doc
      self.space = space
    }
    // Symbols that take several taps to reach on the on-screen keyboard.
    func addKeys(to v: UITextView) {
      func key(_ title: String, _ label: String, _ text: String) -> UIBarButtonItem {
        let item = UIBarButtonItem(
          title: title, primaryAction: UIAction(title: title) { [weak v] _ in v?.insertText(text) })
        item.accessibilityLabel = label
        return item
      }
      let keys = [
        key("Tab", "Indent", "    "), key("{", "Open brace", "{"), key("}", "Close brace", "}"),
        key("(", "Open parenthesis", "("), key(")", "Close parenthesis", ")"),
        key("\"", "Quote", "\""), key(".", "Period", "."), key("=", "Equals", "="),
      ]
      if UIDevice.current.userInterfaceIdiom == .pad {
        // The iPad shortcut bar already has Undo and Redo.
        v.inputAssistantItem.trailingBarButtonGroups = [
          UIBarButtonItemGroup(barButtonItems: keys, representativeItem: nil)
        ]
      } else {
        let undo = UIBarButtonItem(
          image: UIImage(systemName: "arrow.uturn.backward"),
          primaryAction: UIAction { [weak v] _ in v?.undoManager?.undo() })
        undo.accessibilityLabel = "Undo"
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        bar.items = [undo] + keys.flatMap { [.flexibleSpace(), $0] }
        bar.sizeToFit()
        v.inputAccessoryView = bar
      }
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
        .font: Self.font,
        .foregroundColor: UIColor.label,
      ]
      storage.beginEditing()
      storage.setAttributes(attrs, range: all)
      if doc.path.hasSuffix(".swift") {
        let body = storage.string as NSString
        for match in SwiftHighlight.pattern.matches(in: storage.string, range: all) {
          let first = body.substring(with: match.range).first!
          let color = SwiftHighlight.color(for: first, scheme: scheme)
          storage.addAttribute(.foregroundColor, value: color, range: match.range)
        }
      }
      storage.endEditing()
      v.typingAttributes = attrs
    }
  }
}
