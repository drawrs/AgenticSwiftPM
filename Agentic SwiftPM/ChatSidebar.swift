import SwiftUI

struct ChatSidebar: View {
  let space: Workspace
  let selected: UUID
  let choose: (Workspace, Conversation) -> Void
  let newChat: () -> Void
  let libraryAction: () -> Void
  @Environment(Library.self) var library
  @State private var filter = ""
  @State private var archive = false
  @State private var rename: Conversation?
  @State private var title = ""
  @State private var deleting: Conversation?
  @State private var container: Workspace?
  var body: some View {
    VStack(spacing: 12) {
      Button(action: newChat) {
        Label("New chat", systemImage: "square.and.pencil").frame(
          maxWidth: .infinity, alignment: .leading
        ).padding(6)
      }.buttonStyle(.borderedProminent)
      HStack {
        Image(systemName: "magnifyingglass")
        TextField("Search chats", text: $filter).autocorrectionDisabled()
      }.padding(9).background(.background, in: .rect(cornerRadius: 10))
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 6) {
          ForEach(library.opened, id: \.id) { item in
            Button {
              choose(item, item.chats[0])
            } label: {
              Label(item.title, systemImage: "folder").font(.subheadline.bold()).lineLimit(1)
            }.buttonStyle(.plain).padding(.top, 10)
            ForEach(visible(item)) { chat in
              row(item, chat)
            }
          }
        }
      }
      Divider()
      Button {
        archive.toggle()
      } label: {
        Label(archive ? "Back to chats" : "Archive", systemImage: "archivebox").frame(
          maxWidth: .infinity, alignment: .leading)
      }
      Button(action: libraryAction) {
        Label("Project library", systemImage: "square.grid.2x2").frame(
          maxWidth: .infinity, alignment: .leading)
      }
    }.font(.subheadline).padding(14).background(Color.surface)
      .alert(
        "Rename chat",
        isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }),
        presenting: rename
      ) { chat in
        TextField("Title", text: $title)
        Button("Save") {
          chat.data.title = title
          container?.persist()
        }.disabled(title.isEmpty)
        Button("Cancel", role: .cancel) {}
      }
      .confirmationDialog(
        "Delete chat? Project files and checkpoints will be kept.",
        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
        titleVisibility: .visible, presenting: deleting
      ) { chat in
        Button("Delete chat", role: .destructive) { container?.deleteChat(chat) }
      }
  }
  func visible(_ item: Workspace) -> [Conversation] {
    item.chats.filter { chat in
      chat.data.archived == archive
        && (filter.isEmpty || chat.data.title.localizedCaseInsensitiveContains(filter)
          || chat.data.entries.contains { $0.text.localizedCaseInsensitiveContains(filter) })
    }.sorted { a, b in
      a.data.pinned != b.data.pinned ? a.data.pinned : a.data.updated > b.data.updated
    }
  }
  func row(_ item: Workspace, _ chat: Conversation) -> some View {
    HStack(spacing: 5) {
      Button {
        choose(item, chat)
      } label: {
        HStack(spacing: 6) {
          if item.current?.chat == chat.id {
            if item.paused != nil {
              Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            } else {
              ProgressView().controlSize(.small)
            }
          } else if item.pendingWork(chat) {
            Image(systemName: "clock")
          } else if chat.data.finished {
            Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
          }
          if chat.data.pinned { Image(systemName: "pin.fill").foregroundStyle(Color.ink) }
          Text(chat.data.title).lineLimit(1)
          Spacer(minLength: 0)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain)
      Menu {
        Button("Rename") {
          container = item
          title = chat.data.title
          rename = chat
        }
        Button(chat.data.pinned ? "Unpin" : "Pin") {
          chat.data.pinned.toggle()
          item.persist()
        }
        Button(archive ? "Unarchive" : "Archive") {
          chat.data.archived.toggle()
          item.persist()
        }.disabled(item.pendingWork(chat))
        Button("Delete", role: .destructive) {
          container = item
          deleting = chat
        }.disabled(item.pendingWork(chat))
      } label: {
        Image(systemName: "ellipsis").frame(width: 25, height: 28)
      }
    }.padding(6).background(
      selected == chat.id && space === item ? Color.ink.opacity(0.12) : .clear,
      in: .rect(cornerRadius: 9))
  }
}

struct QueueView: View {
  let space: Workspace
  let select: (UUID) -> Void
  @Environment(\.dismiss) var dismiss
  @State private var discard = false
  var body: some View {
    NavigationStack {
      List {
        if let paused = space.paused {
          Section("Needs attention") {
            Text(paused)
            if !space.conflicts.isEmpty {
              Text("Open Task history and review the interrupted edit before continuing.")
            }
            Button("Resume queue") { space.resumeQueue() }.disabled(
              !space.conflicts.isEmpty || space.running)
            if space.current != nil {
              Button("Skip and continue") { space.skip() }.disabled(
                space.running || !space.conflicts.isEmpty)
            }
            Button("Discard unfinished tasks", role: .destructive) { discard = true }.disabled(
              space.running)
          }
        }
        if let task = space.current {
          Section(space.running ? "Running" : "Interrupted") {
            row(task)
            if space.running { Button("Stop task", role: .destructive) { space.job?.cancel() } }
          }
        }
        Section("Waiting") {
          if space.waiting.isEmpty { Text("No waiting tasks").foregroundStyle(.secondary) }
          ForEach(space.waiting) { row($0) }.onMove { indices, target in
            space.waiting.move(fromOffsets: indices, toOffset: target)
            space.persist()
          }.onDelete { indices in
            space.waiting.remove(atOffsets: indices)
            space.persist()
          }
        }
      }.navigationTitle(space.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          EditButton()
          Button("Done") { dismiss() }
        }
        .confirmationDialog(
          "Keep completed edits and discard remaining work?", isPresented: $discard,
          titleVisibility: .visible
        ) {
          Button("Discard", role: .destructive) { space.skip(discardAll: true) }
        }
    }
  }
  func row(_ task: Request) -> some View {
    Button {
      select(task.chat)
      dismiss()
    } label: {
      VStack(alignment: .leading) {
        Text(task.prompt).lineLimit(3)
        Text("\(task.mode.rawValue) · \(task.provider.name) · \(task.provider.address)").font(
          .caption
        ).foregroundStyle(.secondary)
        if task.started {
          Text("Step \(task.step+1) · \(space.history.filter{$0.run == task.id}.count) edits").font(
            .caption)
        }
      }
    }
  }
}
