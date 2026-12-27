import PhotosUI
import SwiftUI

private extension View {
  func chatColumn() -> some View {
    padding(.horizontal).frame(maxWidth: 800).frame(maxWidth: .infinity)
  }
}

private struct Bubble: Identifiable {
  let message: Entry
  var events: [String] = []
  var id: UUID { message.id }
  static func group(_ entries: [Entry]) -> [Bubble] {
    var result: [Bubble] = []
    for entry in entries {
      if entry.role == "event", let last = result.last, last.message.role == "event",
        last.message.run == entry.run
      {
        result[result.count - 1].events.append(entry.text)
      } else {
        result.append(Bubble(message: entry, events: entry.role == "event" ? [entry.text] : []))
      }
    }
    return result
  }
}

struct ChatPane: View {
  let space: Workspace
  @Bindable var chat: Conversation
  let provider: Provider
  @Binding var settings: Bool
  @Binding var queue: Bool
  let select: (UUID) -> Void
  let review: (UUID?, Bool) -> Void
  let play: (Conversation, UUID) -> Void
  @State private var report: RunReport?
  private struct Transfer {
    let provider: Provider
    let proposal: Entry?
    let questionID: UUID?
    let chatID: UUID
  }
  @State private var transfer: Transfer?
  @State private var unavailable: String?
  @State private var scanning = false
  private var fixing: Bool { chat.data.mode == .fix }
  private var choices: [Provider] {
    var result: [Provider] = []
    for choice in [model, provider, .firstRun, Provider()] where !result.contains(where: {
      $0.address == choice.address && $0.name == choice.name
    }) { result.append(choice) }
    return result.filter { $0.apple != nil } + result.filter { $0.apple == nil }
  }
  @State private var follow = true
  @State private var position = ScrollPosition(edge: .bottom)
  @State private var picker = false
  @State private var needsKey = false
  @State private var fileSearch = ""
  @State private var photos = false
  @State private var images = false
  @State private var picked: [PhotosPickerItem] = []
  @FocusState private var typing: Bool
  @State private var cursor: TextSelection?
  private var model: Provider { chat.data.provider ?? provider }
  private var mine: Bool { space.current?.chat == chat.id }
  private var mention: String? {
    let token =
      chat.data.draft.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace).last
      ?? ""
    return token.first == "@" ? String(token.dropFirst()) : nil
  }
  var body: some View {
    Group { if chat.data.entries.isEmpty && !mine { welcome } else { transcript } }
      .safeAreaBar(edge: .bottom) {
        VStack(spacing: 8) {
          status
          if let pending = chat.data.pendingPlan, let items = chat.data.pendingItems {
            let id = pending.id
            PlanQuestionCard(pending: chat.planBinding(for: pending), items: items, composerFocused: typing) {
              submit(chat, answering: id)
            }
            .id(id)
            .task(id: pending) {
              try? await Task.sleep(for: .milliseconds(200))
              if !Task.isCancelled { space.persist() }
            }
            .onDisappear { space.persist() }
          }
          composer
        }.padding(.vertical, 8).chatColumn()
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .alert("Apple Intelligence is unavailable", isPresented: Binding(
        get: { unavailable != nil }, set: { if !$0 { unavailable = nil } }
      )) {
        Button("Open Settings") { settings = true }
        Button("Not Now", role: .cancel) {}
      } message: { Text(unavailable ?? "") }
      .alert("Connect an AI service to send this", isPresented: $needsKey) {
        Button("Open Settings") { settings = true }
        Button("Not Now", role: .cancel) {}
      } message: {
        Text("Your message is saved here. Add a key or sign in to ChatGPT to send it. You can keep editing code without either.")
      }
      .task(id: chat.data.draft) {
        do {
          try await Task.sleep(for: .milliseconds(240))
          space.persist()
        } catch {}
      }
      .onDisappear { space.persist() }
      .onChange(of: chat.data.mode) { _, _ in space.persist() }
      .onChange(of: provider) { _, value in
        chat.data.provider = value
        space.persist()
      }
      .confirmationDialog(
        "Send this chat to a different AI service?",
        isPresented: Binding(get: { transfer != nil }, set: { if !$0 { transfer = nil } }),
        titleVisibility: .visible, presenting: transfer
      ) { destination in
        Button("Share and Send") {
          guard destination.chatID == chat.id else { return }
          _ = space.enqueue(chat, provider: destination.provider, confirmed: true,
            applying: destination.proposal, answering: destination.questionID)
        }
        Button("Cancel", role: .cancel) {}
      } message: { destination in
        Text(
          "\(destination.provider.name) at \(destination.provider.address) will receive recent messages, your prompt, attachments, pictures and requested project files."
        )
      }
      .alert("Keep your draft in this chat?", isPresented: Binding(
        get: { report != nil }, set: { if !$0 { report = nil } }
      ), presenting: report) { choice in
        Button("Open New Chat") {
          if let target = space.prepareReport(choice, in: chat, separate: true) {
            select(target.id)
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("Start a separate chat for the report. Your draft and attachments will stay here.")
      }
      .photosPicker(
        isPresented: $photos, selection: $picked, maxSelectionCount: Workspace.pictureLimit,
        matching: .images
      )
      .onChange(of: picked) { _, items in
        guard !items.isEmpty else { return }
        picked = []
        addPictures(
          items.map { item in
            {
              guard let data = try await item.loadTransferable(type: Data.self) else {
                throw Issue("Couldn't load that photo.")
              }
              return data
            }
          })
      }
      .fileImporter(
        isPresented: $images, allowedContentTypes: [.image], allowsMultipleSelection: true
      ) { result in
        do {
          addPictures(
            try result.get().map { url in
              {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try Data(contentsOf: url)
              }
            })
        } catch { space.error = error.localizedDescription }
      }
      .sheet(isPresented: $picker) {
        NavigationStack {
          List(matches(fileSearch), id: \.self) { path in
            Button(path) {
              attach(path)
              picker = false
            }
          }
          .searchable(text: $fileSearch).navigationTitle("Add a file")
          .toolbar { Button("Done") { picker = false } }
        }
      }
  }

  @ViewBuilder var status: some View {
    if let paused = space.paused {
      Button {
        if space.conflicts.isEmpty {
          queue = true
        } else {
          review(space.history.first(where: \.pending)?.run, false)
        }
      } label: {
        Label(paused, systemImage: "exclamationmark.triangle").lineLimit(3)
          .frame(maxWidth: .infinity, alignment: .leading)
      }.font(.callout).buttonStyle(.glass).tint(.orange)
    } else if space.current != nil {
      HStack {
        ProgressView().controlSize(.small)
        Text(mine ? progress : "Working in “\(space.owner.data.title)”").lineLimit(1)
        Spacer()
        Button("Stop", systemImage: "stop.fill", role: .destructive) { space.job?.cancel() }
          .buttonStyle(.glass)
      }.font(.subheadline).padding(.horizontal, 4)
    }
  }
  private var progress: String {
    if space.activity.hasPrefix("Receiving") { return "Writing…" }
    if space.activity.hasPrefix("Applying") { return "Working on your project…" }
    return "Thinking…"
  }
  private static let ideas: [(title: String, draft: String, mode: Behavior)] = [
    ("Explain this project", "Explain this project", .ask),
    ("Add a button that…", "Add a button that ", .agent),
    ("Fix My Error", "", .fix),
  ]
  var welcome: some View {
    ScrollView {
      VStack(spacing: 12) {
        Text("What do you want to make?").font(.title2.bold())
        Text("Describe it in your own words. You can undo any change.").foregroundStyle(.secondary)
          .multilineTextAlignment(.center).padding(.bottom, 8)
        ForEach(Self.ideas, id: \.title) { idea in
          Button {
            chat.data.mode = idea.mode
            if idea.mode != .fix { chat.data.draft = idea.draft }
            typing = true
          } label: {
            Label(idea.title, systemImage: idea.mode.symbol)
              .frame(maxWidth: .infinity, alignment: .leading)
          }.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 16))
            .controlSize(.large)
        }
      }.padding().frame(maxWidth: 400).frame(maxWidth: .infinity)
    }.defaultScrollAnchor(.center, for: .alignment)
  }
  var transcript: some View {
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 16) {
          ForEach(Bubble.group(chat.data.entries)) { block in
            if block.events.isEmpty {
              message(block.message)
            } else {
              DisclosureGroup {
                ForEach(block.events.indices, id: \.self) { i in
                  Text(Step.friendly(block.events[i])).frame(maxWidth: .infinity, alignment: .leading).padding(
                    .vertical, 2)
                }
              } label: {
                Label(
                  (block.events.count == 1 ? "1 event" : "\(block.events.count) events") + " · "
                    + Step.friendly(block.events.last ?? ""), systemImage: "list.bullet"
                ).lineLimit(2)
              }
              .font(.footnote).foregroundStyle(.secondary)
            }
          }
          if mine && space.partial.contains(where: { !$0.isWhitespace }) {
            Text(verbatim: space.partial).textSelection(.enabled)
          }
        }.padding(.top, 12).padding(.bottom, 16).chatColumn()
      }.defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .alignment)
        .scrollPosition($position)
        .onScrollGeometryChange(for: TranscriptScroll.self) { geometry in
          TranscriptScroll(geometry)
        } action: { old, new in
          // Targeting the bottom of a short transcript can double the navigation inset.
          if new.overflow <= 0 {
            follow = true
          } else if follow && new.overflow > old.overflow && !new.atBottom {
            position.scrollTo(edge: .bottom)
          } else {
            follow = new.nearBottom
          }
        }
        .onChange(of: chat.pendingRun) { _, entry in
          if let entry { reader.scrollTo(entry, anchor: .bottom) }
        }
        .overlay(alignment: .bottom) {
          if !follow {
            Button("Jump to latest", systemImage: "arrow.down") {
              follow = true
              position.scrollTo(edge: .bottom)
            }
            .buttonStyle(.glass).padding(.bottom, 8)
          }
        }
    }
  }

  private struct TranscriptScroll: Equatable {
    let overflow: CGFloat
    let atBottom: Bool
    let nearBottom: Bool

    init(_ geometry: ScrollGeometry) {
      // The container already excludes the bars. Offset starts at minus the top inset.
      overflow = geometry.containerSize.height > 0 ? geometry.contentSize.height - geometry.containerSize.height : 0
      let remaining = overflow - (geometry.contentOffset.y + geometry.contentInsets.top)
      atBottom = remaining <= 1
      nearBottom = remaining < 80
    }
  }

  func message(_ entry: Entry) -> some View {
    VStack(alignment: entry.role == "user" ? .trailing : .leading, spacing: 8) {
      if entry.role == "user" {
        ForEach(entry.attachments?.filter { $0.image == nil } ?? []) {
          Label($0.label, systemImage: "doc").font(.caption)
        }
        let pictures = entry.attachments?.compactMap(\.image) ?? []
        if !pictures.isEmpty {
          HStack {
            ForEach(pictures, id: \.self) { PictureThumbnail(url: space.pictureURL($0), side: 120) }
          }
        }
        Text(verbatim: entry.appliesTo == nil ? entry.text : "Apply Fix").textSelection(.enabled).padding(12).background(
          Color.accentColor.opacity(0.14), in: .rect(cornerRadius: 18))
      } else {
        AgentReply(source: entry.text).equatable().textSelection(.enabled)
      }
      if entry.role == "user" || finished(entry) { actions(entry) }
      if entry.role == "assistant", space.latestChange(in: chat) == entry.id {
        Text(space.disk.isLocal()
          ? "Run opens your current project. Tap Run in Swift Playgrounds to try it."
          : "Run opens a local copy in Swift Playground. Edit the original here, then run again to refresh the copy.")
          .font(.footnote).foregroundStyle(.secondary)
        if chat.pendingRun == entry.id {
          runCard
        } else if chat.acknowledgedRun == entry.id {
          Label("Great! Try one more example.", systemImage: "lightbulb").font(.callout)
        }
      }
    }.frame(maxWidth: .infinity, alignment: entry.role == "user" ? .trailing : .leading)
  }
  private var runCard: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("How did it go?").font(.headline)
      Button("It worked", systemImage: "hand.thumbsup") { chat.acknowledgeRun() }
      Button("I got an error", systemImage: "wrench.and.screwdriver") { prepare(.compilerError) }
        .disabled(scanning)
      Button("Something isn’t right", systemImage: "questionmark.bubble") { prepare(.unexpectedResult) }
        .disabled(scanning)
      Button("I haven’t tried it yet") { chat.clearRun() }
    }
    .buttonStyle(.bordered).controlSize(.large).fixedSize(horizontal: false, vertical: true)
    .padding().frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.accentColor.opacity(0.06), in: .rect(cornerRadius: 18))
  }

  private func prepare(_ choice: RunReport) {
    if chat.hasDraft {
      report = choice
    } else if space.prepareReport(choice, in: chat) != nil {
      cursor = nil
      typing = true
    }
  }

  // A task can reply several times. Only its last reply gets actions, once the work is over.
  func finished(_ entry: Entry) -> Bool {
    space.current?.id != entry.run
      && chat.data.entries.last { $0.role == "assistant" && $0.run == entry.run }?.id == entry.id
  }
  func actions(_ entry: Entry) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { actionButtons(entry) }
      VStack(alignment: .leading, spacing: 4) { actionButtons(entry) }
    }.font(.subheadline).buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
      .dynamicTypeSize(...DynamicTypeSize.accessibility2)
  }
  @ViewBuilder func actionButtons(_ entry: Entry) -> some View {
    if entry.role == "assistant" {
      if space.canApply(entry, in: chat) {
        Button("Apply Fix", systemImage: "wrench.and.screwdriver") {
          submit(chat, applying: entry)
        }
      }
      if entry.mode == .fix, entry.proposal?.isEmpty != false {
        Button("Add Details", systemImage: "text.bubble") {
          chat.data.mode = .fix
          typing = true
        }
      }
      if entry.finishedPlan, chat.data.pendingPlan == nil {
        Button("Build This Plan", systemImage: "hammer") {
          chat.data.prepareBuild(entry)
          submit(chat)
        }.disabled(!chat.data.draft.isEmpty)
      }
      if let run = entry.run, space.history.contains(where: { $0.run == run }) {
        if space.latestChange(in: chat) == entry.id {
          let applied = chat.data.entries.contains { $0.run == run && $0.appliesTo != nil }
          Button(applied ? "Run Again" : "Run", systemImage: "play.fill") {
            play(chat, entry.id)
          }.disabled(space.running || space.openingProject)
        }
        Button("See Changes", systemImage: "doc.text.magnifyingglass") { review(run, false) }
        Button("Undo", systemImage: "arrow.uturn.backward") { review(run, true) }
          .disabled(space.running)
      }
      if entry.id == chat.data.entries.last(where: { $0.role == "assistant" })?.id {
        Button("Explain More Simply", systemImage: "lightbulb") {
          let mode = chat.data.mode
          chat.data.mode = .ask
          chat.data.draft = "Explain your last answer more simply, with an everyday example."
          submit(chat)
          // Once sent, go back to what the student was doing.
          if chat.data.draft.isEmpty { chat.data.mode = mode }
        }.disabled(!chat.data.draft.isEmpty)
      }
    }
    Menu {
      Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = entry.text }
      Button(
        entry.role == "user" ? "Edit in a New Chat" : "Try Again in a New Chat",
        systemImage: entry.role == "user" ? "pencil" : "arrow.clockwise"
      ) {
        let branch = space.branch(chat, from: entry)
        select(branch.id)
        if entry.role != "user" { submit(branch) }
      }
    } label: {
      Label("More", systemImage: "ellipsis").labelStyle(.iconOnly).frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }.buttonStyle(.plain).foregroundStyle(.secondary)
  }
  func matches(_ filter: String) -> [String] {
    space.files.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }
  }
  func attach(_ path: String) {
    if let mention { chat.data.draft.removeLast(mention.count + 1) }
    if !chat.data.attachments.contains(where: { $0.path == path && $0.excerpt == nil }) {
      chat.data.attachments.append(Attachment(path: path))
    }
    space.persist()
    typing = true
  }
  func submit(_ target: Conversation, applying proposal: Entry? = nil, answering questionID: UUID? = nil) {
    let value = target.data.provider ?? provider
    if let mode = value.apple, let problem = AppleAgent.problem(mode) {
      unavailable = problem
      return
    }
    if value.disconnected {
      needsKey = true
      return
    }
    if space.needsConsent(target, value) {
      if target === chat {
        transfer = Transfer(provider: value, proposal: proposal, questionID: questionID, chatID: target.id)
      } else {
        space.error = "The new chat uses a different AI service. Check the message, then send it to confirm."
      }
      return
    }
    if space.enqueue(target, provider: value, applying: proposal, answering: questionID) { follow = true }
  }
  private var sendable: Bool {
    !chat.data.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || chat.data.attachments.contains { $0.image != nil }
  }
  private func addPictures(_ loads: [() async throws -> Data]) {
    let target = chat
    if fixing {
      guard !scanning else { return }
      scanning = true
      Task {
        defer { scanning = false }
        do {
          for load in loads {
            let text = try await Workspace.diagnosticText(load())
            guard target.data.mode == .fix else { return }
            target.data.draft += (target.data.draft.isEmpty ? "" : "\n") + text
            space.persist()
          }
        } catch {
          space.error = "Couldn't read the screenshot. Paste or type the error, or try another picture."
        }
      }
      return
    }
    Task {
      do {
        for load in loads { try await space.addPicture(load(), to: target) }
      } catch { space.error = error.localizedDescription }
    }
  }
  private func pastePicture() {
    guard let data = UIPasteboard.general.image?.pngData() else {
      space.error = "There is no picture to paste. Copy one first."
      return
    }
    addPictures([{ data }])
  }
  private func chooseFile() {
    fileSearch = ""
    picker = true
  }
  private func remove(_ file: Attachment) {
    chat.data.attachments.removeAll { $0.id == file.id }
    if space.persist(), let image = file.image { space.discardPictures([image]) }
  }
  func send() {
    guard sendable, !scanning else { return }
    if !fixing, let path = mention, space.files.contains(path) { attach(path) }
    if !fixing, let command = Behavior.command(in: chat.data.draft) {
      chat.data.mode = command.mode
      chat.data.draft = command.prompt
    }
    submit(chat)
  }
  private func insertNewLine() {
    var text = chat.data.draft
    var range = text.endIndex..<text.endIndex
    // The app can change the draft itself, so ignore a selection that no longer fits.
    if case .selection(let selected) = cursor?.indices, selected.upperBound <= text.endIndex,
      let start = selected.lowerBound.samePosition(in: text),
      let end = selected.upperBound.samePosition(in: text)
    {
      range = start..<end
    }
    let offset = text.distance(from: text.startIndex, to: range.lowerBound) + 1
    text.replaceSubrange(range, with: "\n")
    chat.data.draft = text
    cursor = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: offset))
  }
  var composer: some View {
    VStack(alignment: .leading, spacing: 8) {
      if fixing {
        HStack {
          if scanning { ProgressView().controlSize(.small) }
          Text(scanning ? "Reading screenshot…" : "Review the error text before sending. Screenshots stay on this device.")
            .font(.footnote).foregroundStyle(.secondary)
          Spacer()
          Button("Screenshot", systemImage: "text.viewfinder") { photos = true }
            .labelStyle(.iconOnly).frame(width: 44, height: 44).disabled(scanning)
        }
      }
      if !fixing, let mention {
        ForEach(Array(matches(mention).prefix(4)), id: \.self) { path in
          Button { attach(path) } label: {
            Label(path, systemImage: "doc").lineLimit(1).frame(minHeight: 44).contentShape(Rectangle())
          }
        }
      }
      if !fixing, chat.data.draft.hasPrefix("/") {
        ForEach(
          Behavior.allCases.filter { $0.command.hasPrefix(chat.data.draft.lowercased()) }, id: \.self
        ) { mode in
          Button {
            chat.data.mode = mode
            chat.data.draft = ""
          } label: {
            Label(mode.command, systemImage: mode.symbol).frame(minHeight: 44).contentShape(Rectangle())
          }
        }
      }
      if !chat.data.attachments.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack {
            ForEach(chat.data.attachments) { file in
              if let image = file.image {
                Button { remove(file) } label: {
                  PictureThumbnail(url: space.pictureURL(image), side: 64)
                    .overlay(alignment: .topTrailing) {
                      Image(systemName: "xmark.circle.fill").font(.title3)
                        .foregroundStyle(.white, .black.opacity(0.6)).padding(3)
                    }
                }.buttonStyle(.plain).accessibilityLabel("Remove picture")
              } else {
                Button(file.label, systemImage: "xmark") { remove(file) }
                  .font(.caption).buttonStyle(.bordered).accessibilityLabel("Remove " + file.label)
              }
            }
          }
        }
      }
      TextField(fixing ? "Paste or type the compiler error" : "Describe what you want", text: $chat.data.draft, selection: $cursor, axis: .vertical)
        .focused($typing).lineLimit(1...7).textFieldStyle(.plain).padding(.horizontal, 4)
        // On a hardware keyboard, Enter sends and Shift-Enter adds a line at the cursor.
        // The on-screen Return key has no Shift version, so it keeps adding lines.
        .onKeyPress(.return, phases: .down) { press in
          switch press.modifiers.intersection([.shift, .command, .option, .control]) {
          case []: send()
          case .shift:
            insertNewLine()
          default: return .ignored
          }
          return .handled
        }
        // The system also ends editing on a hardware Return, so keep the cursor in the field.
        .onSubmit { typing = true }
      HStack(spacing: 8) {
        Menu {
          Button("Photo", systemImage: "photo") { photos = true }
          Button("Picture from Files", systemImage: "folder") { images = true }
          Button("Paste Picture", systemImage: "doc.on.clipboard") { pastePicture() }
          Button("Project File", systemImage: "doc") { chooseFile() }
        } label: {
          Label("Add file or picture", systemImage: "plus").labelStyle(.iconOnly)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        // A shortcut inside a closed menu does not fire, so it has its own invisible button.
        .background {
          Button("Choose a project file") { chooseFile() }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .opacity(0).accessibilityHidden(true)
        }
        Menu {
          ForEach(Behavior.allCases, id: \.self) { mode in
            Toggle(
              isOn: Binding(get: { chat.data.mode == mode }, set: { _ in chat.data.mode = mode })
            ) {
              Text(mode.title)
              Text(mode.hint)
              Image(systemName: mode.symbol)
            }
          }
        } label: {
          ViewThatFits(in: .horizontal) {
            Label(chat.data.mode.title, systemImage: chat.data.mode.symbol).fixedSize()
            Image(systemName: chat.data.mode.symbol).frame(width: 44)
          }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }.accessibilityLabel("What the AI should do: " + chat.data.mode.title)
          .disabled(scanning)
        if choices.count > 1 {
          Menu {
            ForEach(choices.indices, id: \.self) { index in
              let item = choices[index]
              Toggle(
                item.name,
                isOn: Binding(
                  get: { model == item },
                  set: { _ in
                    chat.data.provider = item
                    space.persist()
                  }))
            }
          } label: {
            Label("AI model", systemImage: "cpu").labelStyle(.iconOnly).frame(width: 44, height: 44)
              .contentShape(Rectangle())
          }
        }
        Spacer(minLength: 0)
        Button(
          space.current == nil ? "Send" : "Add to Up Next",
          systemImage: space.current == nil ? "arrow.up" : "text.badge.plus"
        ) { send() }
        .labelStyle(.iconOnly).fontWeight(.semibold)
        .buttonStyle(.borderedProminent).buttonBorderShape(.circle).controlSize(.large)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(!sendable || scanning)
      }.dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }.padding(12).glassEffect(.regular, in: .rect(cornerRadius: 26))
  }
}

private struct PictureThumbnail: View {
  let url: URL
  let side: CGFloat
  @State private var image: UIImage?
  var body: some View {
    Group {
      if let image {
        Image(uiImage: image).resizable().scaledToFill()
      } else {
        Image(systemName: "photo").foregroundStyle(.secondary)
      }
    }
    .frame(width: side, height: side).background(.fill.tertiary)
    .clipShape(.rect(cornerRadius: 12))
    .accessibilityElement().accessibilityLabel("Attached picture")
    .task(id: url) {
      image = await UIImage(contentsOfFile: url.path)?.byPreparingForDisplay()
    }
  }
}
