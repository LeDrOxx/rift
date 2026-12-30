import AVFoundation
import AVKit
import Flutter
import ImageIO
import UIKit

/// The floating chat window. iOS only floats video, so the chat's status and latest text are drawn
/// into video frames here: Flutter can't render while the app is in the background.
final class ChatPip: NSObject {
  struct Content: Equatable {
    var title = ""
    var status = ""
    var text = ""
    var tone = ""
    var since: Date?
    var message = -1
    var fromStart = false
    var files: [File] = []
    var moreFiles = 0
    var image: String?
    var moreImages = 0
    var step: Step?

    /// What a tool is doing: a command, its description and the files it names.
    struct Step: Equatable {
      let title: String
      let detail: String
      let files: String
    }

    struct File: Equatable {
      let name: String
      let added: Int
      let removed: Int
    }

    init() {}
    init(_ args: [String: Any]) {
      title = args["title"] as? String ?? ""
      status = args["status"] as? String ?? ""
      text = args["text"] as? String ?? ""
      tone = args["tone"] as? String ?? ""
      message = args["message"] as? Int ?? -1
      fromStart = args["fromStart"] as? Bool ?? false
      files = (args["files"] as? [[String: Any]] ?? []).map {
        File(name: $0["name"] as? String ?? "", added: $0["added"] as? Int ?? 0, removed: $0["removed"] as? Int ?? 0)
      }
      image = args["image"] as? String
      moreImages = args["moreImages"] as? Int ?? 0
      step = (args["step"] as? [String: Any]).map {
        Step(title: $0["title"] as? String ?? "", detail: $0["detail"] as? String ?? "", files: $0["files"] as? String ?? "")
      }
      moreFiles = args["moreFiles"] as? Int ?? 0
      since = (args["since"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
    }
  }

  private let channel: FlutterMethodChannel
  private var content = Content()
  private var armed = false
  private var source: UIView?
  private var layer: AVSampleBufferDisplayLayer?
  private var controller: AVPictureInPictureController?
  private var clock: Timer?
  private var fade: Timer?
  private var textAlpha: CGFloat = 1
  private var thumbnail: (ref: String, image: UIImage)?
  private var savedAudio: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(leaving), name: UIApplication.willResignActiveNotification, object: nil)
    center.addObserver(self, selector: #selector(returned), name: UIApplication.didBecomeActiveNotification, object: nil)
  }

  private var active: Bool { controller?.isPictureInPictureActive ?? false }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "supported":
      result(AVPictureInPictureController.isPictureInPictureSupported())
    case "arm":
      armed = call.arguments as? Bool ?? false
      if armed { setUp() } else if !active { tearDown() }
      result(nil)
    case "update":
      let next = Content(call.arguments as? [String: Any] ?? [:])
      let newMessage = next.message != content.message && !next.text.isEmpty
      content = next
      if newMessage && active { fadeIn() } else { draw() }
      result(nil)
    case "image":
      result(nil)
      guard let args = call.arguments as? [String: Any], let ref = args["ref"] as? String, let data = (args["bytes"] as? FlutterStandardTypedData)?.data else { return }
      DispatchQueue.global(qos: .userInitiated).async {
        guard let image = ChatPipFrame.thumbnail(data) else { return }
        DispatchQueue.main.async { [weak self] in
          guard let self, self.content.image == ref else { return }
          self.thumbnail = (ref, image)
          self.draw()
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func setUp() {
    guard controller == nil, AVPictureInPictureController.isPictureInPictureSupported(),
      let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: { $0.rootViewController is FlutterViewController })
    else { return }
    // It has to be in the window for iOS to float it, but stays hidden behind Flutter's view.
    let view = UIView(frame: CGRect(origin: CGPoint(x: 0, y: window.safeAreaInsets.top), size: ChatPipFrame.size))
    view.isUserInteractionEnabled = false
    view.accessibilityElementsHidden = true
    let layer = AVSampleBufferDisplayLayer()
    layer.frame = view.bounds
    layer.videoGravity = .resizeAspect
    view.layer.addSublayer(layer)
    window.insertSubview(view, at: 0)

    usePlayback()
    let pip = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: layer, playbackDelegate: self))
    pip.delegate = self
    pip.canStartPictureInPictureAutomaticallyFromInline = true
    pip.requiresLinearPlayback = true
    self.source = view
    self.layer = layer
    self.controller = pip
    draw()
  }

  private func tearDown() {
    fade?.invalidate()
    fade = nil
    textAlpha = 1
    clock?.invalidate()
    clock = nil
    controller?.delegate = nil
    controller = nil
    layer = nil
    source?.removeFromSuperview()
    source = nil
    restoreAudio()
  }

  // MARK: Audio

