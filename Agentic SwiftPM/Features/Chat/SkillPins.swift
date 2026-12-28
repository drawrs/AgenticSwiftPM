import SwiftUI

struct SkillPins: View {
  let space: Workspace
  let chat: Conversation

  static func binding(_ item: InstalledSkill, space: Workspace, chat: Conversation) -> Binding<Bool>
  {
    Binding {
      chat.data.skillPins?.contains(item.id) == true
    } set: { on in
      var ids = chat.data.skillPins ?? []
      ids.removeAll { $0 == item.id }
      if on { ids.append(item.id) }
      chat.data.skillPins = ids
      space.persist()
    }
  }

  var body: some View {
    let pins = space.skills.items.filter { chat.data.skillPins?.contains($0.id) == true }
    if !pins.isEmpty {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack {
          ForEach(pins) { item in
            Button(item.name, systemImage: "pin.fill") {
              Self.binding(item, space: space, chat: chat).wrappedValue = false
            }.buttonStyle(.bordered).font(.caption).accessibilityLabel("Unpin " + item.name)
          }
        }
      }
    }
  }
}
