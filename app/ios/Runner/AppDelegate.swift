import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "RiftClipboard") {
      FlutterMethodChannel(name: "rift/clipboard", binaryMessenger: registrar.messenger())
        .setMethodCallHandler(RiftImages.handle)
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

/// Clipboard images and image compression for attachments. Images come out the way the photo
/// picker returns them (long side ≤ 2048, JPEG 85%), so pasted and picked images are the same size.
enum RiftImages {
  static let maxSide: CGFloat = 2048

  static func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "hasImage":
      // Only inspects types, so it doesn't trigger iOS's paste-permission prompt.
      result(UIPasteboard.general.hasImages)
    case "readImage":
      guard let image = UIPasteboard.general.image else { return result(nil) }
      compress(image, result)
    case "compressImage":
      guard let data = (call.arguments as? FlutterStandardTypedData)?.data, let image = UIImage(data: data) else {
        return result(nil)
      }
      compress(image, result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func compress(_ image: UIImage, _ result: @escaping FlutterResult) {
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
