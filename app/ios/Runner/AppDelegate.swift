import AVFoundation
import Flutter
import UIKit
import WidgetKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var chatPip: ChatPip?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "RiftClipboard") {
      let channel = FlutterMethodChannel(name: "rift/clipboard", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler(RiftImages.handle)
      KeyboardImagePaste.onImage = { channel.invokeMethod("imagePasted", arguments: $0) }
      if let input = NSClassFromString("FlutterTextInputView") { KeyboardImagePaste.install(on: input) }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "RiftWidget") {
      FlutterMethodChannel(name: "rift/widget", binaryMessenger: registrar.messenger())
        .setMethodCallHandler { call, result in
          switch call.method {
          case "save":
            guard let json = call.arguments as? String, WidgetStore.save(json) else {
              return result(FlutterError(code: "widget", message: "Couldn't update the widget", details: nil))
            }
          case "clear": WidgetStore.clear()
          default: return result(FlutterMethodNotImplemented)
          }
          WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.kind)
          result(nil)
        }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "RiftPip") {
      chatPip = ChatPip(channel: FlutterMethodChannel(name: "rift/pip", binaryMessenger: registrar.messenger()))
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "RiftShare") {
      FlutterMethodChannel(name: "rift/share", binaryMessenger: registrar.messenger())
        .setMethodCallHandler(SharedMessage.handle)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "RiftFiles") {
      FlutterMethodChannel(name: "rift/files", binaryMessenger: registrar.messenger())
        .setMethodCallHandler(FileSaver.handle)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "RiftSpeech") {
      FlutterMethodChannel(name: "rift/speech", binaryMessenger: registrar.messenger())
        .setMethodCallHandler { call, result in
          guard call.method == "requestPersonalVoice" else { return result(FlutterMethodNotImplemented) }
          // Personal Voices are hidden from speechVoices() until the user allows access (asked once).
          if #available(iOS 17.0, *) {
            AVSpeechSynthesizer.requestPersonalVoiceAuthorization { status in
              DispatchQueue.main.async { result(status == .authorized) }
            }
          } else {
            result(false)
          }
        }
    }
  }
}

/// Saves a downloaded file where the user picks in Files. Answers false when they back out.
final class FileSaver: NSObject, UIDocumentPickerDelegate {
  /// Kept while the picker is open, which doesn't hold on to its delegate.
  private static var current: FileSaver?
  private let result: FlutterResult

  private init(_ result: @escaping FlutterResult) { self.result = result }

  static func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    guard call.method == "save" else { return result(FlutterMethodNotImplemented) }
    guard let path = call.arguments as? String,
      let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow),
      var top = window.rootViewController
    else { return result(FlutterError(code: "save", message: "Couldn't open Files", details: nil)) }
    while let next = top.presentedViewController { top = next }
    current?.finish(false)
    let saver = FileSaver(result)
    current = saver
    let picker = UIDocumentPickerViewController(forExporting: [URL(fileURLWithPath: path)], asCopy: true)
    picker.delegate = saver
    top.present(picker, animated: true)
  }

  private func finish(_ saved: Bool) {
    FileSaver.current = nil
    result(saved)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(true) }
  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(false) }
}

/// A message for the share sheet. Each app gets the richest form it takes: HTML for Mail, styled text
/// for Notes, `*bold*` marks for WhatsApp, and plain text for the rest.
final class SharedMessage: NSObject, UIActivityItemSource {
  private let plain: String
  private let chat: String
  private let html: String

  private init(plain: String, chat: String, html: String) {
    self.plain = plain
    self.chat = chat
    self.html = "<html><head><meta charset=\"utf-8\"></head><body style=\"font-family: -apple-system, sans-serif\">\(html)</body></html>"
  }

  static func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    guard call.method == "message" else { return result(FlutterMethodNotImplemented) }
    guard let args = call.arguments as? [String: Any],
      let plain = args["plain"] as? String, let chat = args["chat"] as? String, let html = args["html"] as? String,
      let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow),
      var top = window.rootViewController
    else { return result(FlutterError(code: "share", message: "Couldn't open the share sheet", details: nil)) }
    while let next = top.presentedViewController { top = next }

    let message = SharedMessage(plain: plain, chat: chat, html: html)
    let sheet = UIActivityViewController(activityItems: [message], applicationActivities: nil)
    sheet.completionWithItemsHandler = { activity, completed, _, _ in
      if completed, activity == .copyToPasteboard { message.copyFormatted() }
    }
    let number = { (key: String) in (args[key] as? NSNumber)?.doubleValue ?? 0 }
    sheet.popoverPresentationController?.sourceView = top.view
    sheet.popoverPresentationController?.sourceRect = CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
    top.present(sheet, animated: true) { result(nil) }
  }

  func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { plain }

  func activityViewController(_ controller: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? {
    guard let type else { return plain }
    if type == .mail { return html }
    if type.rawValue.hasPrefix("net.whatsapp.") { return chat }
    if type.rawValue.hasPrefix("com.apple.mobilenotes") { return styled ?? plain }
    return plain
  }

  private lazy var styled: NSAttributedString? = try? NSAttributedString(
    data: Data(html.utf8),
    options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue],
    documentAttributes: nil)

  /// The sheet's own Copy only writes plain text; this adds the formatted versions next to it.
  private func copyFormatted() {
    var item: [String: Any] = ["public.utf8-plain-text": plain, "public.html": Data(html.utf8)]
    if let styled, let rtf = try? styled.data(from: NSRange(location: 0, length: styled.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
      item["public.rtf"] = rtf
    }
    UIPasteboard.general.setItems([item])
  }
}

