import SwiftUI
import UniformTypeIdentifiers

struct SkillsView: View {
  @Environment(Library.self) private var library
  @State private var link = ""
  @State private var picker = false
  @State private var preview: SkillImport?
  @State private var job: Task<Void, Never>?
  @State private var failure: String?
  @State private var removing: InstalledSkill?

  var body: some View {
    List {
      Section {
        TextField("Public GitHub link", text: $link)
          .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
        Button("Preview GitHub link", systemImage: "link") {
          let input = link
          load { try await SkillImport.github(input) }
        }.disabled(link.isEmpty)
        Button("Choose Markdown or ZIP", systemImage: "folder") { picker = true }
      } header: {
        Text("Install skills")
      } footer: {
        Text(
          "Skills work across all projects. Install only sources you trust. Your AI provider can receive shortlisted names and descriptions, active instructions and requested references."
        )
      }.disabled(job != nil || library.skills.issue != nil)
      if let job {
        HStack {
          ProgressView()
          Text("Reading skills…")
          Spacer()
          Button("Cancel") { job.cancel() }
        }
      }
      if let message = failure ?? library.skills.issue {
        Text(message).foregroundStyle(.red)
      }
      Section {
        if library.skills.items.isEmpty {
          ContentUnavailableView(
            "No skills installed", systemImage: "sparkles",
            description: Text("Import a skill here, then pin it from the + menu in chat."))
        }
        ForEach(library.skills.items) { skill in
          NavigationLink {
            SkillDetails(skill: skill, store: library.skills)
          } label: {
            VStack(alignment: .leading) {
              Text(skill.name).font(.headline)
              Text(skill.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
            }
          }.swipeActions {
            Button("Remove", role: .destructive) { removing = skill }
          }
        }
      } header: {
        Text("Installed · \(library.skills.items.count)")
      }
    }
    .navigationTitle("Skills")
    .fileImporter(
      isPresented: $picker,
      allowedContentTypes: [UTType(filenameExtension: "md") ?? .plainText, .zip]
    ) { result in
      do {
        let url = try result.get()
        load { try await SkillImport.local(url) }
      } catch { failure = error.localizedDescription }
    }
    .sheet(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
      if let preview { SkillPreview(preview: preview, store: library.skills) }
    }
    .alert(
      "Remove skill from every project?",
      isPresented: Binding(
        get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
    ) { item in
      Button("Remove", role: .destructive) {
        do {
          try library.skills.remove(item)
          for space in library.opened {
            for chat in space.chats { chat.data.skillPins?.removeAll { $0 == item.id } }
            space.persist()
          }
        } catch { failure = error.localizedDescription }
      }
      Button("Cancel", role: .cancel) {}
    } message: { item in
      Text(
        "This unpins \(item.name) from every chat. Pending requests using it will need to be sent again."
      )
    }
    .onDisappear { job?.cancel() }
  }

  private func load(_ action: @escaping () async throws -> SkillImport) {
    failure = nil
    job = Task {
      defer { job = nil }
      do {
        let result = try await action()
        if !Task.isCancelled { preview = result }
      } catch {
        if !Task.isCancelled { failure = error.localizedDescription }
      }
    }
  }
}

private struct SkillDetails: View {
  let skill: InstalledSkill
  let store: SkillStore
  var body: some View {
    List {
      Section("Description") { Text(skill.summary) }
      Section("Source") {
        Text(skill.source)
        Text(skill.path)
      }
      if let content = try? store.content(skill) {
        Section("Instructions") { Text(verbatim: content.instructions).textSelection(.enabled) }
        if !content.resources.isEmpty {
          Section("Supporting files") {
            ForEach(content.resources, id: \.self) { Text($0) }
          }
        }
      } else {
        Text("Cannot read this skill.")
      }
    }.navigationTitle(skill.name)
  }
}

private struct SkillPreview: View {
  @State var preview: SkillImport
  let store: SkillStore
  @Environment(\.dismiss) private var dismiss
  @State private var browse = false
  @State private var failure: String?
  var body: some View {
    let visible = preview.drafts.indices.filter {
      browse || preview.drafts[$0].standard || preview.drafts.count == 1
    }
    let selected = visible.filter {
      preview.drafts[$0].selected && preview.drafts[$0].conflict != .skip
    }
    NavigationStack {
      List {
        if preview.drafts.count > 1 {
          Section {
            if preview.drafts.contains(where: { !$0.standard }) {
              Toggle("Show Other Markdown Files", isOn: $browse)
            }
            if !visible.isEmpty {
              let all = visible.allSatisfy { preview.drafts[$0].selected }
              Button(all ? "Deselect All" : "Select All") {
                for i in visible { preview.drafts[i].selected = !all }
              }
            }
          }
        }
        if visible.isEmpty {
          Text("No SKILL.md found. Show other Markdown files to choose instructions.")
        }
        ForEach(visible, id: \.self) { i in
          SkillRow(
            draft: $preview.drafts[i], store: store, resources: preview.resources(preview.drafts[i])
          )
        }
      }
      .navigationTitle("Review skills")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Install (\(selected.count))") {
            do {
              var batch = preview
              batch.drafts = selected.map { preview.drafts[$0] }
              try store.install(batch)
              dismiss()
            } catch { failure = error.localizedDescription }
          }.disabled(selected.isEmpty)
        }
      }
      .alert(
        "Cannot install", isPresented: Binding(get: { failure != nil }, set: { _ in failure = nil })
      ) {
        Button("OK") {}
      } message: {
        Text(failure ?? "")
      }
    }
    .onAppear { if !preview.drafts.contains(where: \.standard) { browse = true } }
  }
}

