import SwiftUI

struct NewProjectView: View {
  let created: (URL) -> Void
  @State private var name = ""
  @State private var kind = Starter.counter
  @State private var problem: String?
  @FocusState private var naming: Bool
  @Environment(\.dismiss) var dismiss
  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Project name", text: $name).focused($naming).submitLabel(.done)
        } footer: {
          if let problem {
            Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
          }
        }
        Section("Start with") {
          Picker("Start with", selection: $kind) {
            ForEach(Starter.allCases) { item in
              Label {
                Text(item.rawValue)
                Text(item.summary).font(.subheadline).foregroundStyle(.secondary)
              } icon: {
                Image(systemName: item.symbol)
              }.tag(item)
            }
          }.pickerStyle(.inline).labelsHidden()
        }
      }
      .onChange(of: name) { _, _ in problem = nil }
      .navigationTitle("New Project").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Create") {
            do {
              let url = try kind.create(name: name)
              dismiss()
              created(url)
            } catch { problem = error.localizedDescription }
          }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
      }
      .onAppear { naming = true }
    }
  }
}
