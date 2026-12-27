import SwiftUI

// Only used if the launcher opens a document without going through ProjectBrowser.
struct BrowserSelection: View {
  let url: URL
  let open: (URL) -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    ProgressView("Opening…")
      .onAppear {
        open(url)
        dismiss()
      }
  }
}

// SwiftUI doesn't expose the launcher's creation switch, selection, or revealDocument.
// Scope the UIKit bridge to this window's launch background.
final class ProjectBrowser: NSObject, UIDocumentBrowserViewControllerDelegate {
  weak var controller: UIDocumentBrowserViewController?
  var open: ((URL) -> Void)?

  // Take the selection here so the launcher doesn't open its own document for it. Dismissing that
  // document while it opens leaves its title bar behind, or crashes in UIKit.
  func documentBrowser(
    _ controller: UIDocumentBrowserViewController, didPickDocumentsAt urls: [URL]
  ) {
    if let url = urls.first { open?(url) }
  }

  func register(_ url: URL) {
    // Report a local creation to Files without importing a second copy.
    controller?.revealDocument(at: url, importIfNeeded: false, completion: nil)
  }
}

struct ProjectBrowserConfiguration: UIViewControllerRepresentable {
  let browser: ProjectBrowser
  let open: (URL) -> Void

  final class Controller: UIViewController {
    var browser: ProjectBrowser?
    private var watch: NSKeyValueObservation?

    // LaunchTitle has the buttons. Without actions of its own, SwiftUI adds a Create Document
    // button, and adds it again whenever it updates the launcher.
    private func removeDefaultAction(_ options: UIDocumentViewController.LaunchOptions) {
      watch = options.observe(\.primaryAction, options: .initial) { options, _ in
        // Wait for the launcher to finish its own update, or its button stays on screen.
        Task { @MainActor in
          if options.primaryAction != nil { options.primaryAction = nil }
        }
      }
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      var ancestor = parent
      while let controller = ancestor {
        if let document = controller as? UIDocumentViewController {
          let files = document.launchOptions.browserViewController
          // The generic Create Document tile produces an empty file, not a package.
          files.allowsDocumentCreation = false
          removeDefaultAction(document.launchOptions)
          browser?.controller = files
          files.delegate = browser
          return
        }
        ancestor = controller.parent
      }
    }
  }

  func makeUIViewController(context: Context) -> Controller {
    let controller = Controller()
    controller.browser = browser
    return controller
  }

  func updateUIViewController(_ controller: Controller, context: Context) { browser.open = open }
}
