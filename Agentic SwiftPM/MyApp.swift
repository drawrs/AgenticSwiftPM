import SwiftUI

@main struct MyApp: App {
  @State private var library = Library()
  var body: some Scene {
    WindowGroup {
      ContentView().environment(library)
    }
  }
}
