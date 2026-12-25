import SwiftUI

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
  let review: (UUID?) -> Void
  @State private var transfer: Provider?
  @State private var follow = true
  @State private var picker = false
  @State private var fileSearch = ""
  @FocusState private var typing: Bool
  private var model: Provider { chat.data.provider ?? provider }
  private var mine: Bool { space.current?.chat == chat.id }
  private var mention: String? {
    let token =
      chat.data.draft.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace).last
      ?? ""
    return token.first == "@" ? String(token.dropFirst()) : nil
  }
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(chat.data.title).font(.headline).lineLimit(1)
        Spacer()
        Button("New chat", systemImage: "square.and.pencil") { select(space.newChat().id) }
          .labelStyle(.iconOnly)
      }.padding(.horizontal, 18).padding(.vertical, 12)
      if chat.data.entries.isEmpty && !mine { welcome } else { transcript }
      if let paused = space.paused {
        Button {
          if space.conflicts.isEmpty {
            queue = true
          } else {
            review(space.history.first(where: \.pending)?.run)
          }
        } label: {
          Label(paused, systemImage: "exclamationmark.triangle").font(.callout).lineLimit(3)
        }.padding(8)
      } else if space.current != nil {
        HStack {
          ProgressView().controlSize(.small)
          Button(mine ? space.activity : "Working in " + space.owner.data.title) { queue = true }
            .lineLimit(1)
          Spacer()
          Button("Stop", systemImage: "stop.circle.fill", role: .destructive) {
            space.job?.cancel()
          }
        }.font(.caption).padding(.horizontal, 18)
      }
      composer
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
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
        "Share context with a different provider?",
        isPresented: Binding(get: { transfer != nil }, set: { if !$0 { transfer = nil } }),
        titleVisibility: .visible, presenting: transfer
      ) { destination in
        Button("Share and submit") {
          _ = space.enqueue(chat, provider: destination, confirmed: true)
        }
        Button("Cancel", role: .cancel) {}
      } message: { destination in
        Text(
          "\(destination.name) at \(destination.address) will receive recent messages, your prompt, attachments and requested project files."
        )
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

  var welcome: some View {
    ScrollView {
      VStack(spacing: 15) {
        Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(Color.ink)
        Text("What are we building?").font(.title2.bold())
        Text(space.title).font(.callout).foregroundStyle(.secondary)
        ForEach([Behavior.ask, .plan, .review], id: \.self) { mode in
          let title =
            mode == .ask
            ? "Explain this project"
            : mode == .plan ? "Plan a new feature" : "Review the code for bugs"
          Button {
            chat.data.mode = mode
            chat.data.draft = title
            typing = true
          } label: {
            HStack {
              Image(
                systemName: mode == .ask
                  ? "text.book.closed" : mode == .plan ? "checklist" : "magnifyingglass"
              )
              .foregroundStyle(Color.ink).frame(width: 22)
              Text(title)
              Spacer()
              Image(systemName: "arrow.up.left").foregroundStyle(.secondary)
            }.font(.subheadline).padding(13).background(Color.surface, in: .rect(cornerRadius: 14))
          }.buttonStyle(.plain)
        }
      }.padding().frame(maxWidth: 380).frame(maxWidth: .infinity)
    }.defaultScrollAnchor(.center, for: .alignment)
  }
  var transcript: some View {
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 20) {
          ForEach(Bubble.group(chat.data.entries)) { block in
            if block.events.isEmpty {
              message(block.message)
            } else {
              DisclosureGroup {
                ForEach(block.events.indices, id: \.self) { i in
                  Text(block.events[i]).frame(maxWidth: .infinity, alignment: .leading).padding(
                    .vertical, 2)
                }
              } label: {
                Label(
                  (block.events.count == 1 ? "1 step" : "\(block.events.count) steps") + " · "
                    + (block.events.last ?? ""), systemImage: "terminal"
                ).lineLimit(2)
              }
              .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
          }
          if mine && !space.partial.isEmpty {
            Text(verbatim: space.partial).textSelection(.enabled)
          }
          Color.clear.frame(height: 1).id("latest")
        }.padding(.horizontal, 20).padding(.vertical, 12).frame(maxWidth: 780).frame(
          maxWidth: .infinity)
      }.defaultScrollAnchor(.bottom, for: .initialOffset)
        .onScrollGeometryChange(for: Bool.self) { geo in
          geo.contentSize.height - geo.visibleRect.maxY < 80
        } action: { _, near in
          follow = near
        }
        .onChange(of: chat.data.entries.count) { _, _ in
          if follow { reader.scrollTo("latest", anchor: .bottom) }
        }
        .onChange(of: space.partial) { _, _ in
          if mine && follow { reader.scrollTo("latest", anchor: .bottom) }
        }
        .overlay(alignment: .bottom) {
          if !follow {
            Button("Jump to latest", systemImage: "arrow.down") {
              follow = true
              reader.scrollTo("latest", anchor: .bottom)
            }
            .font(.caption).buttonStyle(.borderedProminent).clipShape(Capsule())
          }
        }
    }
  }
  func message(_ entry: Entry) -> some View {
    VStack(alignment: entry.role == "user" ? .trailing : .leading, spacing: 6) {
      if entry.role == "user" {
        ForEach(entry.attachments ?? []) { Text($0.label).font(.caption.monospaced()) }
        Text(verbatim: entry.text).textSelection(.enabled).padding(13).background(
          Color.ink.opacity(0.10), in: .rect(cornerRadius: 16))
      } else {
        AgentReply(source: entry.text).equatable().textSelection(.enabled)
      }
      HStack(spacing: 14) {
        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = entry.text }
          .labelStyle(.iconOnly)
        Button(
          entry.role == "user" ? "Edit in branch" : "Regenerate in branch",
          systemImage: "arrow.triangle.branch"
        ) {
          let branch = space.branch(chat, from: entry)
          select(branch.id)
          if entry.role != "user" { submit(branch) }
        }.labelStyle(.iconOnly)
        if entry.role == "assistant", entry.mode == .plan {
          Button("Implement plan") {
            chat.data.mode = .agent
            chat.data.draft = "Implement this plan:\n" + entry.text
            submit(chat)
          }.disabled(!chat.data.draft.isEmpty)
        }
        if let run = entry.run, entry.role == "assistant",
          space.history.contains(where: { $0.run == run })
        {
          Button("Review changes") { review(run) }
        }
      }.font(.caption).foregroundStyle(.secondary).buttonStyle(.plain)
    }.frame(maxWidth: .infinity, alignment: entry.role == "user" ? .trailing : .leading)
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
  func submit(_ target: Conversation) {
    let value = target.data.provider ?? provider
    if !value.custom && value.key().isEmpty {
      settings = true
      return
    }
    if space.needsConsent(target, value) {
      if target === chat {
        transfer = value
      } else {
        space.error = "The branch uses a different provider. Review its draft and send to confirm."
      }
      return
    }
    if space.enqueue(target, provider: value) { follow = true }
  }
  func send() {
    if let path = mention, space.files.contains(path) { attach(path) }
    if let mode = Behavior.allCases.first(where: {
      chat.data.draft.lowercased().hasPrefix("/" + $0.rawValue.lowercased() + " ")
    }) {
      chat.data.mode = mode
      chat.data.draft.removeFirst(mode.rawValue.count + 2)
    }
    submit(chat)
  }
  var composer: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let mention {
        ForEach(Array(matches(mention).prefix(4)), id: \.self) { path in
          Button(path) { attach(path) }.font(.caption).lineLimit(1)
        }
      }
      if chat.data.draft.hasPrefix("/") {
        ForEach(
          Behavior.allCases.filter {
            ("/" + $0.rawValue.lowercased()).hasPrefix(chat.data.draft.lowercased())
          }, id: \.self
        ) { mode in
          Button("/" + mode.rawValue.lowercased()) {
            chat.data.mode = mode
            chat.data.draft = ""
          }
        }
      }
      if !chat.data.attachments.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack {
            ForEach(chat.data.attachments) { file in
              Button(file.label, systemImage: "xmark.circle") {
                chat.data.attachments.removeAll { $0.id == file.id }
                space.persist()
              }.font(.caption).buttonStyle(.bordered)
            }
          }
        }
      }
      TextField("Ask, type @ for files or / for actions", text: $chat.data.draft, axis: .vertical)
        .focused($typing).lineLimit(2...7).textFieldStyle(.plain)
      HStack(spacing: 10) {
        Button("Add file", systemImage: "plus.circle") {
          fileSearch = ""
          picker = true
        }.labelStyle(.iconOnly).keyboardShortcut("i", modifiers: [.command, .shift])
        Picker("Behavior", selection: $chat.data.mode) {
          ForEach(Behavior.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.menu).fixedSize()
        Menu {
          Button(Provider.flash) {
            chat.data.provider = Provider()
            space.persist()
          }
          if provider.custom {
            Button(provider.name) {
              chat.data.provider = provider
              space.persist()
            }
          }
          Button("Configure model…") { settings = true }
        } label: {
          HStack(spacing: 3) {
            Text(model.name).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.down").font(.caption2)
          }
        }.foregroundStyle(.secondary)
        Spacer(minLength: 0)
        Button(
          "Send", systemImage: space.current == nil ? "arrow.up.circle.fill" : "text.badge.plus"
        ) { send() }
        .font(.title).labelStyle(.iconOnly).keyboardShortcut(.return, modifiers: .command)
        .disabled(chat.data.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }.font(.subheadline)
    }.padding(14).background(.background, in: .rect(cornerRadius: 21))
      .overlay(RoundedRectangle(cornerRadius: 21).stroke(.quaternary))
      .shadow(color: .black.opacity(0.06), radius: 9, y: 3).padding(14).frame(maxWidth: 800)
  }
}
