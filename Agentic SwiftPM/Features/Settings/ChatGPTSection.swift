import AuthenticationServices
import SwiftUI

/// Settings for a student's own ChatGPT account.
struct ChatGPTSection: View {
  @Binding var model: String
  @Binding var busy: Bool
  @State private var callback = Callback()
  @State private var problem: String?
  @State private var left = false
  @Environment(\.webAuthenticationSession) private var browser
  @Environment(\.scenePhase) private var phase
  private var account: ChatGPT { .shared }

  var body: some View {
    Section {
      if account.signedIn {
        LabeledContent("Signed in", value: account.email ?? "ChatGPT")
        if account.models.isEmpty {
          if problem == nil {
            HStack {
              Text("Loading models…").foregroundStyle(.secondary)
              Spacer()
              ProgressView()
            }
          } else {
            Button("Load Models Again") { Task { await load() } }
          }
        } else {
          Picker("Model", selection: $model) {
            ForEach(account.models) { Text($0.name).tag($0.id) }
          }
        }
        Button("Sign Out", role: .destructive) {
          problem = nil
          Task { await account.signOut() }
        }
      } else {
        Button {
          signIn()
        } label: {
          Label("Sign In with ChatGPT", systemImage: "person.crop.circle")
        }
      }
      if let problem {
        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
      }
    } header: {
      Text("ChatGPT account")
    } footer: {
      Text(
        "Uses your own ChatGPT Go, Plus, Pro or Business plan and its limits. ChatGPT is for ages 13 and over, and under 18 you need a parent's permission. Sign out when you finish on a shared iPad."
      )
    }
    .task(id: account.signedIn) { if account.signedIn { await load() } }
    .onChange(of: phase) { _, now in
      if now == .background { left = true }
      if now == .active && left {
        left = false
        Task { await callback.resume() }
      }
    }
  }

  private func signIn() {
    problem = nil
    busy = true
    Task {
      defer { busy = false }
      do {
        try await account.signIn(callback: callback) { url in
          // Ephemeral, so a shared iPad doesn't stay signed in to ChatGPT in the browser.
          _ = try await browser.authenticate(
            using: url, callback: .customScheme(ChatGPT.returnScheme),
            preferredBrowserSession: .ephemeral, additionalHeaderFields: [:])
        }
      } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
      } catch is CancellationError {
      } catch {
        problem = error.localizedDescription
      }
    }
  }
  private func load() async {
    problem = nil
    do {
      try await account.loadModels()
      if !account.models.contains(where: { $0.id == model }) {
        model = account.models.first?.id ?? ""
      }
    } catch is CancellationError {
    } catch {
      problem = error.localizedDescription
    }
  }
}