/// Clipboard images and image compression for attachments. Images come out the way the photo
/// picker returns them (long side ≤ 2048, JPEG 85%), so pasted and picked images are the same size.
enum RiftImages {
  static let maxSide: CGFloat = 2048

  static func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "imageId":
      // Only inspects types, so it doesn't trigger iOS's paste-permission prompt.
      result(UIPasteboard.general.hasImages ? UIPasteboard.general.changeCount : nil)
    case "acceptKeyboardImages":
      KeyboardImagePaste.accepts = call.arguments as? Bool ?? false
      result(nil)
    case "readImage":
      guard let image = UIPasteboard.general.image else { return result(nil) }
      compress(image, result)
    case "compressImage":
      guard let data = (call.arguments as? FlutterStandardTypedData)?.data, let image = UIImage(data: data) else {
        return result(nil)
      }
      compress(image, result)
    case "writeImage":
      guard let args = call.arguments as? [String: Any], let data = (args["bytes"] as? FlutterStandardTypedData)?.data,
        let type = args["type"] as? String, write(data, type: type, to: .general)
      else { return result(FlutterError(code: "image", message: "Couldn't copy the image", details: nil)) }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Copies the original file, so nothing is lost and GIFs keep moving.
  static func write(_ data: Data, type: String, to pasteboard: UIPasteboard) -> Bool {
    let types = ["image/png": "public.png", "image/jpeg": "public.jpeg", "image/gif": "com.compuserve.gif"]
    guard let uti = types[type] else { return false }
    pasteboard.setData(data, forPasteboardType: uti)
    return true
  }

  static func compress(_ image: UIImage, _ result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      let size = image.size
      let scale = min(1, maxSide / max(size.width, size.height, 1))
      let target = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      format.opaque = true
      // Drawing applies the orientation and flattens transparency onto white (JPEG has no alpha).
      let flat = UIGraphicsImageRenderer(size: target, format: format).image { ctx in
        UIColor.white.setFill()
        ctx.fill(CGRect(origin: .zero, size: target))
        image.draw(in: CGRect(origin: .zero, size: target))
      }
      let jpeg = flat.jpegData(compressionQuality: 0.85)
      DispatchQueue.main.async {
        result(jpeg.map { FlutterStandardTypedData(bytes: $0) })
      }
    }
  }
}

/// Lets the iOS keyboard's own paste suggestion attach an image. Flutter's text input view only
/// pastes strings and silently drops images, so its paste methods are wrapped here. Active only
/// while the chat composer has focus.
enum KeyboardImagePaste {
  static var accepts = false
  static var onImage: ((Any?) -> Void)?
  /// Replaced in tests, so they never touch the real clipboard.
  static var pasteboard = UIPasteboard.general

  /// Text wins when both are copied (e.g. spreadsheet cells), except for a link: that's how
  /// browsers copy an image. Only inspects types, so it doesn't trigger the paste prompt.
  private static var hasImage: Bool {
    accepts && pasteboard.hasImages && (!pasteboard.hasStrings || pasteboard.hasURLs)
  }

  private static func send(_ image: UIImage) {
    RiftImages.compress(image) { onImage?($0) }
  }

  static func install(on cls: AnyClass) {
    let paste = #selector(UIResponderStandardEditActions.paste(_:))
    wrap(cls, paste) { (original: @escaping @convention(c) (AnyObject, Selector, AnyObject?) -> Void) in
      let block: @convention(block) (AnyObject, AnyObject?) -> Void = { view, sender in
        if hasImage, let image = pasteboard.image { return send(image) }
        original(view, paste, sender)
      }
      return block
    }

    let canPerform = #selector(UIResponder.canPerformAction(_:withSender:))
    wrap(cls, canPerform) { (original: @escaping @convention(c) (AnyObject, Selector, Selector, AnyObject?) -> Bool) in
      let block: @convention(block) (AnyObject, Selector, AnyObject?) -> Bool = { view, action, sender in
        (action == paste && hasImage) || original(view, canPerform, action, sender)
      }
      return block
    }

    // The other way UIKit delivers a paste.
    let canPasteItems = #selector(UIResponder.canPaste(_:))
    wrap(cls, canPasteItems) { (original: @escaping @convention(c) (AnyObject, Selector, NSArray) -> Bool) in
      let block: @convention(block) (AnyObject, NSArray) -> Bool = { view, items in
        imageProvider(items) != nil || original(view, canPasteItems, items)
      }
      return block
    }

    let pasteItems = #selector(UIResponder.paste(itemProviders:))
    wrap(cls, pasteItems) { (original: @escaping @convention(c) (AnyObject, Selector, NSArray) -> Void) in
      let block: @convention(block) (AnyObject, NSArray) -> Void = { view, items in
        guard let provider = imageProvider(items) else { return original(view, pasteItems, items) }
        provider.loadObject(ofClass: UIImage.self) { image, _ in
          if let image = image as? UIImage { DispatchQueue.main.async { send(image) } }
        }
      }
      return block
    }
  }

  private static func imageProvider(_ items: NSArray) -> NSItemProvider? {
    guard accepts else { return nil }
    return items.lazy.compactMap { $0 as? NSItemProvider }.first { $0.canLoadObject(ofClass: UIImage.self) }
  }

  /// Replaces `selector` on `cls` with the block `make` returns, handing it the original.
  private static func wrap<F>(_ cls: AnyClass, _ selector: Selector, _ make: (F) -> Any) {
    guard let method = class_getInstanceMethod(cls, selector) else { return }
    let original = unsafeBitCast(method_getImplementation(method), to: F.self)
    class_replaceMethod(cls, selector, imp_implementationWithBlock(make(original)), method_getTypeEncoding(method))
  }
}