  /// iOS only floats a window by itself if the playback category was in place before leaving, so it's
  /// set as soon as the window may open. It mixes, so the user's music keeps playing.
  private func usePlayback() {
    let session = AVAudioSession.sharedInstance()
    if savedAudio == nil { savedAudio = (session.category, session.mode, session.categoryOptions) }
    do {
      if session.category != .playback { try session.setCategory(.playback, mode: .default, options: .mixWithOthers) }
      try session.setActive(true)
    } catch {
      NSLog("Rift PiP: audio session: %@", error.localizedDescription)
    }
  }

  @objc private func leaving() {
    guard armed, let controller else { return }
    // Speech or the device preview may have changed it meanwhile.
    usePlayback()
    NSLog("Rift PiP: leaving, possible: %d, layer status: %d", controller.isPictureInPicturePossible ? 1 : 0, layer?.status.rawValue ?? -1)
  }

  @objc private func returned() {
    if active { controller?.stopPictureInPicture() }
  }

  private func restoreAudio() {
    guard let saved = savedAudio else { return }
    savedAudio = nil
    let session = AVAudioSession.sharedInstance()
    // Someone else (the device preview) took over meanwhile: leave theirs.
    guard session.category == .playback else { return }
    try? session.setCategory(saved.category, mode: saved.mode, options: saved.options)
  }

  // MARK: Frames

  /// A new message fades in, so it's noticed.
  private func fadeIn() {
    fade?.invalidate()
    textAlpha = 0.1
    draw()
    fade = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
      guard let self else { return timer.invalidate() }
      self.textAlpha = min(1, self.textAlpha + 0.15)
      if self.textAlpha >= 1 { timer.invalidate() }
      self.draw()
    }
  }

  private func draw() {
    guard let layer, let frame = ChatPipFrame.sample(content, textAlpha: textAlpha, thumbnail: thumbnail?.ref == content.image ? thumbnail?.image : nil) else { return }
    if #available(iOS 17.0, *) {
      let renderer = layer.sampleBufferRenderer
      if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
      renderer.enqueue(frame)
    } else {
      if layer.status == .failed || layer.requiresFlushToResumeDecoding { layer.flush() }
      layer.enqueue(frame)
    }
  }
}

extension ChatPip: AVPictureInPictureControllerDelegate {
  func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
    channel.invokeMethod("changed", arguments: true)
    draw()
    clock?.invalidate()
    clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      if self?.content.since != nil { self?.draw() }
    }
  }

  func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
    NSLog("Rift PiP: couldn't start: %@", error.localizedDescription)
    stopped()
  }

  func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) { stopped() }

  func pictureInPictureController(
    _ controller: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void
  ) { done(true) }

  private func stopped() {
    clock?.invalidate()
    clock = nil
    channel.invokeMethod("changed", arguments: false)
    if !armed { tearDown() }
  }
}

/// A live stream that never pauses, so iOS offers no scrubbing.
extension ChatPip: AVPictureInPictureSampleBufferPlaybackDelegate {
  func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {}
  func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
    CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
  }
  func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { false }
  func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}
  func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval interval: CMTime, completion done: @escaping () -> Void) { done() }
}

/// Draws one frame. Same layout as `pip_view.dart` (Android).
enum ChatPipFrame {
  static let size = CGSize(width: 300, height: 224)
  private static let scale: CGFloat = 3
  private static let pad: CGFloat = 14
  private static let lineHeight: CGFloat = 19.5
  private static let fileHeight: CGFloat = 19

  private static func rgb(_ hex: Int) -> UIColor {
    UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
  }

  static func tint(_ tone: String) -> UIColor {
    switch tone {
    case "waiting": return rgb(0xE0B341)
    case "done": return rgb(0x7FC89A)
    case "error": return rgb(0xEF6B6B)
    case "offline": return rgb(0x9D9BA9)
    default: return rgb(0xA9ACE6)
    }
  }

  static func elapsed(_ since: Date, now: Date = Date()) -> String {
    let s = max(0, Int(now.timeIntervalSince(since)))
    return s >= 60 ? "\(s / 60)m \(s % 60)s" : "\(s)s"
  }

