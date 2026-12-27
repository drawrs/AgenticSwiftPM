import CoreText
import Foundation
import ImageIO
import SwiftUI

extension Checks {
  static func pictures(_ root: URL, storage: URL, port: String) async throws {
    let old = try JSONDecoder().decode(
      Attachment.self,
      from: Data(#"{"id":"11111111-1111-1111-1111-111111111111","path":"A.swift"}"#.utf8))
    try require(old.image == nil && old.label == "A.swift", "old attachments still load")
    let space = Workspace(root, access: Access(root), storage: storage)
    try await space.load()
    let chat = space.chats[0]
    let icon = try Data(
      contentsOf: URL(
        fileURLWithPath: "Tests/Picture.png"))
    do {
      try await space.addPicture(Data("not a picture".utf8), to: chat)
      fatalError("accepted text as picture")
    } catch {}
    try await space.addPicture(icon, to: chat)
    let name = chat.data.attachments[0].image!
    let file = space.pictureURL(name)
    let properties =
      CGImageSourceCopyPropertiesAtIndex(
        CGImageSourceCreateWithURL(file as CFURL, nil)!, 0, nil) as! [CFString: Any]
    try require(
      (properties[kCGImagePropertyPixelWidth] as! Int) <= 1568
        && properties[kCGImagePropertyGPSDictionary] == nil, "picture shrunk and saved")
    for _ in 1..<Workspace.pictureLimit { try await space.addPicture(icon, to: chat) }
    do {
      try await space.addPicture(icon, to: chat)
      fatalError("too many pictures")
    } catch {}
    try require(chat.data.attachments.count == Workspace.pictureLimit, "picture limit")
    var provider = Provider(custom: true, base: "http://127.0.0.1:" + port + "/v1", model: "picture")
    try require(space.enqueue(chat, provider: provider), "picture without text can be sent")
    await space.job?.value
    try require(space.log.last?.text == "saw 4: Look at this picture.", "pictures reach the model")
    try require(
      try !String(contentsOf: space.archive, encoding: .utf8).contains("base64"),
      "history holds no picture data")
    chat.data.draft = "And now?"
    _ = space.enqueue(chat, provider: provider)
    await space.job?.value
    try require(space.log.last?.text == "text only, marked True", "follow-up is text only")
    let fork = space.branch(chat, from: chat.data.entries[0])
    space.deleteChat(chat)
    try require(FileManager.default.fileExists(atPath: file.path), "copied chat keeps pictures")
    provider.model = "blind"
    _ = space.enqueue(fork, provider: provider)
    await space.job?.value
    try require(space.paused?.contains("couldn't read the picture") == true, "clear picture error")
    try require(
      space.current?.turn.map { String(decoding: $0, as: UTF8.self).contains("base64") } == false,
      "pending request holds no picture data")
    space.skip()
    space.deleteChat(fork)
    try require(!FileManager.default.fileExists(atPath: file.path), "unused pictures deleted")
  }

  static func screenshotTest() async throws {
    let bitmap = CGContext(data: nil, width: 960, height: 140, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    bitmap.setFillColor(gray: 1, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: 960, height: 140))
    func png() -> Data {
      let bytes = NSMutableData()
      let target = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
      CGImageDestinationAddImage(target, bitmap.makeImage()!, nil)
      precondition(CGImageDestinationFinalize(target))
      return bytes as Data
    }
    let empty = try? await Workspace.diagnosticText(png())
    try require(empty == nil, "empty screenshots need another input")
    let line = NSAttributedString(string: "Cannot find score in scope", attributes: [
      NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 48, nil)
    ])
    bitmap.textPosition = CGPoint(x: 25, y: 50)
    CTLineDraw(CTLineCreateWithAttributedString(line), bitmap)
    let result = try await Workspace.diagnosticText(png())
    try require(result.contains("score"), "read compiler text from a screenshot locally")
  }
}
