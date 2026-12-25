import SwiftUI

private struct DiffText: View {
  let before: String?
  let after: String?
  @State private var lines: [String] = []
  var body: some View {
    LazyVStack(alignment: .leading, spacing: 1) {
      ForEach(lines.indices, id: \.self) { index in
        let line = lines[index]
        let tint: Color = line.hasPrefix("+") ? .green : line.hasPrefix("-") ? .red : .clear
        Text(verbatim: line).font(.caption.monospaced()).textSelection(.enabled)
          .padding(.vertical, 2).frame(maxWidth: .infinity, alignment: .leading).background(
            tint.opacity(0.12))
      }
    }.task(id: [before, after]) {
      let old = before
      let new = after
      let result = await Task.detached { Change.diff(old, new) }.value
      if !Task.isCancelled { lines = result }
    }
  }

}

struct ReviewPane: View {
  let space: Workspace
  @Binding var run: UUID?
  let edit: (String) -> Void
  @State private var snapshot: Recovery?
  @State private var path: String?
  @State private var bodyText = ""
  @State private var failure: String?
  @State private var resolving = false
  @State private var confirm = false
  @State private var files = false
  @State private var refresh = UUID()
  var body: some View {
    VStack(spacing: 10) {
      Picker("Inspect", selection: $files) {
        Text("Changes").tag(false)
        Text("Files").tag(true)
      }.pickerStyle(.segmented)
      if let failure { Text(failure).font(.callout).foregroundStyle(.orange) }
      if files {
        browse
      } else if let run {
        HStack {
          Button("History", systemImage: "chevron.left") { self.run = nil }
          Spacer()
          Button("Refresh", systemImage: "arrow.clockwise") { refresh = UUID() }.labelStyle(
            .iconOnly)
        }
        Text(space.label(run)).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
        if let snapshot, snapshot.id == run {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
              ForEach(snapshot.files.indices, id: \.self) { i in fileRow(snapshot.files[i], i) }
            }
          }.id(run)
          if resolving {
            Button("Confirm choices…") { confirm = true }.buttonStyle(.borderedProminent)
              .disabled(snapshot.files.contains { $0.restore == nil } || space.running)
            Button("Cancel") {
              resolving = false
              refresh = UUID()
            }
          } else {
            Button("Review undo", systemImage: "arrow.uturn.backward") {
              refresh = UUID()
              resolving = true
            }
            .buttonStyle(.bordered).disabled(space.running)
          }
        }
      } else if space.runs.isEmpty {
        ContentUnavailableView("No changes yet", systemImage: "doc.text.magnifyingglass")
      } else {
        List(space.runs, id: \.self) { id in
          Button {
            run = id
          } label: {
            VStack(alignment: .leading, spacing: 5) {
              Text(space.label(id)).fontWeight(.medium)
              let changes = space.history.filter { $0.run == id }
              let count = Set(changes.map(\.path)).count
              Text(
                changes.contains(where: \.pending)
                  ? "Needs attention" : count == 1 ? "1 file" : "\(count) files"
              ).font(.caption).foregroundStyle(.secondary)
            }
          }
        }.listStyle(.plain)
      }
      Spacer(minLength: 0)
    }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
      .onChange(of: run) { _, _ in
        resolving = false
        files = false
      }
      .task(id: [run, refresh, space.history.last?.id]) {
        snapshot = nil
        failure = nil
        guard let run else { return }
        do {
          let result = try await space.preview(run)
          if !Task.isCancelled { snapshot = result }
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
      }
      .confirmationDialog(
        "Apply undo to \(space.title)?", isPresented: $confirm, titleVisibility: .visible,
        presenting: snapshot
      ) { state in
        Button("Apply choices", role: .destructive) {
          Task {
            do {
              try await space.apply(state)
              run = nil
            } catch {
              failure = error.localizedDescription
              resolving = false
            }
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: { state in
        Text(
          state.files.map { file in
            (file.restore == true ? (file.before == nil ? "Delete " : "Restore ") : "Keep ")
              + file.id
          }.joined(separator: "\n"))
      }
  }
  func fileRow(_ file: FileReview, _ index: Int) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Button(file.id, systemImage: "doc.text") { edit(file.id) }.lineLimit(2)
      if resolving && file.conflict {
        Label("Changed since this task", systemImage: "exclamationmark.triangle").foregroundStyle(
          .orange)
        if file.draft != nil { Text("Restoring discards your unsaved draft.").font(.caption) }
        Text("Current → before task").font(.caption.bold())
        DiffText(before: file.draft ?? file.current, after: file.before)
        if file.draft != nil {
          DisclosureGroup("Disk → draft") { DiffText(before: file.current, after: file.draft) }
        }
        Picker(
          "Resolve",
          selection: Binding(get: { file.restore }, set: { snapshot?.files[index].restore = $0 })
        ) {
          Text("Choose").tag(nil as Bool?)
          Text("Keep current").tag(false as Bool?)
          Text(file.before == nil ? "Delete" : "Restore").tag(true as Bool?)
        }.pickerStyle(.segmented)
      } else {
        DiffText(before: file.before, after: file.after)
        if resolving {
          Text(file.before == nil ? "Delete created file" : "Restore previous version").font(
            .caption.bold())
        }
      }
      Divider()
    }
  }
  @ViewBuilder var browse: some View {
    if let path {
      Button("Files", systemImage: "chevron.left") { self.path = nil }
      Text(path).font(.headline)
      ScrollView([.horizontal, .vertical]) {
        Text(verbatim: bodyText).font(.caption.monospaced()).textSelection(.enabled)
      }
      .task(id: path) {
        bodyText = ""
        do { bodyText = try await space.disk.read(path) ?? "Missing file" } catch {
          failure = error.localizedDescription
        }
      }
      Button("Open in Editor") { edit(path) }
    } else {
      List(space.files, id: \.self) { file in Button(file) { path = file } }.listStyle(.plain)
    }
  }
}
