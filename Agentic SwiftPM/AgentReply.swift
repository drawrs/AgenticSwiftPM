import Markdown
import SwiftUI
import UIKit

/// Parse only the displayed response. The provider history keeps the original Markdown.
struct AgentReply: View, Equatable {
  let source: String

  var body: some View {
    ReplyBlocks(parent: Markdown.Document(parsing: source))
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .lineSpacing(2)
  }
}

private struct ReplyBlocks: View {
  @Environment(\.colorScheme) private var scheme
  let parent: any Markup
  var depth = 0

  var body: some View {
    VStack(alignment: .leading, spacing: depth == 0 ? 12 : 4) {
      ForEach(Array(parent.children.enumerated()), id: \.offset) { _, block in
        ReplyBlock(node: block, depth: depth)
      }
    }
    .tint(scheme == .dark ? Color(red: 0.68, green: 0.73, blue: 1) : .accentColor)
  }
}

private struct ReplyBlock: View {
  let node: any Markup
  let depth: Int

  @ViewBuilder var body: some View {
    switch node {
    case let heading as Heading:
      SwiftUI.Text(inline(heading))
        .font(heading.level == 1 ? .title2 : heading.level == 2 ? .title3 : .headline)
        .fontWeight(.semibold)
        .accessibilityAddTraits(.isHeader)
        .padding(.top, 4)
    case let list as OrderedList:
      items(start: Int(list.startIndex))
    case is UnorderedList:
      items(start: nil)
    case is BlockQuote:
      ReplyBlocks(parent: node, depth: depth + 1)
        .foregroundStyle(Color(uiColor: .label).opacity(0.75))
        .padding(.leading, 12)
        .overlay(alignment: .leading) {
          Capsule().fill(Color(uiColor: .opaqueSeparator)).frame(width: 3)
        }
    case let code as CodeBlock:
      ReplyCode(code: code.code, language: code.language)
    case let table as Markdown.Table:
      ScrollView(.horizontal) {
        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 8) {
          row(table.head).bold()
          Divider().gridCellUnsizedAxes(.horizontal)
          ForEach(Array(table.body.rows.enumerated()), id: \.offset) { _, bodyRow in
            row(bodyRow)
          }
        }.padding(12)
      }.background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
    case is ThematicBreak:
      Divider()
    case let html as HTMLBlock:
      SwiftUI.Text(verbatim: html.rawHTML)
    default:
      SwiftUI.Text(inline(node))
    }
  }

  func row(_ row: any Markup) -> some View {
    GridRow {
      ForEach(Array(row.children.enumerated()), id: \.offset) { _, cell in
        SwiftUI.Text(inline(cell)).frame(maxWidth: 190, alignment: .leading)
      }
    }
  }

  func items(start: Int?) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(node.children.enumerated()), id: \.offset) { offset, item in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          if let check = (item as? ListItem)?.checkbox {
            SwiftUI.Image(systemName: check == .checked ? "checkmark.square.fill" : "square")
              .foregroundStyle(Color(uiColor: .label).opacity(0.75))
          } else {
            SwiftUI.Text(start.map { "\($0 + offset)." } ?? (depth == 0 ? "•" : "◦"))
              .foregroundStyle(Color(uiColor: .label).opacity(0.75)).monospacedDigit().fixedSize()
          }
          ReplyBlocks(parent: item, depth: depth + 1)
        }
      }
    }
  }

  // Carry emphasis through nested markup such as bold inline filenames.
  func inline(_ node: any Markup, intent: InlinePresentationIntent = []) -> AttributedString {
    var style = intent
    var result = AttributedString()
    switch node {
    case let text as Markdown.Text: result = AttributedString(text.string)
    case let code as InlineCode:
      result = AttributedString(code.code)
      style.insert(.code)
      result.font = Font.system(.subheadline, design: .monospaced)
      result.foregroundColor = Color.primary
      result.backgroundColor = Color(uiColor: .tertiarySystemFill)
    case is Strong: style.insert(.stronglyEmphasized)
    case is Emphasis: style.insert(.emphasized)
    case is Strikethrough: style.insert(.strikethrough)
    case is SoftBreak: return AttributedString(" ")
    case is LineBreak: return AttributedString("\n")
    case let html as InlineHTML: return AttributedString(html.rawHTML)
    default: break
    }
    if !style.isEmpty { result.inlinePresentationIntent = style }
    for child in node.children { result += inline(child, intent: style) }
    if let link = node as? Markdown.Link, let destination = link.destination,
      let url = URL(string: destination), let scheme = url.scheme?.lowercased(),
      ["https", "http"].contains(scheme), url.host != nil
    {
      result.foregroundColor = nil
      result.link = url
    }
    return result
  }
}

private struct ReplyCode: View {
  @Environment(\.colorScheme) private var scheme
  let code: String
  let language: String?
  @State private var copied = false
  private var highlighted: AttributedString {
    let text = code.hasSuffix("\n") ? String(code.dropLast()) : code
    var result = AttributedString(text)
    guard language?.lowercased() == "swift", text.utf8.count < 60000 else { return result }
    for match in SwiftHighlight.pattern.matches(
      in: text, range: NSRange(text.startIndex..., in: text))
    {
      guard let range = Range(match.range, in: text), let span = Range(range, in: result) else {
        continue
      }
      let first = text[range.lowerBound]
      result[span].foregroundColor = Color(uiColor: SwiftHighlight.color(for: first, scheme: scheme))
    }
    return result
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        SwiftUI.Text(language ?? "Code").foregroundStyle(Color(uiColor: .label).opacity(0.75))
        Spacer()
        Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
          UIPasteboard.general.string = code
          copied = true
        }.task(id: copied) {
          guard copied else { return }
          try? await Task.sleep(for: .seconds(2))
          copied = false
        }
      }.font(.caption)
      ScrollView(.horizontal) {
        SwiftUI.Text(highlighted)
          .font(.footnote.monospaced()).foregroundStyle(.primary).fixedSize()
      }
    }.padding(12).background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
  }
}

private var replyPreview: some View {
  ScrollView {
    AgentReply(
      source: """
        ### What changed
        - **`GameModel.swift`** — game logic.
          - Local multiplayer and **vs CPU** modes.
          - Win and draw detection.
        - **`Theme.swift`** — colors and gradients.

        ### Check in Swift Playgrounds
        1. Start a new round.
        2. Check the score.

        > See the [Swift guide](https://swift.org) for `Int`.

        | Player | Score |
        | --- | --- |
        | CPU | `0` |

        ```swift
        // Show the current score
        let score: Int = 0
        print("Score", score)
        ```
        """
    )
    .font(.subheadline).padding()
  }.frame(width: 300).background(Color(uiColor: .systemBackground))
}

#Preview("Light reply") { replyPreview.preferredColorScheme(.light) }
#Preview("Dark reply") { replyPreview.preferredColorScheme(.dark) }
