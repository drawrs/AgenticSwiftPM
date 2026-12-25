import SwiftUI

private enum Panel: String, Identifiable {
  case sidebar, inspector
  var id: String { rawValue }
}

private struct SplitHandle: View {
  @Binding var width: Double
  let actual: Double
  let bounds: ClosedRange<Double>
  let initial: Double
  let direction: Double
  @State private var start: Double?
  func resize(_ value: Double) { width = min(bounds.upperBound, max(bounds.lowerBound, value)) }
  var body: some View {
    ZStack {
      Rectangle().fill(.quaternary).frame(width: 1)
      Capsule().fill(.tertiary).frame(width: 4, height: 36)
    }.frame(width: 12).contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 3, coordinateSpace: .global).onChanged { value in
          if start == nil { start = actual }
          resize((start ?? actual) + direction * value.translation.width)
        }.onEnded { _ in start = nil }
      )
      .onTapGesture(count: 2) { width = initial }
      .accessibilityElement().accessibilityLabel(direction > 0 ? "Sidebar width" : "Panel width")
      .accessibilityValue("\(Int(actual)) points")
      .accessibilityAdjustableAction { resize(actual + ($0 == .increment ? 24 : -24)) }
  }
}

struct Studio: View {
  let space: Workspace
  let provider: Provider
  @Binding var settings: Bool
  @Binding var project: Workspace?
  let pick: (Bool) -> Void
  @Environment(Library.self) var library
  @AppStorage("agentLeft") private var agentLeft = 252.0
  @AppStorage("agentRight") private var agentRight = 390.0
  @AppStorage("editorLeft") private var editorLeft = 232.0
  @AppStorage("editorRight") private var editorRight = 360.0
  @State private var editing = false
  @State private var showSidebar = true
  @State private var showFiles = true
  @State private var showReview = false
  @State private var showChat = true
  @State private var drawer: Panel?
  @State private var query = ""
  @State private var hits = [Hit]()
  @State private var resolving: Document?
  @State private var selection: [UUID: UUID] = [:]
  private var selected: UUID? {
    get { selection[space.id] }
    nonmutating set { selection[space.id] = newValue }
  }
  @State private var queue = false
  @State private var reviewID: UUID?
  var thread: Conversation {
    space.chats.first { $0.id == selected } ?? space.chats.first { !$0.data.archived }
      ?? space.chats[0]
  }
  private var left: Binding<Bool> { editing ? $showFiles : $showSidebar }
  private var right: Binding<Bool> { editing ? $showChat : $showReview }
  private var leftSize: Binding<Double> { editing ? $editorLeft : $agentLeft }
  private var rightSize: Binding<Double> { editing ? $editorRight : $agentRight }

