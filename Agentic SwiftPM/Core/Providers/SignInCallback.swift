import Foundation
import Network

/// Receives the browser's answer. OpenAI sends it to this device's own loopback address,
/// so nothing else on the network can reach it.
final class Callback {
  private var handle: (([String: String]) async -> URL?)?
  private var work: Task<String, Never>?
  private var listener: NWListener?
  private var port: UInt16 = 0
  private var state = ""

  var address: String { "http://127.0.0.1:\(port)/auth/callback" }

  /// `handle` gets the answer while the browser waits. It returns the page to show next,
  /// or nil to go back to the app.
  func start(state: String, handle: @escaping ([String: String]) async -> URL?) async throws
    -> String
  {
    self.handle = handle
    expect(state)
    for choice: UInt16 in [1455, 1457, 1459] {
      port = choice
      if await listen() { return address }
    }
    throw Issue("Couldn't start the sign-in. Close other apps that use ChatGPT and try again.")
  }
  func expect(_ state: String) {
    self.state = state
    work = nil
  }
  /// Leaving the app, for example to fetch a login code, can close the port.
  func resume() async {
    guard listener != nil, work == nil else { return }
    for _ in 0..<5 {
      if await listen() { return }
      try? await Task.sleep(for: .milliseconds(200))
    }
  }
  func stop() {
    listener?.cancel()
    listener = nil
    work?.cancel()
    handle = nil
  }

  private func listen() async -> Bool {
    listener?.cancel()
    let options = NWParameters.tcp
    options.allowLocalEndpointReuse = true
    options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .init(rawValue: port)!)
    guard let next = try? NWListener(using: options) else { return false }
    listener = next
    next.newConnectionHandler = { [weak self] connection in
      MainActor.assumeIsolated {
        guard let self else { return connection.cancel() }
        connection.start(queue: .main)
        self.receive(connection, Data())
      }
    }
    return await withCheckedContinuation { done in
      var waiting = true
      next.stateUpdateHandler = { state in
        MainActor.assumeIsolated {
          guard waiting else { return }
          switch state {
          case .ready:
            waiting = false
            done.resume(returning: true)
          case .failed, .waiting, .cancelled:
            waiting = false
            next.cancel()
            done.resume(returning: false)
          default: break
          }
        }
      }
      next.start(queue: .main)
    }
  }

  private func receive(_ connection: NWConnection, _ earlier: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) {
      [weak self] data, _, ended, error in
      MainActor.assumeIsolated {
        let request = earlier + (data ?? Data())
        if let end = request.range(of: Data("\r\n\r\n".utf8)), let self {
          let work = self.accept(String(decoding: request[..<end.lowerBound], as: UTF8.self))
          Task {
            var reply = "404 Not Found"
            if let work { reply = "302 Found\r\nLocation: " + (await work.value) }
            connection.send(
              content: Data(
                "HTTP/1.1 \(reply)\r\nContent-Length: 0\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                  .utf8),
              completion: .contentProcessed { _ in connection.cancel() })
          }
        } else if ended || error != nil || request.count > 65536 || self == nil {
          connection.cancel()
        } else {
          self?.receive(connection, request)
        }
      }
    }
  }
  /// Other pages could also call this address, so only this attempt's answer counts.
  private func accept(_ request: String) -> Task<String, Never>? {
    let line = request.prefix { $0 != "\r\n" }.split(separator: " ")
    guard line.count == 3, line[0] == "GET",
      let url = URLComponents(string: "http://127.0.0.1" + line[1]), url.path == "/auth/callback",
      let query = url.percentEncodedQuery
    else { return nil }
    var fields = [String: String]()
    // OpenAI writes the spaces in `scope` as plus signs.
    for item in URLComponents(
      string: "?" + query.replacingOccurrences(of: "+", with: "%20"))?.queryItems ?? []
    {
      fields[item.name] = item.value
    }
    guard fields["state"] == state, let handle else { return nil }
    // A code works once, so a repeated request waits for the same result.
    if let work { return work }
    let answer = fields
    let next = Task {
      await handle(answer)?.absoluteString ?? ChatGPT.returnScheme + "://signed-in"
    }
    work = next
    return next
  }
}
