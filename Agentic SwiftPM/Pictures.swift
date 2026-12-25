import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pictures are kept as files beside the chat history, so the history itself stays small.
extension Workspace {
  static let pictureLimit = 4
  private var pictureFolder: URL { archive.deletingPathExtension() }
  func pictureURL(_ name: String) -> URL { pictureFolder.appendingPathComponent(name) }

  func addPicture(_ data: Data, to chat: Conversation) async throws {
    let jpeg = try await Self.shrink(data)
    guard chats.contains(where: { $0 === chat }) else { return }
    guard chat.data.attachments.filter({ $0.image != nil }).count < Self.pictureLimit else {
      throw Issue("You can add up to \(Self.pictureLimit) pictures to one message.")
    }
    let name = UUID().uuidString + ".jpg"
    try FileManager.default.createDirectory(at: pictureFolder, withIntermediateDirectories: true)
    try jpeg.write(to: pictureURL(name), options: [.atomic, .completeFileProtection])
    chat.data.attachments.append(Attachment(path: "", image: name))
    persist()
  }

  /// Deletes picture files that no chat or task refers to any more.
  func discardPictures(_ names: [String]) {
    guard !names.isEmpty else { return }
    var used = chats.flatMap { chat in
      chat.data.attachments + chat.data.entries.flatMap { $0.attachments ?? [] }
    }
    used += (waiting + [current].compactMap { $0 }).flatMap(\.attachments)
    for name in Set(names).subtracting(used.compactMap(\.image)) {
      try? FileManager.default.removeItem(at: pictureURL(name))
    }
  }

  /// Swaps the file names in a request for the picture data, just before it is sent.
  func includingPictures(_ messages: [JSON]) throws -> [JSON] {
    try messages.map { message in
      guard message["role"] as? String == "user", let parts = message["content"] as? [JSON] else {
        return message
      }
      var message = message
      message["content"] = try parts.map { part -> JSON in
        guard let url = (part["image_url"] as? JSON)?["url"] as? String,
          url.hasPrefix("picture:")
        else { return part }
        let file = pictureURL(String(url.dropFirst("picture:".count)))
        guard let data = try? Data(contentsOf: file) else {
          throw Issue("A picture is missing. Skip this task and add the picture again.")
        }
        return [
          "type": "image_url",
          "image_url": ["url": "data:image/jpeg;base64," + data.base64EncodedString()],
        ]
      }
      return message
    }
  }

  /// Re-encodes as a smaller JPEG. This also drops the photo's location and camera details.
  @concurrent nonisolated private static func shrink(_ data: Data) async throws -> Data {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 1568,
    ]
    let output = NSMutableData()
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      let canvas = CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
      let destination = CGImageDestinationCreateWithData(
        output, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw Issue("That file isn't a picture the app can open.") }
    // JPEG has no transparency, so put see-through pictures on white.
    let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    canvas.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    canvas.fill(frame)
    canvas.draw(image, in: frame)
    guard let flat = canvas.makeImage() else { throw Issue("Could not prepare the picture.") }
    CGImageDestinationAddImage(
      destination, flat, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      throw Issue("Could not prepare the picture.")
    }
    return output as Data
  }
}
