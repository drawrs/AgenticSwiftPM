import SwiftUI

// Fallback for when the system won't open the file URL itself.
private enum OpenIn {
  static var controller: UIDocumentInteractionController?  // Must outlive the menu.
  static func show(_ url: URL) -> Bool {
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
    guard let view = scene?.keyWindow?.rootViewController?.view else { return false }
    let menu = UIDocumentInteractionController(url: url)
    menu.uti = "com.apple.swiftpm"
    controller = menu
    let corner = CGRect(x: view.bounds.maxX - 100, y: view.safeAreaInsets.top + 44, width: 1, height: 1)
    return menu.presentOpenInMenu(from: corner, in: view, animated: true)
  }
}

struct Studio: View {
  let space: Workspace
  let provider: Provider
  @Binding var settings: Bool
  @Binding var project: Workspace?
  let pick: (Bool) -> Void
  @Environment(Library.self) var library
  @Environment(\.horizontalSizeClass) private var sizeClass
  @State private var editing = false
  @State private var columns = NavigationSplitViewVisibility.automatic
  @State private var compactColumn = NavigationSplitViewColumn.detail
  @State private var showReview = false
  @State private var showChat = true
  @State private var query = ""
  @State private var hits = [Hit]()
  @State private var resolving: Document?
  @State private var selection: [UUID: UUID] = [:]
  private var selected: UUID? {
    get { selection[space.id] }
    nonmutating set { selection[space.id] = newValue }
  }
  @State private var queue = false
  @State private var versions = false
  @State private var reviewID: UUID?
  @State private var undoing = false
  var thread: Conversation {
    space.chats.first { $0.id == selected } ?? space.chats.first { !$0.data.archived }
      ?? space.chats[0]
  }
  private var compact: Bool { sizeClass == .compact }
  // On a narrow screen the Chat/Code picker already reaches the chat, so only changes use a sheet.
  private var panel: Binding<Bool> {
    if editing { return compact ? .constant(false) : $showChat }
    return $showReview
  }

