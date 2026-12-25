import SwiftUI

@main struct MyApp: App {
  @State private var library: Library
  init() {
    let library = Library()
    Background(library).install()
    _library = State(initialValue: library)
  }
  var body: some Scene {
    WindowGroup {
      ContentView().environment(library)
    }
  }
}