private struct SkillRow: View {
  @Binding var draft: SkillDraft
  let store: SkillStore
  let resources: [String: Data]

  var body: some View {
    Section {
      Button {
        draft.selected.toggle()
      } label: {
        HStack {
          Image(systemName: draft.selected ? "checkmark.square.fill" : "square")
            .font(.title3).foregroundStyle(Color.accentColor)
          VStack(alignment: .leading) {
            Text(draft.name.isEmpty ? "Markdown skill" : draft.name).font(.headline)
              .foregroundStyle(.primary)
            if !draft.selected && !draft.summary.isEmpty {
              Text(draft.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
            }
            Text(draft.id).font(.caption).foregroundStyle(.secondary)
          }
        }
      }.buttonStyle(.plain).accessibilityValue(draft.selected ? "Selected" : "Not selected")
      if draft.selected {
        LabeledContent("Name") {
          TextField("Skill name", text: $draft.name).multilineTextAlignment(.trailing)
            .onChange(of: draft.name) { draft.conflict = .ask }
        }
        VStack(alignment: .leading, spacing: 6) {
          Text("Description").font(.caption).foregroundStyle(.secondary)
          TextField("Describe when to use this skill", text: $draft.summary, axis: .vertical)
        }
        if !draft.valid {
          Text("Required: name (1–100 characters), description (1–1024) and nonempty instructions.")
            .font(.caption)
        }
        DisclosureGroup("Instructions") { Text(verbatim: draft.body).textSelection(.enabled) }
        if !resources.isEmpty {
          DisclosureGroup("Supporting files (\(resources.count))") {
            ForEach(resources.keys.sorted(), id: \.self) { Text($0) }
          }
        }
        let missing = draft.linked.subtracting(resources.keys)
        if !missing.isEmpty {
          Label(
            "Missing files: " + missing.sorted().prefix(5).joined(separator: ", ")
              + ". Try the complete ZIP or GitHub folder.", systemImage: "exclamationmark.triangle")
        } else if resources.isEmpty
          && (draft.body.contains("references/") || draft.body.contains("assets/"))
        {
          Label(
            "Supporting files may be missing. Import the complete ZIP or GitHub folder.",
            systemImage: "exclamationmark.triangle")
        }
        if let other = store.existing(draft.name) {
          HStack(alignment: .top) {
            VStack(alignment: .leading) {
              Text("Installed").bold()
              Text(other.source)
              Text(other.path)
              Text(other.summary)
            }
            Divider()
            VStack(alignment: .leading) {
              Text("Incoming").bold()
              Text(draft.source)
              Text(draft.id)
              Text(draft.summary)
            }
          }.font(.caption)
          Picker("Already installed", selection: $draft.conflict) {
            ForEach(SkillDraft.Conflict.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
        }
      }
    }
  }
}
