import SwiftUI

struct Studio: View {
  let space: Workspace
  let provider: Provider
  @Binding var settings: Bool
  let close: () -> Void
  @State private var files = true
  @State private var chat = true
  @State private var narrowPanel = 0
  @State private var query = ""
  @State private var hits = [Hit]()
  @State private var prompt = ""
  @State private var resolving: Document?
  @State private var undoPrompt = false
  @State private var restorePath: String?
  @State private var closing = false
  var body: some View {
    GeometryReader { g in
      let narrow = g.size.width < 690
      let medium = !narrow && g.size.width < 1000
      VStack(spacing: 0) {
        HStack(spacing: 16) {
          Button {
            if narrow || medium { narrowPanel = narrowPanel == 1 ? 0 : 1 } else { files.toggle() }
          } label: {
            Image(systemName: "sidebar.left")
          }.accessibilityLabel("Files")
          Menu {
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await space.refresh() } }
            Button("Close Project", systemImage: "xmark") {
              closing = true
              perform {
                defer { closing = false }
                for doc in space.tabs { try await space.save(doc) }
                close()
              }
            }.disabled(space.running)
          } label: {
            HStack {
              Image(systemName: "shippingbox.fill").foregroundStyle(Color.ink)
              Text(space.title).font(.headline)
              Image(systemName: "chevron.down").font(.caption2)
            }
          }
          Spacer()
          Button {
            undoPrompt = true
          } label: {
            Image(systemName: "arrow.uturn.backward.circle")
          }.disabled(space.history.isEmpty || space.running).accessibilityLabel(
            "Undo last agent task")
          Button {
            settings = true
          } label: {
            Image(systemName: "gearshape")
          }.disabled(space.running).accessibilityLabel("Settings")
          Button {
            if narrow {
              narrowPanel = narrowPanel == 2 ? 0 : 2
            } else {
              if medium && narrowPanel == 1 {
                narrowPanel = 0
                chat = true
              } else {
                chat.toggle()
              }
            }
          } label: {
            Label("Agent", systemImage: "sparkles").font(.subheadline.bold()).lineLimit(1).padding(
              .horizontal, 12
            ).padding(.vertical, 8).background(Color.ink.opacity(0.12), in: .capsule)
              .foregroundStyle(Color.ink)
          }
        }.buttonStyle(.plain).padding(.horizontal, 18).frame(height: 58).lineLimit(1)
        Divider()
        HStack(spacing: 0) {
          if narrow {
            if narrowPanel == 1 { browser } else if narrowPanel == 2 { agent } else { editor }
          } else {
            if medium ? (narrowPanel == 1) : files {
              browser.frame(width: min(255, g.size.width * 0.27))
              Divider()
            }
            editor
            if chat && !(medium && narrowPanel == 1) {
              Divider()
              agent.frame(width: max(285, min(390, g.size.width * 0.31)))
            }
          }
        }
      }
    }
    .disabled(closing)
    .alert(
      "Workspace",
      isPresented: Binding(get: { space.error != nil }, set: { _ in space.error = nil })
    ) {
      Button("OK") {}
    } message: {
      Text(space.error ?? "")
    }
    .confirmationDialog(
      "Undo the last agent task? Later edits will be preserved.", isPresented: $undoPrompt,
      titleVisibility: .visible
    ) {
      Button("Undo Changes") {
        chat = true
        narrowPanel = 2
        Task { await space.undo() }
      }
    }
    .confirmationDialog(
      "Discard later edits to " + (restorePath ?? "file") + " and restore the checkpoint?",
      isPresented: Binding(get: { restorePath != nil }, set: { _ in restorePath = nil }),
      titleVisibility: .visible, presenting: restorePath
    ) { path in
      Button("Restore Checkpoint", role: .destructive) { Task { await space.restore(path) } }
    }
    .confirmationDialog(
      "Resolve \(resolving?.path ?? "file")",
      isPresented: Binding(get: { resolving != nil }, set: { _ in resolving = nil }),
      titleVisibility: .visible, presenting: resolving
    ) { doc in
      Button("Reload and Discard Draft", role: .destructive) {
        perform {
          guard let value = try await space.disk.read(doc.path) else {
            throw Issue("File was deleted.")
          }
          space.update(doc, value)
        }
      }
      Button("Overwrite Disk with Draft", role: .destructive) {
        perform { try await space.save(doc, force: true) }
      }
    }
  }
  func perform(_ action: @escaping () async throws -> Void) {
    Task { do { try await action() } catch { space.error = error.localizedDescription } }
  }
  var browser: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Project").font(.title3.bold()).padding(.horizontal, 8)
      HStack {
        Image(systemName: "magnifyingglass")
        TextField("Search project", text: $query).textInputAutocapitalization(.never)
          .autocorrectionDisabled()
        if !query.isEmpty {
          Button {
            query = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
          }
        }
      }.foregroundStyle(.secondary).padding(9).background(.background, in: .rect(cornerRadius: 11))
        .font(.subheadline)
      ScrollView {
        LazyVStack(spacing: 3) {
          if query.isEmpty {
            ForEach(space.files, id: \.self) { path in row(path, nil) }
          } else {
            ForEach(hits) { hit in row(hit.path, hit) }
            if hits.isEmpty { Text("No results").foregroundStyle(.secondary).padding() }
          }
        }
      }
    }.padding(.horizontal, 12).padding(.top, 18).frame(
      maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading
    ).background(Color.surface)
      .task(id: query) {
        let term = query
        hits = []
        guard !term.isEmpty else { return }
        do {
          try await Task.sleep(for: .milliseconds(250))
          let result = try await space.disk.search(term)
          if !Task.isCancelled { hits = result }
        } catch is CancellationError {} catch { space.error = error.localizedDescription }
      }
  }
  func row(_ path: String, _ hit: Hit?) -> some View {
    Button {
      Task {
        await space.open(path, line: hit?.line)
        narrowPanel = 0
      }
    } label: {
      HStack(alignment: .top) {
        Image(systemName: path.hasSuffix(".swift") ? "swift" : "doc").foregroundStyle(
          path.hasSuffix(".swift") ? Color.orange : Color.secondary)
        VStack(alignment: .leading, spacing: 4) {
          Text(path).lineLimit(2).truncationMode(.middle)
          if let hit {
            Text("\(hit.line)  \(hit.text)").font(.caption.monospaced()).lineLimit(2)
              .foregroundStyle(.secondary)
          }
        }
        Spacer(minLength: 0)
      }.font(.subheadline).padding(9).background(
        space.selected?.path == path ? Color.ink.opacity(0.13) : Color.clear,
        in: .rect(cornerRadius: 10))
    }.buttonStyle(.plain)
  }
  var editor: some View {
    VStack(spacing: 0) {
      if let doc = space.selected {
        ScrollViewReader { reader in
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
              ForEach(space.tabs) { tab in
                HStack(spacing: 10) {
                  Button {
                    space.selected = tab
                  } label: {
                    Text((tab.path as NSString).lastPathComponent + (tab.dirty ? " •" : "")).font(
                      .subheadline)
                  }
                  Button {
                    perform { try await space.close(tab) }
                  } label: {
                    Image(systemName: "xmark").font(.caption).padding(4)
                  }
                }.padding(.horizontal, 14).frame(height: 43).background(
                  tab === doc ? Color.ink.opacity(0.07) : .clear
                )
                .overlay(alignment: .bottom) {
                  if tab === doc { Rectangle().fill(Color.ink).frame(height: 2) }
                }.id(tab.id)
              }
            }.buttonStyle(.plain)
          }.onChange(of: doc.id) { _, id in reader.scrollTo(id) }
        }
        Divider()
        if doc.conflict {
          Button("File changed elsewhere • Resolve") { resolving = doc }.padding(8)
        }
        Editor(doc: doc, space: space).id(doc.id).disabled(
          space.undoing || space.committing.contains(doc.path))
        Divider()
        HStack {
          Text(doc.path).lineLimit(1).truncationMode(.middle)
          Spacer()
          Button(doc.conflict ? "Conflict" : doc.dirty ? "Save" : "Saved") {
            if doc.conflict { resolving = doc } else { perform { try await space.save(doc) } }
          }.keyboardShortcut("s")
        }.font(.caption.monospaced()).foregroundStyle(.secondary).padding(10)
      } else {
        ContentUnavailableView("Select a file", systemImage: "doc.text")
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }
  var agent: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text("Agent").font(.title3.bold())
          Text(provider.name).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer()
        Button {
          space.clearRetry()
          space.log = []
        } label: {
          Image(systemName: "square.and.pencil")
        }.disabled(space.running).accessibilityLabel("New conversation")
      }
      Divider()
      if !space.conflicts.isEmpty {
        Text("Undo incomplete").font(.headline)
        ForEach(space.conflicts.sorted(), id: \.self) { path in
          HStack {
            Button(path) {
              Task {
                await space.open(path)
                narrowPanel = 0
              }
            }
            Spacer()
            Menu("Resolve") {
              Button("Keep Current Version") { Task { await space.keep(path) } }
              Button("Restore Checkpoint", role: .destructive) { restorePath = path }
            }.disabled(space.running)
          }.font(.caption)
        }
      }
      ScrollViewReader { reader in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 14) {
            if space.log.isEmpty {
              Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(Color.ink).padding(
                .top, 22)
              Text("What are we building?").font(.headline)
              Text("The agent can read and edit this project directly. You can undo its changes.")
                .foregroundStyle(.secondary)
              ForEach(
                ["Explain this project", "Review the code for bugs", "Add a settings screen"],
                id: \.self
              ) { sample in
                Button(sample) { prompt = sample }.buttonStyle(.bordered)
              }
            }
            ForEach(space.log) { entry in
              if entry.role == "event" {
                Label(entry.text, systemImage: "terminal").font(.caption.monospaced())
                  .foregroundStyle(.secondary)
              } else if entry.role == "user" {
                Text(entry.text).padding(12).background(
                  Color.ink.opacity(0.1), in: .rect(cornerRadius: 16)
                ).frame(maxWidth: .infinity, alignment: .trailing)
              } else {
                AgentReply(source: entry.text).equatable()
              }
            }
            if space.running {
              ProgressView(space.undoing ? "Restoring…" : space.activity).controlSize(.small)
            }
            Color.clear.frame(height: 1).id("end")
          }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).textSelection(
            .enabled)
        }.onChange(of: space.log.count) { _, _ in reader.scrollTo("end", anchor: .bottom) }
      }
      if space.canRetry(provider) {
        Button("Retry request", systemImage: "arrow.clockwise") { space.retry(provider) }
          .buttonStyle(.bordered)
      }
      if !space.history.isEmpty {
        Button("Undo last task", systemImage: "arrow.uturn.backward") { undoPrompt = true }.font(
          .footnote
        ).disabled(space.running)
      }
      HStack(alignment: .bottom) {
        TextField("Ask the agent…", text: $prompt, axis: .vertical).lineLimit(2...6)
        if let job = space.job {
          Button {
            job.cancel()
          } label: {
            Image(systemName: "stop.circle.fill").font(.title)
          }
        } else {
          Button {
            if !provider.custom && provider.key().isEmpty {
              settings = true
              return
            }
            space.send(prompt, provider: provider)
            prompt = ""
          } label: {
            Image(systemName: "arrow.up.circle.fill").font(.title)
          }.disabled(
            prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || space.running)
        }
      }.padding(12).background(.background, in: .rect(cornerRadius: 18))
    }.padding(16).background(Color.surface)
  }
}
