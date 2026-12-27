import SwiftUI

private struct Bubble: Identifiable {
  let message: Entry
  var events: [String] = []
  var id: UUID { message.id }
  static func group(_ entries: [Entry]) -> [Bubble] {
    var result: [Bubble] = []
    for entry in entries {
      if entry.role == "event", let last = result.last, last.message.role == "event",
        last.message.run == entry.run
      {
        result[result.count - 1].events.append(entry.text)
      } else {
        result.append(Bubble(message: entry, events: entry.role == "event" ? [entry.text] : []))
      }
    }
    return result
  }
}

struct ChatTranscript<Message: View>: View {
  let chat: Conversation
  let partial: String
  @Binding var follow: Bool
  @Binding var position: ScrollPosition
  let message: (Entry) -> Message

  var body: some View {
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 16) {
          ForEach(Bubble.group(chat.data.entries)) { block in
            if block.events.isEmpty {
              message(block.message)
            } else {
              DisclosureGroup {
                ForEach(block.events.indices, id: \.self) { i in
                  Text(Step.friendly(block.events[i])).frame(maxWidth: .infinity, alignment: .leading).padding(
                    .vertical, 2)
                }
              } label: {
                Label(
                  (block.events.count == 1 ? "1 event" : "\(block.events.count) events") + " · "
                    + Step.friendly(block.events.last ?? ""), systemImage: "list.bullet"
                ).lineLimit(2)
              }
              .font(.footnote).foregroundStyle(.secondary)
            }
          }
          if partial.contains(where: { !$0.isWhitespace }) {
            AgentReply(source: partial).equatable().textSelection(.enabled)
          }
        }.padding(.top, 12).padding(.bottom, 16).chatColumn()
      }.defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .alignment)
        .scrollPosition($position)
        .onScrollGeometryChange(for: TranscriptScroll.self) { geometry in
          TranscriptScroll(geometry)
        } action: { old, new in
          // Targeting the bottom of a short transcript can double the navigation inset.
          if new.overflow <= 0 {
            follow = true
          } else if follow && new.overflow > old.overflow && !new.atBottom {
            position.scrollTo(edge: .bottom)
          } else {
            follow = new.nearBottom
          }
        }
        .onChange(of: chat.pendingRun) { _, entry in
          if let entry { reader.scrollTo(entry, anchor: .bottom) }
        }
        .overlay(alignment: .bottom) {
          if !follow {
            Button("Jump to latest", systemImage: "arrow.down") {
              follow = true
              position.scrollTo(edge: .bottom)
            }
            .buttonStyle(.glass).padding(.bottom, 8)
          }
        }
    }
  }

  private struct TranscriptScroll: Equatable {
    let overflow: CGFloat
    let atBottom: Bool
    let nearBottom: Bool

    init(_ geometry: ScrollGeometry) {
      // The container already excludes the bars. Offset starts at minus the top inset.
      overflow = geometry.containerSize.height > 0 ? geometry.contentSize.height - geometry.containerSize.height : 0
      let remaining = overflow - (geometry.contentOffset.y + geometry.contentInsets.top)
      atBottom = remaining <= 1
      nearBottom = remaining < 80
    }
  }
}