  /// Small enough for the window, decoded without the GPU.
  static func thumbnail(_ data: Data) -> UIImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 456,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
  }

  static func pixels(_ c: ChatPip.Content, textAlpha: CGFloat = 1, thumbnail: UIImage? = nil) -> CVPixelBuffer? {
    let w = Int(size.width * scale), h = Int(size.height * scale)
    var out: CVPixelBuffer?
    let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
    guard CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs, &out) == kCVReturnSuccess, let buffer = out else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let ctx = CGContext(
      data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: scale, y: -scale)
    UIGraphicsPushContext(ctx)
    defer { UIGraphicsPopContext() }
    paint(c, ctx, textAlpha, thumbnail)
    return buffer
  }

  private static func paint(_ c: ChatPip.Content, _ ctx: CGContext, _ textAlpha: CGFloat, _ thumbnail: UIImage?) {
    rgb(0x16161A).setFill()
    ctx.fill(CGRect(origin: .zero, size: size))
    let width = size.width - pad * 2
    let line = NSMutableParagraphStyle()
    line.lineBreakMode = .byTruncatingTail
    func put(_ s: String, _ font: UIFont, _ color: UIColor, _ rect: CGRect) {
      (s as NSString).draw(in: rect, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: line])
    }

    var titleWidth = width
    if let since = c.since {
      let font = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
      let time = elapsed(since)
      let w = ceil((time as NSString).size(withAttributes: [.font: font]).width)
      put(time, font, rgb(0x9D9BA9), CGRect(x: size.width - pad - w, y: 9, width: w + 1, height: 18))
      titleWidth -= w + 10
    }
    put(c.title, .systemFont(ofSize: 13), rgb(0x9D9BA9), CGRect(x: pad, y: 9, width: titleWidth, height: 18))
    tint(c.tone).setFill()
    ctx.fillEllipse(in: CGRect(x: pad, y: 35.5, width: 9, height: 9))
    put(c.status, .systemFont(ofSize: 18, weight: .semibold), tint(c.tone), CGRect(x: pad + 18, y: 28, width: width - 18, height: 25))

    // Changed files sit at the bottom; the message gets the rest.
    var bottom = size.height - 11
    if !c.files.isEmpty {
      let rows = c.files.count + (c.moreFiles > 0 ? 1 : 0)
      bottom -= CGFloat(rows) * fileHeight
      var y = bottom
      let mono = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
      for f in c.files {
        var right = size.width - pad
        for (count, sign, color) in [(f.removed, "−", 0xE5776B), (f.added, "+", 0x7FC89A)] where count > 0 {
          let s = sign + String(count)
          let w = ceil((s as NSString).size(withAttributes: [.font: mono]).width)
          right -= w
          put(s, mono, rgb(color), CGRect(x: right, y: y, width: w + 1, height: fileHeight))
          right -= 7
        }
        put(f.name, .systemFont(ofSize: 14, weight: .medium), rgb(0xECEAF2), CGRect(x: pad, y: y, width: right - pad - 3, height: fileHeight))
        y += fileHeight
      }
      if c.moreFiles > 0 {
        put("+\(c.moreFiles) more file\(c.moreFiles == 1 ? "" : "s")", .systemFont(ofSize: 13), rgb(0x9D9BA9), CGRect(x: pad, y: y, width: width, height: fileHeight))
      }
      bottom -= 7
      rgb(0x303038).setFill()
      ctx.fill(CGRect(x: pad, y: bottom, width: width, height: 1))
      bottom -= 6
    }

    let top: CGFloat = 59
    let wrap = NSMutableParagraphStyle()
    wrap.minimumLineHeight = lineHeight
    wrap.maximumLineHeight = lineHeight
    let text = NSAttributedString(string: c.text, attributes: [
      .font: UIFont.systemFont(ofSize: 15), .foregroundColor: rgb(0xECEAF2).withAlphaComponent(textAlpha), .paragraphStyle: wrap,
    ])
    if let step = c.step {
      let messageLines = c.text.isEmpty ? 0 : lineCount(text, c.image == nil ? width : width - 114, lineHeight)
      bottom = paint(step, ctx, top: top, bottom: bottom, messageLines: messageLines, hasImage: c.image != nil)
    }
    var textWidth = width
    if c.image != nil {
      // Beside the message; an empty box until it's loaded, so the text doesn't jump.
      var fit = CGSize(width: 60, height: 60)
      if let thumbnail, thumbnail.size.width > 0, thumbnail.size.height > 0 {
        let k = min(104 / thumbnail.size.width, (bottom - top - 3) / thumbnail.size.height)
        fit = CGSize(width: thumbnail.size.width * k, height: thumbnail.size.height * k)
      }
      let rect = CGRect(origin: CGPoint(x: size.width - pad - fit.width, y: top + 3), size: fit)
      ctx.saveGState()
      UIBezierPath(roundedRect: rect, cornerRadius: 6).addClip()
      rgb(0x25252B).setFill()
      ctx.fill(rect)
      thumbnail?.draw(in: rect)
      ctx.restoreGState()
      if c.moreImages > 0 {
        let s = "+\(c.moreImages)", font = UIFont.systemFont(ofSize: 11, weight: .semibold)
        let w = ceil((s as NSString).size(withAttributes: [.font: font]).width) + 10
        let pill = CGRect(x: rect.maxX - 4 - w, y: rect.maxY - 20, width: w, height: 16)
        rgb(0x16161A).withAlphaComponent(0.8).setFill()
        UIBezierPath(roundedRect: pill, cornerRadius: 8).fill()
        put(s, font, rgb(0xECEAF2), CGRect(x: pill.minX + 5, y: pill.minY + 1, width: w, height: 14))
      }
      textWidth -= fit.width + 10
    }

    guard !c.text.isEmpty else { return }
    let total = lineCount(text, textWidth, lineHeight)
    // Whole lines, so none is cut in half.
    var lines = max(1, ((bottom - top) / lineHeight).rounded(.down))
    let cut = total > lines
    if cut && c.fromStart {
      lines -= 1
      put("Open Rift to read more", .systemFont(ofSize: 13, weight: .medium), rgb(0xA9ACE6), CGRect(x: pad, y: top + lines * lineHeight + 2, width: textWidth, height: 18))
    }
    let box = CGRect(x: pad, y: top, width: textWidth, height: lines * lineHeight)
    ctx.saveGState()
    ctx.clip(to: box)
    if cut && c.fromStart {
      text.draw(with: box, options: options.union(.truncatesLastVisibleLine), context: nil)
    } else {
      // While Claude writes, the newest lines matter: the oldest run off the top.
      let height = total * lineHeight
      text.draw(with: CGRect(x: box.minX, y: cut ? box.maxY - height : box.minY, width: textWidth, height: height), options: options, context: nil)
    }
    ctx.restoreGState()
  }

  private static let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

  private static func lineCount(_ text: NSAttributedString, _ width: CGFloat, _ height: CGFloat) -> CGFloat {
    (text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: options, context: nil).height / height).rounded()
  }

  /// The step's box above `bottom`, in the room the message leaves: the message keeps three lines (two
  /// when crowded); the command comes first, then its description, the files it names, and more lines
  /// of the command. Returns the new bottom for the message.
  private static func paint(_ step: ChatPip.Content.Step, _ ctx: CGContext, top: CGFloat, bottom: CGFloat, messageLines: CGFloat, hasImage: Bool) -> CGFloat {
    let inset: CGFloat = 6, line: CGFloat = 16, row: CGFloat = 17, gap: CGFloat = 8
    func room(_ most: CGFloat) -> CGFloat {
      bottom - top - max(min(messageLines, most) * lineHeight, hasImage ? 60 : 0) - gap - inset * 2
    }
    var left = room(3)
    if left < line { left = room(2) }
    guard left >= line else { return bottom }
    left -= line
    let showTitle = !step.title.isEmpty && left >= row
    if showTitle { left -= row }
    let showFiles = !step.files.isEmpty && left >= row
    if showFiles { left -= row }

    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = line
    style.maximumLineHeight = line
    let detail = NSAttributedString(string: step.detail, attributes: [
      .font: UIFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: rgb(0xECEAF2), .paragraphStyle: style,
    ])
    let width = size.width - pad * 2 - 16
    let lines = max(1, min(1 + (left / line).rounded(.down), lineCount(detail, width, line), 4))
    let height = inset * 2 + lines * line + (showTitle ? row : 0) + (showFiles ? row : 0)
    let box = CGRect(x: pad, y: bottom - height, width: size.width - pad * 2, height: height)
    rgb(0x25252B).setFill()
    UIBezierPath(roundedRect: box, cornerRadius: 7).fill()

    let one = NSMutableParagraphStyle()
    one.lineBreakMode = .byTruncatingTail
    func put(_ s: String, _ color: UIColor, _ y: CGFloat) {
      (s as NSString).draw(in: CGRect(x: box.minX + 8, y: y, width: width, height: row), withAttributes: [.font: UIFont.systemFont(ofSize: 12.5), .foregroundColor: color, .paragraphStyle: one])
    }
    var y = box.minY + inset
    if showTitle {
      put(step.title, rgb(0x9D9BA9), y)
      y += row
    }
    detail.draw(with: CGRect(x: box.minX + 8, y: y, width: width, height: lines * line), options: options.union(.truncatesLastVisibleLine), context: nil)
    if showFiles { put(step.files, rgb(0xA9ACE6), y + lines * line + 1) }
    return box.minY - gap
  }

  static func sample(_ c: ChatPip.Content, textAlpha: CGFloat = 1, thumbnail: UIImage? = nil) -> CMSampleBuffer? {
    guard let buffer = pixels(c, textAlpha: textAlpha, thumbnail: thumbnail) else { return nil }
    var format: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
    guard let format else { return nil }
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
    guard let sample else { return nil }
    if let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(all) > 0 {
      let dict = unsafeBitCast(CFArrayGetValueAtIndex(all, 0), to: CFMutableDictionary.self)
      CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }
    return sample
  }
}
