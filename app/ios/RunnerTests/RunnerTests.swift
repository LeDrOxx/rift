import Flutter
import UIKit
import XCTest

@testable import Runner

/// Stands in for Flutter's text input view: pastes text only.
private class TextOnlyInput: UIView {
  var pastedText = 0
  override func paste(_ sender: Any?) { pastedText += 1 }
  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }
}

class RunnerTests: XCTestCase {
  private static let installed: Void = KeyboardImagePaste.install(on: TextOnlyInput.self)
  private let paste = #selector(UIResponderStandardEditActions.paste(_:))
  private let board = UIPasteboard.withUniqueName()
  private let input = TextOnlyInput()
  private let picture = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { $0.fill(CGRect(x: 0, y: 0, width: 20, height: 20)) }

  override func setUp() {
    _ = Self.installed
    KeyboardImagePaste.pasteboard = board
    KeyboardImagePaste.accepts = true
  }

  override func tearDown() {
    UIPasteboard.remove(withName: board.name)
    KeyboardImagePaste.pasteboard = .general
    KeyboardImagePaste.accepts = false
    KeyboardImagePaste.onImage = nil
  }

  private func expectImage() {
    let got = expectation(description: "image")
    KeyboardImagePaste.onImage = { if $0 is FlutterStandardTypedData { got.fulfill() } }
  }

  func testKeyboardPasteSendsImage() {
    board.image = picture
    expectImage()
    XCTAssertTrue(input.canPerformAction(paste, withSender: nil))
    input.paste(nil)
    waitForExpectations(timeout: 5)
    XCTAssertEqual(input.pastedText, 0)
  }

  func testItemProviderPasteSendsImage() {
    let items = [NSItemProvider(object: picture)]
    expectImage()
    XCTAssertTrue(input.canPaste(items))
    input.paste(itemProviders: items)
    waitForExpectations(timeout: 5)
  }

  func testTextStillPastesAsText() {
    board.string = "hello"
    input.paste(nil)
    XCTAssertEqual(input.pastedText, 1)
  }

  func testOtherFieldsIgnoreImages() {
    KeyboardImagePaste.accepts = false
    board.image = picture
    XCTAssertFalse(input.canPerformAction(paste, withSender: nil))
    input.paste(nil)
    XCTAssertEqual(input.pastedText, 1)
  }

  func testCopiedImageKeepsItsBytesAndPastesBack() throws {
    let png = try XCTUnwrap(picture.pngData())
    XCTAssertTrue(RiftImages.write(png, type: "image/png", to: board))
    XCTAssertEqual(board.data(forPasteboardType: "public.png"), png)
    XCTAssertTrue(board.hasImages)
    XCTAssertNotNil(board.image)
    XCTAssertFalse(RiftImages.write(png, type: "text/plain", to: board))
  }

  func testFlutterInputViewStillExists() throws {
    let cls: AnyClass = try XCTUnwrap(NSClassFromString("FlutterTextInputView"))
    XCTAssertTrue(cls.instancesRespond(to: paste))
  }
}

class ChatPipTests: XCTestCase {
  private func image(_ args: [String: Any], _ thumbnail: UIImage? = nil, _ icons: [String: UIImage] = [:]) throws -> CIImage {
    CIImage(cvPixelBuffer: try XCTUnwrap(ChatPipFrame.pixels(ChatPip.Content(args), thumbnail: thumbnail, icons: icons)))
  }

  private func row(_ kind: String, _ label: String, _ text: String, _ more: [String: Any] = [:]) -> [String: Any] {
    ["kind": kind, "label": label, "text": text].merging(more) { $1 }
  }

