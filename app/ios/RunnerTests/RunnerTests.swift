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
