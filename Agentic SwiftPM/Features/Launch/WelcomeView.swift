import SwiftUI

struct WelcomeView: View {
  let done: (Bool) -> Void
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        Text("Make apps with AI").font(.largeTitle.bold()).frame(maxWidth: .infinity)
          .multilineTextAlignment(.center).padding(.top, 48)
        point(
          "hammer", "Say what you want",
          "The AI changes your project, then explains how the code works. You can undo any change.")
        point(
          "paperplane", "Know what you share",
          "Apple On-Device keeps your work here. Online services can receive messages and code. Leave out your full name, address, school and passwords. AI can be wrong, so check what it says."
        )
        point(
          "apple.intelligence", "Start with Apple On-Device",
          "On supported devices, Apple Intelligence works offline without a key. Choose another service in Settings or keep editing without AI."
        )
      }.padding(.horizontal, 24).padding(.bottom).frame(maxWidth: 520).frame(maxWidth: .infinity)
    }
    .safeAreaBar(edge: .bottom) {
      VStack(spacing: 12) {
        Button { done(false) } label: { Text("Get Started").frame(maxWidth: .infinity) }
          .buttonStyle(.glassProminent)
        Button { done(true) } label: { Text("Choose an AI Service").frame(maxWidth: .infinity) }
          .buttonStyle(.glass)
      }.controlSize(.large).padding(.horizontal, 24).padding(.vertical).frame(maxWidth: 520)
    }
    .interactiveDismissDisabled()
  }
  func point(_ symbol: String, _ title: String, _ text: String) -> some View {
    HStack(alignment: .top, spacing: 16) {
      Image(systemName: symbol).font(.title).foregroundStyle(.tint).frame(width: 40)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.headline)
        Text(text).foregroundStyle(.secondary)
      }
    }.accessibilityElement(children: .combine)
  }
}