  func testFrames() throws {
    let long = (1...140).map { "word\($0)" }.joined(separator: " ")
    let head: [String: Any] = ["title": "gifty-flutter", "tone": "working", "since": (Date().timeIntervalSince1970 - 175) * 1000,
      "icons": ["pip.dart": "dart", "main.dart": "dart", "pip_view.dart": "dart", "README.md": "md", "Info.plist": "md", "ChatPip.swift": "swift"]]
    let icons = [("dart", UIColor.systemBlue), ("md", .systemGray), ("swift", .systemOrange)].reduce(into: [String: UIImage]()) { all, icon in
      all[icon.0] = UIGraphicsImageRenderer(size: CGSize(width: 48, height: 48)).image { ctx in
        icon.1.setFill()
        ctx.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: 48, height: 48))
      }
    }
    func frame(_ status: String, _ rows: [[String: Any]], latest: Int = -1, _ more: [String: Any] = [:]) -> [String: Any] {
      head.merging(["status": status, "rows": rows, "latest": latest]) { $1 }.merging(more) { $1 }
    }
    let you = row("user", "You", "Show me screenshot")
    let steps = [
      row("tool", "Rift", "app status"), row("tool", "Rift", "list devices"), row("tool", "Rift", "boot device"),
      row("tool", "Read", "", ["files": "Info.plist", "failed": true]), row("tool", "Rift", "run app"),
      row("tool", "Read", "", ["files": "README.md\npip.dart\n+3"]), row("tool", "Bash", "sleep 150", ["mono": true]),
      row("tool", "Rift", "app status"), row("tool", "Rift", "screenshot"),
    ]
    let edits = [row("tool", "Edit", "", ["files": "pip.dart", "added": 42, "removed": 8]), row("tool", "Edit", "", ["files": "a_really_long_file_name_that_does_not_fit.swift", "added": 119])]
    let command = row("step", "Build and reinstall Rift on the iPhone", "$ scripts/reinstall-ios.sh 2>&1 | grep -vE 'Swift Package' | tail -8; xcrun devicectl device info apps --bundle-id com.droxx.rift | tail -1", ["files": "reinstall-ios.sh\npip.dart", "mono": true])
    let changes: [String: Any] = ["changes": ["label": "4 files", "files": "pip.dart\nChatPip.swift\nmain.dart\npip_view.dart", "added": 161, "removed": 27]]
    let said = row("message", "", "The app is running. Taking the screenshot now, then I'll check the store count in the header.")

    // A phone and a desktop screenshot, through the same path as real ones.
    let shots = try [CGSize(width: 1206, height: 2622), CGSize(width: 2880, height: 1800)].map { size in
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      let png = UIGraphicsImageRenderer(size: size, format: format).pngData { ctx in
        UIColor.systemTeal.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
        UIColor.white.setFill()
        ctx.fill(CGRect(x: size.width * 0.1, y: size.height * 0.1, width: size.width * 0.8, height: size.height * 0.2))
      }
      return try XCTUnwrap(ChatPipFrame.thumbnail(png))
    }
    XCTAssertLessThanOrEqual(shots[0].size.height, 456)

    let frames: [(String, [String: Any], UIImage?)] = [
      ("1-steps", frame("Thinking", [you] + steps), nil),
      ("2-message-steps", frame("Thinking", [you] + steps.prefix(4) + [said] + steps.suffix(3), latest: 5, ["image": "a", "moreImages": 1]), shots[0]),
      ("3-command", frame("Running a command", [you, said] + edits + [command], latest: 1, changes), nil),
      ("4-writing", frame("Writing", [you, row("message", "", long)], latest: 1, changes), nil),
      ("5-crowded", frame("Running a command", [you, row("message", "", long)] + steps + edits + [command], latest: 1, changes.merging(["hidden": 7]) { $1 }), nil),
      ("6-done", frame("Done", [you] + steps + [row("message", "", long)], latest: 10, changes.merging(["tone": "done", "fromStart": true, "image": "a"]) { $1 }), shots[1]),
      ("7-done-short", frame("Done", [you] + steps + edits + [row("message", "", "Here's the screenshot. The count shows as expected.")], latest: 12, changes.merging(["tone": "done", "fromStart": true]) { $1 }), nil),
      ("8-asking", frame("Needs you", [you, said, row("step", "Push to GitHub", "$ git push origin main", ["mono": true])], latest: 1, ["tone": "waiting"]), nil),
      ("9-locked", ["title": "Claude", "status": "Working", "tone": "working"], nil),
    ]
    for (name, args, picture) in frames {
      let content = ChatPip.Content(args)
      let pieces = ChatPipFrame.arrange(content, width: 274, room: 180)
      XCTAssertLessThanOrEqual(pieces.reduce(-3) { $0 + $1.height + 3 }, 180, name)
      let frame = try image(args, picture, icons)
      XCTAssertEqual(frame.extent.size, CGSize(width: ChatPipFrame.size.width * 3, height: ChatPipFrame.size.height * 3))
      let shot = XCTAttachment(image: UIImage(cgImage: try XCTUnwrap(CIContext().createCGImage(frame, from: frame.extent))))
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
      XCTAssertNotNil(ChatPipFrame.sample(content))
    }
  }

  func testElapsed() {
    let now = Date()
    XCTAssertEqual(ChatPipFrame.elapsed(now.addingTimeInterval(-9), now: now), "9s")
    XCTAssertEqual(ChatPipFrame.elapsed(now.addingTimeInterval(-75), now: now), "1m 15s")
    XCTAssertEqual(ChatPipFrame.elapsed(now.addingTimeInterval(5), now: now), "0s")
  }
}
