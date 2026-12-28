import SwiftUI

struct ChatSidebar: View {
  let space: Workspace
  let selected: UUID
  let choose: (Workspace, Conversation) -> Void
  let newChat: () -> Void
  @Environment(Library.self) var library
  @State private var filter = ""
  @State private var archive = false
  @State private var rename: Conversation?
  @State private var title = ""
  @State private var deleting: Conversation?
  @State private var container: Workspace?
  var body: some View {
    List(
      selection: Binding<UUID?>(
        get: { selected },
        set: { id in
          for item in library.opened {
            if let chat = item.chats.first(where: { $0.id == id }) { choose(item, chat) }
          }
        })
    ) {
      ForEach(library.opened, id: \.id) { item in
        Section(library.opened.count > 1 ? item.title : archive ? "Archived" : "Chats") {
          ForEach(visible(item)) { chat in row(item, chat).tag(chat.id) }
        }
      }
    }
    .listStyle(.sidebar)
    .overlay {
      if library.opened.allSatisfy({ visible($0).isEmpty }) {
        if filter.isEmpty {
          ContentUnavailableView(
            archive ? "No archived chats" : "No chats", systemImage: "bubble.left")
        } else {
          ContentUnavailableView.search(text: filter)
        }
      }
    }
    .searchable(text: $filter, placement: .sidebar, prompt: "Search chats")
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button("New Chat", systemImage: "square.and.pencil", action: newChat)
      }
      ToolbarItem(placement: .bottomBar) {
        Toggle("Archived Chats", systemImage: "archivebox", isOn: $archive)
      }
    }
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
        "Delete this chat? Your project and its change history will be kept.",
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
    HStack(spacing: 8) {
      Text(chat.data.title).lineLimit(1)
      Spacer(minLength: 0)
      if chat.data.pinned {
        Image(systemName: "pin.fill").foregroundStyle(.secondary).accessibilityLabel("Pinned")
      }
      if item.current?.chat == chat.id {
        if item.paused != nil {
          Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            .accessibilityLabel("Needs attention")
        } else {
          ProgressView().controlSize(.small).accessibilityLabel("Working")
        }
      } else if item.pendingWork(chat) {
        Image(systemName: "clock").foregroundStyle(.secondary).accessibilityLabel("Waiting")
      }
    }
    .swipeActions(edge: .leading) { pin(item, chat) }
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      delete(item, chat)
      store(item, chat)
    }
    .contextMenu {
      Button("Rename", systemImage: "pencil") {
        container = item
        title = chat.data.title
        rename = chat
      }
      pin(item, chat)
      store(item, chat)
      delete(item, chat)
    }
  }
  func pin(_ item: Workspace, _ chat: Conversation) -> some View {
    Button(
      chat.data.pinned ? "Unpin" : "Pin", systemImage: chat.data.pinned ? "pin.slash" : "pin"
    ) {
      chat.data.pinned.toggle()
      item.persist()
    }.tint(.orange)
  }
  func store(_ item: Workspace, _ chat: Conversation) -> some View {
    Button(chat.data.archived ? "Unarchive" : "Archive", systemImage: "archivebox") {
      chat.data.archived.toggle()
      item.persist()
    }.disabled(item.pendingWork(chat))
  }
  func delete(_ item: Workspace, _ chat: Conversation) -> some View {
    Button("Delete", systemImage: "trash", role: .destructive) {
      container = item
      deleting = chat
    }.tint(.red).disabled(item.pendingWork(chat))
  }
}

