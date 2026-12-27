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
            ForEach(question.options) { option in
              choice(option)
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

  private func choice(_ option: PlanQuestion.Option) -> some View {
    let selected: Bool
    if case .choice(let id) = pending.answers[question.id] { selected = id == option.id }
    else { selected = false }
    return Button {
      editing = false
      pending.answers[question.id] = .choice(option.id)
    } label: {
      HStack(spacing: 12) {
        radio(selected)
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
