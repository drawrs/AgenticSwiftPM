import CryptoKit
import Foundation
import zlib

nonisolated struct Version: Identifiable, Sendable {
  let id: String
  let message: String
  let date: Date
  let tree: String
}

typealias Sources = [String: String]

// Private bare Git repository. Only loose objects and one branch are needed.
// Project serializes access. Publishing the branch is the last atomic write.
nonisolated struct VersionStore: Sendable {
  let root: URL
  private var branch: URL { root.appendingPathComponent("refs/heads/main") }
  private let invalid = Issue("Cannot verify local history. Check the project before continuing.")
  private let maxSize = 2_000_000

  private func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  private func objectURL(_ id: String) throws -> URL {
    guard id.utf8.count == 40, id.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { throw invalid }
    return root.appendingPathComponent("objects/\(id.prefix(2))/\(id.dropFirst(2))")
  }

  private func write(_ data: Data, _ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
  }

  private func put(_ kind: String, _ body: Data) throws -> Data {
    let raw = Data("\(kind) \(body.count)\0".utf8) + body
    guard raw.count <= maxSize else { throw Issue("Version metadata is too large.") }
    let digest = Data(Insecure.SHA1.hash(data: raw))
    let url = try objectURL(hex(digest))
    if !FileManager.default.fileExists(atPath: url.path) {
      var size = compressBound(UInt(raw.count))
      var buffer = [UInt8](repeating: 0, count: Int(size))
      let status = raw.withUnsafeBytes {
        compress(&buffer, &size, $0.bindMemory(to: UInt8.self).baseAddress, UInt(raw.count))
      }
      guard status == Z_OK else { throw Issue("Could not compress this version.") }
      try write(Data(buffer.prefix(Int(size))), url)
    }
    return digest
  }

  private func get(_ kind: String, _ id: String) throws -> Data {
    let compressed = try Data(contentsOf: objectURL(id))
    var capacity = 4096
    var raw = Data()
    while true {
      var size = UInt(capacity)
      var buffer = [UInt8](repeating: 0, count: capacity)
      let status = compressed.withUnsafeBytes {
        uncompress(&buffer, &size, $0.bindMemory(to: UInt8.self).baseAddress, UInt(compressed.count))
      }
      if status == Z_BUF_ERROR && capacity < maxSize {
        capacity = min(maxSize, capacity * 2)
        continue
      }
      guard status == Z_OK else { throw invalid }
      raw = Data(buffer.prefix(Int(size)))
      break
    }
    guard hex(Insecure.SHA1.hash(data: raw)) == id, let zero = raw.firstIndex(of: 0),
      raw.prefix(zero) == Data("\(kind) \(raw.count-zero-1)".utf8) else { throw invalid }
    return Data(raw.dropFirst(zero + 1))
  }

  private func tree(_ files: Sources) throws -> Data {
    var entries = [String: Data]()
    var folders = [String: Sources]()
    for (path, text) in files {
      if let slash = path.firstIndex(of: "/") {
        folders[String(path[..<slash]), default: [:]][String(path[path.index(after: slash)...])] = text
      } else {
        entries[path] = try put("blob", Data(text.utf8))
      }
    }
    for (name, children) in folders { entries[name + "/"] = try tree(children) }
    var body = Data()
    for name in entries.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
      let record = name.hasSuffix("/") ? "40000 \(name.dropLast())" : "100644 \(name)"
      body.append(contentsOf: record.utf8)
      body.append(0)
      body.append(entries[name]!)
    }
    return try put("tree", body)
  }

  func sources(_ version: Version) throws -> Sources {
    var result = Sources()
    func walk(_ id: String, _ prefix: String) throws {
      var bytes = try get("tree", id)[...]
      while !bytes.isEmpty {
        guard let zero = bytes.firstIndex(of: 0), bytes.endIndex - zero >= 21,
          let entry = String(data: bytes[..<zero], encoding: .utf8),
          let space = entry.firstIndex(of: " ") else { throw invalid }
        let name = String(entry[entry.index(after: space)...])
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { throw invalid }
        let child = hex(bytes[(zero+1)...(zero+20)])
        bytes = bytes.dropFirst(zero + 21 - bytes.startIndex)
        let path = prefix + name
        if entry.hasPrefix("40000 ") {
          try walk(child, path + "/")
        } else {
          guard entry.hasPrefix("100644 "), let text = String(data: try get("blob", child), encoding: .utf8)
          else { throw invalid }
          result[path] = text
        }
      }
    }
    try walk(version.tree, "")
    guard result["Package.swift"] != nil else { throw invalid }
    return result
  }

  func head() throws -> String? {
    var id: String
    do { id = try String(contentsOf: branch, encoding: .utf8).trimmingCharacters(in: .newlines) }
    catch CocoaError.fileReadNoSuchFile { return nil }
    _ = try objectURL(id)
    return id
  }

  func history() throws -> [Version] {
    guard var id = try head() else { return [] }
    var result = [Version]()
    while !id.isEmpty {
      guard let raw = String(data: try get("commit", id), encoding: .utf8),
        let separator = raw.range(of: "\n\n") else { throw invalid }
      let fields = raw[..<separator.lowerBound].split(separator: "\n")
      guard let first = fields.first, first.hasPrefix("tree "),
        let author = fields.first(where: { $0.hasPrefix("author ") }),
        let time = author.split(separator: " ").dropLast().last, let seconds = Double(time)
      else { throw invalid }
      result.append(Version(id: id, message: String(raw[separator.upperBound...].dropLast()),
        date: Date(timeIntervalSince1970: seconds), tree: String(first.dropFirst(5))))
      id = fields.first(where: { $0.hasPrefix("parent ") }).map { String($0.dropFirst(7)) } ?? ""
    }
    return result
  }

  @discardableResult func commit(_ files: Sources, _ message: String) throws -> Version {
    let parent = try head()
    let treeID = hex(try tree(files))
    let now = Int(Date().timeIntervalSince1970)
    let author = "Agentic SwiftPM <student@localhost> \(now) +0000"
    let link = parent.map { "parent \($0)\n" } ?? ""
    let body = "tree \(treeID)\n\(link)author \(author)\ncommitter \(author)\n\n\(message)\n"
    let id = hex(try put("commit", Data(body.utf8)))
    let version = Version(id: id, message: message, date: Date(timeIntervalSince1970: Double(now)), tree: treeID)
    // Verify reused objects too before relying on a recovery point.
    _ = try get("commit", id)
    _ = try sources(version)
    if parent == nil {
      try write(Data("ref: refs/heads/main\n".utf8), root.appendingPathComponent("HEAD"))
      try write(Data("[core]\n\tbare = true\n".utf8), root.appendingPathComponent("config"))
    }
    try write(Data("\(id)\n".utf8), branch)
    return version
  }
}
