import SwiftUI

struct VersionsView: View {
  let space: Workspace
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase
  @State private var review: VersionReview?
  @State private var message = ""
  @State private var working = false
  @State private var failure: String?
  @State private var baseID = ""
  @State private var otherID = ""
  @State private var before = Sources()
  @State private var after = Sources()
  @State private var paths = [String]()
  @State private var restoring = false
  @State private var chosen = Set<String>()
  @State private var confirm = false

  var body: some View {
    NavigationStack {
      List {
        if let failure {
          Section { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        }
        if let review {
          if let notice = review.interruption {
            Section("Check your files") { Text(notice).foregroundStyle(.orange) }
          }
          if !restoring { savePanel(review) }
          comparison(review)
        }
      }
      .navigationTitle(restoring ? "Preview Restore" : "Versions")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(restoring ? "Cancel" : "Done") {
            if restoring { restoring = false; compare() } else { dismiss() }
          }
        }
        ToolbarItem(placement: .primaryAction) {
          if working { ProgressView() }
          else { Button("Refresh", systemImage: "arrow.clockwise") { reload() } }
        }
      }
      .disabled(working)
      .interactiveDismissDisabled(working)
      .onAppear { reload() }
      .onChange(of: phase) { _, phase in if phase == .active { reload() } }
      .confirmationDialog("Restore selected files?", isPresented: $confirm, titleVisibility: .visible) {
        Button("Restore \(chosen.count) files", role: .destructive) {
          guard let review, let target = review.history.first(where: { $0.id == baseID }) else { return }
          let selection = chosen
          reload { try await space.restore(review, target: target, selected: selection) }
        }
      } message: {
        Text("A safety version will be saved first. These files will change: \(chosen.sorted().joined(separator: ", "))")
      }
    }
  }

  @ViewBuilder private func savePanel(_ review: VersionReview) -> some View {
    Section {
      TextField("Version name, e.g. Counter works", text: $message)
      Button(review.history.isEmpty ? "Save First Version" : "Save All Changes",
        systemImage: "plus.circle.fill") {
        let title = message
        reload {
          try await space.commitVersion(review, message: title)
          message = ""
        }
      }
      .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        (!review.history.isEmpty && review.interruption == nil &&
          (baseID != review.history.first?.id || !otherID.isEmpty || paths.isEmpty)))
      if !review.scan.excluded.isEmpty {
        DisclosureGroup("Skipped items (\(review.scan.excluded.count))") {
          ForEach(review.scan.excluded.sorted(), id: \.self) { Text($0).font(.caption) }
        }
      }
    } header: {
      Text("\(space.title) · \(review.scan.files.count) text files")
    } footer: {
      Text("Saved on this device only. Includes UTF-8 text up to 1 MB per file. Skips hidden, sensitive and build paths, links and unsupported assets.")
    }
  }

  private func options(_ review: VersionReview) -> some View {
    ForEach(review.history) { version in
      Text("\(version.message) · \(version.date.formatted()) · \(version.id.prefix(7))").tag(version.id)
    }
  }

  @ViewBuilder private func comparison(_ review: VersionReview) -> some View {
    if let latest = review.history.first {
      if restoring {
        Section {
          Text("Restore from “\(review.history.first { $0.id == baseID }?.message ?? "")”")
          Button(chosen.count == paths.count ? "Deselect All" : "Select All") {
            chosen = chosen.count == paths.count ? [] : Set(paths)
          }
          Button("Restore Selected…", role: .destructive) { confirm = true }.disabled(chosen.isEmpty)
        }
      } else {
        Section {
          DisclosureGroup("Saved versions (\(review.history.count))") {
            ForEach(review.history) { version in
              Button {
                baseID = version.id
                otherID = ""
              } label: {
                VStack(alignment: .leading, spacing: 4) {
                  Text(version.message).font(.headline)
                  Text("\(version.date.formatted()) · \(version.id.prefix(7))")
                    .font(.caption).foregroundStyle(.secondary)
                }
              }
            }
          }
        } footer: {
          Text("Choose a version to compare it with your current files.")
        }
        Section("Compare") {
          Picker("From", selection: $baseID) { options(review) }
            .onChange(of: baseID) { compare() }
          Picker("To", selection: $otherID) {
            Text("Current files").tag("")
            options(review)
          }.onChange(of: otherID) { compare() }
          if !otherID.isEmpty || baseID != latest.id {
            Button("Show Changes Since Last Save") { reload() }
          }
          if otherID.isEmpty && !paths.isEmpty {
            Button("Preview Restore…", systemImage: "arrow.uturn.backward") {
              restoring = true
              chosen = []
              swap(&before, &after)
            }
          }
        }
      }
    }
    Section(restoring ? "Changes to apply" : review.history.isEmpty ? "First version" : "Changes") {
      if paths.isEmpty && !working { Text("No changes").foregroundStyle(.secondary) }
      ForEach(paths, id: \.self) { path in
        HStack {
          if restoring {
            Button {
              if !chosen.insert(path).inserted { chosen.remove(path) }
            } label: {
              Image(systemName: chosen.contains(path) ? "checkmark.circle.fill" : "circle")
                .font(.title2)
            }.buttonStyle(.borderless).accessibilityLabel("Select \(path)")
              .accessibilityValue(chosen.contains(path) ? "Selected" : "Unselected")
          }
          DisclosureGroup {
            DiffText(before: before[path], after: after[path])
          } label: {
            VStack(alignment: .leading, spacing: 4) {
              Text(path).font(.callout.monospaced())
              if before[path] == nil { Text("Added").foregroundStyle(.green) }
              else if after[path] == nil { Text("Deleted").foregroundStyle(.red) }
              else { Text("Modified").foregroundStyle(.secondary) }
            }
          }
        }
      }
    }
  }

  private func reload(action: (() async throws -> Void)? = nil) {
    guard !working else { return }
    working = true
    failure = nil
    restoring = false
    confirm = false
    review = nil
    paths = []
    Task {
      do { try await action?() } catch { failure = error.localizedDescription }
      do {
        let result = try await space.versionReview()
        baseID = result.history.first?.id ?? ""
        otherID = ""
        review = result
        working = false
        compare()
      } catch {
        failure = [failure, error.localizedDescription].compactMap { $0 }.joined(separator: "\n")
        working = false
      }
    }
  }

  private func compare() {
    guard !working, let review else { return }
    let from = review.history.first { $0.id == baseID }
    let to = review.history.first { $0.id == otherID }
    let store = space.disk.versions
    working = true
    paths = []
    Task {
      defer { working = false }
      do {
        let result = try await Task.detached {
          let old = try from.map(store.sources) ?? [:]
          let new = try to.map(store.sources) ?? review.scan.files
          return (old, new, new.differences(from: old))
        }.value
        (before, after, paths) = result
      } catch { failure = error.localizedDescription }
    }
  }
}