struct QueueView: View {
  let space: Workspace
  let provider: Provider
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
              Text("Open History and check the unfinished edit before continuing.")
            }
            if let task = space.current, task.limitReached {
              retryOptions(task)
            }
            if let task = space.current, task.appliesTo != nil || task.canOfferCloud,
              let source = space.log.first(where: { $0.run == task.id && $0.role == "user" })
            {
              Button(task.appliesTo != nil ? "Review Error Again" : "Stay On-Device and Edit") {
                guard space.current?.id == task.id else { return }
                let copy = space.branch(space.owner, from: source)
                if task.canOfferCloud { copy.data.provider = .firstRun }
                space.skip()
                select(copy.id)
                dismiss()
              }.disabled(space.running || !space.conflicts.isEmpty)
              Text("Skip this attempt and edit the original request in a new chat. Completed changes stay in your project.")
                .font(.footnote).foregroundStyle(.secondary)
            }
            if let task = space.current, task.limitReached {
              Button("Retry with \(task.provider.name)") { space.resumeQueue() }
                .disabled(!space.conflicts.isEmpty || space.running)
            } else {
              Button("Try again") { space.resumeQueue() }.disabled(
                !space.conflicts.isEmpty || space.running)
            }
            if space.current != nil {
              Button("Skip this one") { space.skip() }.disabled(
                space.running || !space.conflicts.isEmpty)
            }
            Button("Clear everything unfinished", role: .destructive) { discard = true }.disabled(
              space.running)
          }
        }
        if let task = space.current {
          Section(space.running ? "Working on" : "Stopped") {
            row(task)
            if space.running { Button("Stop", role: .destructive) { space.job?.cancel() } }
          }
        }
        Section("Waiting") {
          if space.waiting.isEmpty { Text("Nothing waiting").foregroundStyle(.secondary) }
          ForEach(space.waiting) { row($0) }.onMove { indices, target in
            space.waiting.move(fromOffsets: indices, toOffset: target)
            space.persist()
          }.onDelete { indices in
            space.waiting.remove(atOffsets: indices)
            space.persist()
          }
        }
      }.navigationTitle("Up Next").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          EditButton()
          Button("Done") { dismiss() }
        }
        .confirmationDialog(
          "Clear unfinished work? Changes already made will stay.", isPresented: $discard,
          titleVisibility: .visible
        ) {
          Button("Clear", role: .destructive) { space.skip(discardAll: true) }
        }
    }
  }
  @ViewBuilder private func retryOptions(_ task: Request) -> some View {
    if task.step >= Request.stepLimit {
      Text("A retry starts with \(Request.stepLimit) new steps. Completed edits stay in your project.")
    }
    if space.history.contains(where: { $0.run == task.id }) {
      Text("Check the edits in History before continuing.")
    }
    if task.canOfferCloud {
      retryButton(task, with: Provider(apple: .cloud))
    }
    let selected = space.owner.data.provider ?? provider
    if selected != task.provider && !(task.canOfferCloud && selected.apple == .cloud) {
      retryButton(task, with: selected)
    }
    if provider != selected && provider != task.provider && !(task.canOfferCloud && provider.apple == .cloud) {
      retryButton(task, with: provider)
    }
  }

  @ViewBuilder private func retryButton(_ task: Request, with destination: Provider) -> some View {
    if let problem = destination.apple.flatMap({ AppleAgent.problem($0) }) {
      Text(problem).foregroundStyle(.secondary)
    } else if destination.disconnected {
      Text("Connect \(destination.name) in Settings to retry with it.").foregroundStyle(.secondary)
    } else {
      if !destination.staysOnDevice {
        Text("\(destination.address) will receive this request, recent chat, attachments, shortlisted skill details, active skill content and requested files for this task only.")
      }
      Button(destination.apple == .cloud ? "Use Apple Cloud for This Task" : "Retry with \(destination.name)") {
        space.retry(task.id, with: destination)
      }.disabled(!space.conflicts.isEmpty || space.running)
    }
  }

  func row(_ task: Request) -> some View {
    Button {
      select(task.chat)
      dismiss()
    } label: {
      VStack(alignment: .leading) {
        Text(task.prompt).lineLimit(3)
        Text("\(task.mode.title) · \(task.provider.name) · \(task.provider.address)").font(
          .caption
        ).foregroundStyle(.secondary)
        if task.started {
          Text("Step \(min(task.step + 1, Request.stepLimit)) · \(space.history.filter{$0.run == task.id}.count) edits").font(
            .caption)
        }
      }
    }
  }
}
