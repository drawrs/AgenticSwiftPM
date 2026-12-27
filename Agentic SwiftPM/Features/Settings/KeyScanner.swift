import AVFoundation
import SwiftUI
import Vision
import VisionKit

/// Reads an AI key from a QR code, so a teacher can hand out keys on paper or a screen.
struct KeyScanner: View {
  let found: (String) -> Void
  @State private var ready = false
  @State private var denied = false
  @State private var problem: String?
  @State private var hint = "Point the camera at the QR code with your key."
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL

  var body: some View {
    NavigationStack {
      Group {
        if let problem {
          ContentUnavailableView {
            Label("Can't Scan", systemImage: "qrcode.viewfinder")
          } description: {
            Text(problem)
          } actions: {
            if denied, let settings = URL(string: UIApplication.openSettingsURLString) {
              Button("Open Settings") { openURL(settings) }
            }
          }
        } else if ready {
          CodeCamera(read: read) { problem = $0 }
            .ignoresSafeArea(edges: .bottom)
            .safeAreaInset(edge: .bottom) {
              Text(hint).multilineTextAlignment(.center)
                .padding(.horizontal, 20).padding(.vertical, 12)
                .glassEffect().padding()
            }
        } else {
          ProgressView()
        }
      }
      .navigationTitle("Scan Your Key").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
      }
    }
    .task {
      guard DataScannerViewController.isSupported else {
        problem = "This device can't scan codes. Paste or type your key instead."
        return
      }
      if await AVCaptureDevice.requestAccess(for: .video) {
        ready = true
      } else {
        denied = true
        problem = "Allow the camera in Settings, or paste your key instead."
      }
    }
  }

  private func read(_ text: String) {
    guard let key = Provider.scannedKey(text) else {
      hint = "That code isn't an AI key. Try another one."
      return
    }
    found(key)
    dismiss()
  }
}

private struct CodeCamera: UIViewControllerRepresentable {
  let read: (String) -> Void
  let fail: (String) -> Void

  final class Coordinator: NSObject, DataScannerViewControllerDelegate {
    var view: CodeCamera
    init(_ view: CodeCamera) { self.view = view }

    func dataScanner(
      _ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
      allItems: [RecognizedItem]
    ) {
      for case .barcode(let code) in items {
        if let text = code.payloadStringValue { view.read(text) }
      }
    }

    func dataScanner(
      _ scanner: DataScannerViewController,
      becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
    ) { failed() }

    func failed() { view.fail("The camera isn't available right now. Try again, or paste your key.") }
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeUIViewController(context: Context) -> DataScannerViewController {
    let scanner = DataScannerViewController(
      recognizedDataTypes: [.barcode(symbologies: [.qr])], recognizesMultipleItems: false,
      isHighlightingEnabled: true)
    scanner.delegate = context.coordinator
    let coordinator = context.coordinator
    // Start after SwiftUI has put the camera on screen.
    Task {
      do { try scanner.startScanning() } catch { coordinator.failed() }
    }
    return scanner
  }

  func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
    context.coordinator.view = self
  }

  static func dismantleUIViewController(
    _ scanner: DataScannerViewController, coordinator: Coordinator
  ) { scanner.stopScanning() }
}