  var body: some View {
    GeometryReader { geo in
      let width = geo.size.width
      let hasRight = right.wrappedValue && width >= 694
      let canLeft = width >= (hasRight ? 926 : 604)
      let hasLeft = left.wrappedValue && canLeft
      let budget = width - 362 - (hasLeft ? 12 : 0) - (hasRight ? 12 : 0)
      let l = hasLeft ? min(leftSize.wrappedValue, budget - (hasRight ? 320 : 0)) : 0
      let r = hasRight ? min(rightSize.wrappedValue, budget - l) : 0
      VStack(spacing: 0) {
        HStack(spacing: 13) {
          Button("Sidebar", systemImage: "sidebar.left") {
            if canLeft { left.wrappedValue.toggle() } else { drawer = .sidebar }
          }.labelStyle(.iconOnly).keyboardShortcut("b", modifiers: [.command, .option])
          Menu {
            Button("New chat", systemImage: "square.and.pencil") { newChat() }.keyboardShortcut("n")
            Button("Open Project", systemImage: "folder") { pick(false) }
            Button("Open Folder", systemImage: "folder.badge.plus") { pick(true) }
            ForEach(library.opened, id: \.id) { item in
              Button(item.title) { project = item }
            }
            Divider()
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await space.refresh() } }
            Button("Task history", systemImage: "clock.arrow.circlepath") { review(nil, width) }
            Button("Settings", systemImage: "gear") { settings = true }.keyboardShortcut(",")
            Button("Project library", systemImage: "books.vertical") { project = nil }
            Button("Close project", systemImage: "xmark") {
              perform { try await library.close(space) }
            }
            .disabled(space.running || !space.waiting.isEmpty)
          } label: {
            HStack(spacing: 5) {
              Image(systemName: "shippingbox")
              if width > 480 { Text(space.title).font(.headline).lineLimit(1) }
              Image(systemName: "chevron.down").font(.caption)
            }
          }
          Spacer(minLength: 0)
          Picker("Workspace", selection: $editing) {
            Text("Agent").tag(false)
            Text("Editor").tag(true)
          }.pickerStyle(.segmented).frame(maxWidth: 164)
          Spacer(minLength: 0)
          Button {
            queue = true
          } label: {
            Image(
              systemName: space.paused != nil ? "exclamationmark.circle" : "list.bullet.rectangle"
            )
            .foregroundStyle(space.paused != nil ? Color.orange : Color.primary)
            if !space.waiting.isEmpty { Text("\(space.waiting.count)").font(.caption) }
          }.accessibilityLabel("Task queue")
          Button(editing ? "Chat" : "Review", systemImage: "sidebar.right") {
            if width < 694 { drawer = .inspector } else { right.wrappedValue.toggle() }
          }.labelStyle(.iconOnly).keyboardShortcut("r", modifiers: [.command, .option])
        }.buttonStyle(.plain).padding(.horizontal, 14).frame(height: 54)
        Divider()
        HStack(spacing: 0) {
          if hasLeft {
            side.frame(width: l)
            SplitHandle(
              width: leftSize, actual: l, bounds: 210...max(210, budget - r),
              initial: editing ? 232 : 252, direction: 1)
          }
          if editing { editor } else { conversation(width) }
          if hasRight {
            SplitHandle(
              width: rightSize, actual: r, bounds: 320...max(320, budget - l),
              initial: editing ? 360 : 390, direction: -1)
            inspector(width).frame(width: r)
          }
        }
      }
      .sheet(item: $drawer) { panel in
        NavigationStack {
          Group { if panel == .sidebar { side } else { inspector(width) } }
            .toolbar { Button("Done") { drawer = nil } }
        }
      }
      .sheet(isPresented: $queue) {
        QueueView(space: space) { id in
          selected = id
          editing = false
        }
      }
      .onChange(of: space.needsRecovery, initial: true) { _, value in if value { queue = true } }
    }
    .onChange(of: space.id, initial: true) { _, _ in
      if selected == nil { selected = thread.id }
      reviewID = nil
      query = ""
      resolving = nil
      queue = space.needsRecovery
    }
    .alert(
      "Workspace",
      isPresented: Binding(get: { space.error != nil }, set: { _ in space.error = nil })
    ) {
      Button("OK") {}
    } message: {
      Text(space.error ?? "")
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
        drawer = nil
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
          Button("Add selection", systemImage: "text.badge.plus") {
            guard let range = Range(doc.selection, in: doc.text), !range.isEmpty else { return }
            let line = doc.text[..<range.lowerBound].filter { $0 == "\n" }.count + 1
            thread.data.attachments.append(
              Attachment(
                path: doc.path, excerpt: String(doc.text[range]), offset: doc.selection.location,
                line: line))
            space.persist()
            editing = false
          }.disabled(doc.selection.length == 0).labelStyle(.iconOnly)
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
  func newChat() {
    selected = space.newChat().id
    editing = false
    drawer = nil
  }
  func review(_ id: UUID?, _ width: Double) {
    editing = false
    reviewID = id
    showReview = true
    drawer = width < 694 ? .inspector : nil
  }
  @ViewBuilder var side: some View {
    if editing {
      browser
    } else {
      ChatSidebar(
        space: space, selected: thread.id,
        choose: { item, chat in
          selection[item.id] = chat.id
          project = item
          drawer = nil
        }, newChat: newChat,
        libraryAction: {
          drawer = nil
          project = nil
        })
    }
  }
  func conversation(_ width: Double) -> some View {
    ChatPane(
      space: space, chat: thread, provider: provider, settings: $settings, queue: $queue,
      select: { selected = $0 }, review: { review($0, width) }
    ).id(thread.id)
  }
  @ViewBuilder func inspector(_ width: Double) -> some View {
    if editing {
      conversation(width)
    } else {
      ReviewPane(space: space, run: $reviewID) { path in
        drawer = nil
        editing = true
        Task { await space.open(path) }
      }.id(space.id)
    }
  }
}
