import SwiftUI

struct PlanQuestionCard: View {
  @Binding var pending: PendingPlanQuestions
  let items: [PlanQuestion]
  let composerFocused: Bool
  let submit: () -> Void
  @FocusState private var editing: Bool
  @Environment(\.verticalSizeClass) private var height

  private var question: PlanQuestion { items[pending.step] }
  private var last: Bool { pending.step == items.count - 1 }
  private var ready: Bool {
    last ? pending.message(for: items) != nil : pending.answer(for: question) != nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label("Question \(pending.step + 1) of \(items.count)", systemImage: "questionmark.bubble")
          .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        Spacer()
        if pending.collapsed {
          Button("Answer") { pending.collapsed = false }.buttonStyle(.bordered).controlSize(.large)
        } else {
          Button {
            editing = false
            pending.collapsed = true
          } label: {
            Label("Collapse questions", systemImage: "chevron.down").labelStyle(.iconOnly)
              .frame(width: 44, height: 44).contentShape(Rectangle())
          }
        }
      }
      if !pending.collapsed {
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: question.prompt).font(.headline).fixedSize(horizontal: false, vertical: true)
              .accessibilityAddTraits(.isHeader).padding(.bottom, 4)
            controls
            if let example = question.example, example.contains("{answer}"),
              let answer = pending.answer(for: question) {
              Label {
                Text(verbatim: example.replacingOccurrences(of:"{answer}", with:answer))
              } icon: { Image(systemName:"eye") }
              .font(.callout).padding(12).background(.quaternary, in:.rect(cornerRadius:12))
            }
            customField
          }
        }
        .id(question.id)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: height == .compact ? 142 : 270)
        .fixedSize(horizontal: false, vertical: true)
        HStack {
          if pending.step > 0 {
            Button("Back") {
              editing = false
              pending.step -= 1
            }.buttonStyle(.bordered).controlSize(.large)
          }
          Spacer()
          if editing || composerFocused {
            nextButton
          } else {
            nextButton.keyboardShortcut(.defaultAction)
          }
        }
      }
    }
    .padding(.horizontal).padding(.vertical, 8)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
    .overlay(RoundedRectangle(cornerRadius: 20).stroke(.primary.opacity(0.12)))
  }

  private var nextButton: some View {
    Button(last ? "Submit" : "Next", action: advance)
      .buttonStyle(.borderedProminent).controlSize(.large).disabled(!ready)
  }

  private func advance() {
    guard ready else { return }
    editing = false
    if last { submit() } else { pending.step += 1 }
  }

  @ViewBuilder private var controls: some View {
    let item = question
    if let range = item.bounds {
      let value = Binding<Int>(get: {
        if case .number(let n) = pending.answers[item.id] { return n }
        return range.lowerBound
      }, set: { pending.answers[item.id] = .number($0) })
      Stepper("\(value.wrappedValue)", value:value, in:range)
        .accessibilityLabel(item.prompt).accessibilityValue(String(value.wrappedValue))
        .onAppear { if pending.answers[item.id] == nil { value.wrappedValue = range.lowerBound } }
      if case .custom = pending.answers[item.id] {
        Button("Use \(value.wrappedValue)") { pending.answers[item.id] = .number(value.wrappedValue) }
      }
    } else if item.control == "toggle", item.options.count == 2 {
      let toggle = Binding<Bool>(get:{
        pending.answers[item.id] == .choice(item.options[1].id)
      }, set:{ pending.answers[item.id] = .choice(item.options[$0 ? 1 : 0].id) })
      Toggle(item.options[1].label, isOn:toggle)
        .padding(.trailing, 4) // The scroll view clips the switch's edge.
        .onAppear { if pending.answers[item.id] == nil { toggle.wrappedValue = false } }
    } else {
      ForEach(item.options) { option in choice(option) }
    }
  }

  private func choice(_ option: PlanQuestion.Option) -> some View {
    let selected: Bool
    if case .choice(let id) = pending.answers[question.id] { selected = id == option.id }
    else if case .multiple(let ids) = pending.answers[question.id] { selected = ids.contains(option.id) }
    else { selected = false }
    return Button {
      editing = false
      if question.control == "multi" {
        var ids = [String]()
        if case .multiple(let old) = pending.answers[question.id] { ids = old }
        if selected { ids.removeAll { $0 == option.id } } else { ids.append(option.id) }
        pending.answers[question.id] = .multiple(ids)
      } else { pending.answers[question.id] = .choice(option.id) }
    } label: {
      HStack(spacing: 12) {
        if question.control == "multi" {
          Image(systemName:selected ? "checkmark.square.fill" : "square").foregroundStyle(.tint)
        } else { radio(selected) }
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: option.label).fixedSize(horizontal: false, vertical: true)
          if question.recommended == option.id {
            Text("Recommended").font(.caption.weight(.medium)).foregroundStyle(.tint)
          }
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 44)
      .background(Color.accentColor.opacity(selected ? 0.11 : 0), in: RoundedRectangle(cornerRadius: 12))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func radio(_ selected: Bool) -> some View {
    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
      .foregroundStyle(selected ? Color.accentColor : Color.secondary).accessibilityHidden(true)
  }

  private var customField: some View {
    let id = question.id
    let selected: Bool
    if case .custom = pending.answers[id] { selected = true } else { selected = false }
    return HStack(spacing: 12) {
      radio(selected)
      TextField("Type your own answer", text: Binding(
        get: {
          if case .custom(let text) = pending.answers[id] { return text }
          return ""
        },
        set: { pending.answers[id] = .custom($0) }
      ))
      .focused($editing)
      .submitLabel(last ? .send : .next)
      .onSubmit(advance)
      .onChange(of: editing) {
        if editing && !selected { pending.answers[id] = .custom("") }
      }
    }
    .padding(.horizontal, 12).frame(minHeight: 44)
    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
  }
}
