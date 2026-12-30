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
  private func image(_ args: [String: Any], _ thumbnail: UIImage? = nil) throws -> CIImage {
    CIImage(cvPixelBuffer: try XCTUnwrap(ChatPipFrame.pixels(ChatPip.Content(args), thumbnail: thumbnail)))
  }

  func testFrames() throws {
    let long = (1...80).map { "word\($0)" }.joined(separator: " ")
    let files: [[String: Any]] = [["name": "pip.dart", "added": 42, "removed": 8], ["name": "a_really_long_file_name_that_does_not_fit.swift", "added": 119, "removed": 0]]
    let base: [String: Any] = ["title": "rift", "status": "Editing pip.dart", "tone": "working", "text": long, "since": (Date().timeIntervalSince1970 - 75) * 1000]
    let done: [String: Any] = ["title": "rift", "status": "Done", "tone": "done", "text": long, "fromStart": true]
    let frames: [(String, [String: Any])] = [
      ("1-writing", base),
      ("2-editing", base.merging(["files": files, "moreFiles": 2]) { $1 }),
      ("3-done-long", done),
      ("4-done-files", done.merging(["files": files]) { $1 }),
      ("5-done-short", done.merging(["text": "All set.", "files": [files[0]]]) { $1 }),
    ]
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
    let withImage: [String: Any] = ["image": "a", "moreImages": 2]
    let pictures: [(String, [String: Any], UIImage?)] = [
      ("6-phone", base.merging(withImage) { $1 }, shots[0]),
      ("7-desktop-files", base.merging(["image": "a", "files": files, "moreFiles": 2]) { $1 }, shots[1]),
      ("8-phone-files-done", done.merging(["image": "a", "moreImages": 2, "files": files]) { $1 }, shots[0]),
      ("9-loading", base.merging(["image": "a"]) { $1 }, nil),
    ]
    let step: [String: Any] = ["step": [
      "title": "Build and reinstall Rift on the iPhone",
      "detail": "$ scripts/reinstall-ios.sh 2>&1 | grep -vE 'Swift Package' | tail -8; xcrun devicectl device info apps --bundle-id com.droxx.rift | tail -1",
      "files": "reinstall-ios.sh, pip.dart",
    ]]
    let running = base.merging(["status": "Running a command", "text": "Installing the new version on your phone."]) { $1 }.merging(step) { $1 }
    let steps: [(String, [String: Any], UIImage?)] = [
      ("a-step", running, nil),
      ("b-step-long-text", running.merging(["text": long]) { $1 }, nil),
      ("c-step-crowded", running.merging(["text": long, "files": files, "moreFiles": 2]) { $1 }, nil),
      ("d-step-image", running.merging(["image": "a", "files": [files[0]]]) { $1 }, shots[0]),
    ]
    for (name, args, picture) in frames.map({ ($0.0, $0.1, nil) }) + pictures + steps {
      let frame = try image(args, picture)
      XCTAssertEqual(frame.extent.size, CGSize(width: ChatPipFrame.size.width * 3, height: ChatPipFrame.size.height * 3))
      let shot = XCTAttachment(image: UIImage(cgImage: try XCTUnwrap(CIContext().createCGImage(frame, from: frame.extent))))
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
      XCTAssertNotNil(ChatPipFrame.sample(ChatPip.Content(args)))
    }
  }

  func testElapsed() {
    let now = Date()
    XCTAssertEqual(ChatPipFrame.elapsed(now.addingTimeInterval(-9), now: now), "9s")
    XCTAssertEqual(ChatPipFrame.elapsed(now.addingTimeInterval(-75), now: now), "1m 15s")
    XCTAssertEqual(ChatPipFrame.elapsed(now.addingTimeInterval(5), now: now), "0s")
  }
}