  var body: some View {
    NavigationSplitView(columnVisibility: $columns, preferredCompactColumn: $compactColumn) {
      side.navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 380)
    } detail: {
      Group { if editing { editor } else { conversation } }
        // A narrow toolbar drops its center item, so the switch gets its own row there.
        .safeAreaBar(edge: .top) {
          if compact { modePicker.padding(.horizontal).padding(.bottom, 8) }
        }
        .navigationTitle(space.title).navigationBarTitleDisplayMode(.inline)
        .toolbar { tools }
        .toolbarOverflowMenu { more }
        .inspector(isPresented: panel) {
          inspector.inspectorColumnWidth(min: 300, ideal: 360, max: 560)
        }
    }
    .sheet(isPresented: $versions) { VersionsView(space: space).id(space.id) }
    .sheet(isPresented: $queue) {
      QueueView(space: space, provider: provider) { id in
        selected = id
        editing = false
      }
    }
    .onChange(of: space.limitPrompt, initial: true) { _, id in
      if id != nil { queue = true }
    }
    .onChange(of: space.owner.data.provider ?? provider) { _, _ in
      if space.limitPrompt != nil { queue = true }
    }
    .onChange(of: space.needsRecovery, initial: true) { _, value in if value { queue = true } }
    .onChange(of: space.id, initial: true) { _, _ in
      if selected == nil { selected = thread.id }
      reviewID = nil
      undoing = false
      query = ""
      resolving = nil
      queue = space.needsRecovery || space.limitPrompt != nil
    }
    .alert(
      "Something needs your attention",
      isPresented: Binding(get: { space.error != nil }, set: { _ in space.error = nil })
    ) {
      Button("OK") {}
    } message: {
      Text(space.error ?? "")
    }
    .confirmationDialog(
      "Which version of \(resolving?.path ?? "this file") do you want?",
      isPresented: Binding(get: { resolving != nil }, set: { _ in resolving = nil }),
      titleVisibility: .visible, presenting: resolving
    ) { doc in
      Button("Use the Saved File", role: .destructive) {
        perform {
          guard let value = try await space.disk.read(doc.path) else {
            throw Issue("File was deleted.")
          }
          space.update(doc, value)
        }
      }
      Button("Use What I Typed Here", role: .destructive) {
        perform { try await space.save(doc, force: true) }
      }
    } message: { _ in
      Text("The file changed outside this editor. The version you don't choose will be lost.")
    }
  }
  var modePicker: some View {
    Picker("View", selection: $editing) {
      Text("Chat").tag(false)
      Text("Code").tag(true)
    }.pickerStyle(.segmented)
  }
  @ToolbarContentBuilder var tools: some ToolbarContent {
    if !compact {
      ToolbarItem(placement: .principal) { modePicker.frame(width: 150) }.visibilityPriority(.high)
    }
    if space.paused != nil || !space.waiting.isEmpty {
      ToolbarItem(placement: .primaryAction) {
        Button(
          space.paused != nil ? "Needs attention" : "Up next: \(space.waiting.count)",
          systemImage: space.paused != nil ? "exclamationmark.triangle" : "list.bullet"
        ) { queue = true }
      }
    }
    ToolbarItem(placement: .primaryAction) {
      Group {
        if space.disk.isLocal() {
          Button("Run", systemImage: "play.fill") { play() }
        } else {
          // Toolbars reduce a Label to its icon. A stack keeps the title visible.
          Button { play() } label: {
            HStack(spacing: 4) {
              Image(systemName: "play.fill").accessibilityHidden(true)
              Text("Run Copy")
            }
          }
        }
      }
      .disabled(space.openingProject)
      .buttonStyle(.glassProminent).keyboardShortcut("r")
      .accessibilityHint(space.disk.isLocal() ? "Opens your app in Swift Playground"
        : "Opens a local preview in Swift Playground. Edit the original here.")
    }.visibilityPriority(.high)
    if !(compact && editing) {
      ToolbarItem(placement: .primaryAction) {
        Button(editing ? "Chat panel" : "Changes", systemImage: "sidebar.right") {
          panel.wrappedValue.toggle()
        }.keyboardShortcut("r", modifiers: [.command, .option])
      }
    }
  }
  @ViewBuilder var more: some View {
    Button("New Chat", systemImage: "square.and.pencil") { newChat() }.keyboardShortcut("n")
    Button("Show or Hide Sidebar", systemImage: "sidebar.left") {
      if compact {
        compactColumn = .sidebar
      } else {
        columns = columns == .detailOnly ? .all : .detailOnly
      }
    }.keyboardShortcut("b", modifiers: [.command, .option])
    Divider()
    Button("Up Next", systemImage: "list.bullet") { queue = true }
    Button("Versions", systemImage: "clock.badge.checkmark") { versions = true }
    Button("History", systemImage: "clock.arrow.circlepath") { review(nil) }
    Button("Reopen Project in Swift Playground", systemImage: "arrow.up.forward.app") {
      play(reopen: true)
    }.disabled(space.openingProject)
    Button("Refresh Files", systemImage: "arrow.clockwise") { Task { await space.refresh() } }
    Divider()
    Button("Settings", systemImage: "gear") { settings = true }.keyboardShortcut(",")
    Button("Close Project", systemImage: "xmark") { perform { try await library.close(space) } }
      .disabled(space.running || !space.waiting.isEmpty)
  }
  func perform(_ action: @escaping () async throws -> Void) {
    Task { do { try await action() } catch { space.error = error.localizedDescription } }
  }
  func play(chat: Conversation? = nil, entry: UUID? = nil, reopen: Bool = false) {
    perform {
      try await space.handOff(chat: chat, entry: entry) { _ in
        try await library.openPlayground(space, reopen: reopen,
          open: { await UIApplication.shared.open($0) }, showMenu: { OpenIn.show($0) })
      }
    }
  }
  var browser: some View {
    List(
      selection: Binding(
        get: { query.isEmpty ? space.selected?.path : nil },
        set: { if let path = $0 { open(path) } })
    ) {
      if query.isEmpty {
        Section("Files") {
          ForEach(space.files, id: \.self) { path in
            Label(path, systemImage: path.hasSuffix(".swift") ? "swift" : "doc")
              .lineLimit(2).truncationMode(.middle).tag(path)
          }
        }
      } else {
        ForEach(hits) { hit in
          Button {
            open(hit.path, line: hit.line)
          } label: {
            VStack(alignment: .leading, spacing: 4) {
              Text("\(hit.path), line \(hit.line)").font(.subheadline)
              Text(hit.text.trimmingCharacters(in: .whitespaces)).font(.caption.monospaced())
                .lineLimit(2).foregroundStyle(.secondary)
            }
          }
        }
      }
    }
    .listStyle(.sidebar)
    .overlay { if !query.isEmpty && hits.isEmpty { ContentUnavailableView.search(text: query) } }
    .searchable(text: $query, placement: .sidebar, prompt: "Search your code")
    .textInputAutocapitalization(.never).autocorrectionDisabled()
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
  func open(_ path: String, line: Int? = nil) {
    Task {
      await space.open(path, line: line)
      compactColumn = .detail
    }
  }
  var editor: some View {
    VStack(spacing: 0) {
      if let doc = space.selected {
        if space.tabs.count > 1 { tabs(doc) }
        if doc.conflict {
          Button("This file changed somewhere else. Choose a version.", systemImage: "exclamationmark.triangle") {
            resolving = doc
          }.buttonStyle(.bordered).tint(.orange).padding(8)
        }
        Editor(doc: doc, space: space).id(doc.id).disabled(
          space.undoing || space.committing.contains(doc.path)
        )
        .safeAreaBar(edge: .bottom) { editorBar(doc) }
      } else {
        ContentUnavailableView(
          "Choose a file", systemImage: "doc.text",
          description: Text("Pick a file from the sidebar to see its code."))
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }
  func tabs(_ doc: Document) -> some View {
    ScrollViewReader { reader in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 4) {
          ForEach(space.tabs) { tab in
            let name = (tab.path as NSString).lastPathComponent
            HStack(spacing: 0) {
              Button(name + (tab.dirty ? " •" : "")) { space.selected = tab }
                .font(.subheadline.weight(tab === doc ? .semibold : .regular))
                .frame(minHeight: 44).padding(.leading, 16)
                .accessibilityLabel(name + (tab.dirty ? ", not saved yet" : ""))
                .accessibilityAddTraits(tab === doc ? .isSelected : [])
              Button("Close \(name)", systemImage: "xmark") {
                perform { try await space.close(tab) }
              }.labelStyle(.iconOnly).font(.caption).foregroundStyle(.secondary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .background(tab === doc ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.clear), in: .capsule)
            .id(tab.id)
          }
        }.buttonStyle(.plain).padding(.horizontal)
      }.onChange(of: doc.id) { _, id in reader.scrollTo(id) }
    }
  }
  func editorBar(_ doc: Document) -> some View {
    HStack(spacing: 8) {
      if doc.selection.length > 0 {
        Button("Explain This", systemImage: "questionmark.bubble") { ask(doc, explain: true) }
        Button("Attach", systemImage: "text.badge.plus") { ask(doc, explain: false) }
          .accessibilityLabel("Attach to chat")
      }
      Spacer(minLength: 0)
      Button("Find", systemImage: "magnifyingglass") { doc.finding = true }.labelStyle(.iconOnly)
      Button(doc.conflict ? "Choose Version" : doc.dirty ? "Save" : "Saved") {
        if doc.conflict { resolving = doc } else { perform { try await space.save(doc) } }
      }.keyboardShortcut("s")
    }.buttonStyle(.glass).controlSize(.large).font(.subheadline).lineLimit(1)
      .padding(.horizontal).padding(.vertical, 8)
  }
  func ask(_ doc: Document, explain: Bool) {
    guard let range = Range(doc.selection, in: doc.text), !range.isEmpty else { return }
    let line = doc.text[..<range.lowerBound].filter { $0 == "\n" }.count + 1
    thread.data.attachments.append(
      Attachment(
        path: doc.path, excerpt: String(doc.text[range]), offset: doc.selection.location,
        line: line))
    if explain {
      thread.data.mode = .ask
      if thread.data.draft.isEmpty { thread.data.draft = "Explain this code step by step." }
    }
    space.persist()
    if compact { editing = false } else { showChat = true }
  }
  func newChat() {
    selected = space.newChat().id
    editing = false
    compactColumn = .detail
  }
  func review(_ id: UUID?, undo: Bool = false) {
    editing = false
    reviewID = id
    undoing = undo
    showReview = true
  }
  @ViewBuilder var side: some View {
    Group {
      if editing {
        browser
      } else {
        ChatSidebar(
          space: space, selected: thread.id,
          choose: { item, chat in
            selection[item.id] = chat.id
            project = item
            compactColumn = .detail
          }, newChat: newChat)
      }
    }
    .navigationTitle(space.title)
    .toolbar {
      ToolbarItem(placement: .bottomBar) {
        Menu("Projects", systemImage: "square.grid.2x2") {
          Button("All Projects", systemImage: "square.grid.2x2") { project = nil }
          if library.opened.count > 1 {
            Section("Open now") {
              ForEach(library.opened, id: \.id) { item in
                Button(item.title) { project = item }.disabled(item === space)
              }
            }
          }
          Section {
            Button("Open Project…", systemImage: "folder") { pick(false) }
            Button("Open Folder…", systemImage: "folder.badge.plus") { pick(true) }
          }
        }.labelStyle(.titleAndIcon)
      }
    }
  }
  var conversation: some View {
    ChatPane(
      space: space, chat: thread, provider: provider, settings: $settings, queue: $queue,
      select: { selected = $0 }, review: { review($0, undo: $1) }, play: { play(chat: $0, entry: $1) }
    ).id(thread.id)
  }
  @ViewBuilder var inspector: some View {
    if editing {
      conversation
    } else {
      ReviewPane(space: space, run: $reviewID, resolving: $undoing) { path in
        if compact { showReview = false }
        editing = true
        Task { await space.open(path) }
      }.id(space.id)
    }
  }
}
