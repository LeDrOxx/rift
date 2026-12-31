import AVFoundation
import AVKit
import Flutter
import ImageIO
import UIKit

/// The floating chat window. iOS only floats video, so the chat's status and latest text are drawn
/// into video frames here: Flutter can't render while the app is in the background.
final class ChatPip: NSObject {
  /// The JSON of `PipSnapshot` (`pip.dart`), which explains the fields.
  struct Content: Equatable {
    struct Row: Equatable {
      let kind: String
      let label: String
      let text: String
      let files: String
      let added: Int
      let removed: Int
      let mono: Bool
      let failed: Bool

      init(_ a: [String: Any]) {
        kind = a["kind"] as? String ?? "tool"
        label = a["label"] as? String ?? ""
        text = a["text"] as? String ?? ""
        files = a["files"] as? String ?? ""
        added = a["added"] as? Int ?? 0
        removed = a["removed"] as? Int ?? 0
        mono = a["mono"] as? Bool ?? false
        failed = a["failed"] as? Bool ?? false
      }
    }

    var title = ""
    var status = ""
    var tone = ""
    var rows: [Row] = []
    var latest = -1
    var hidden = 0
    var message = -1
    var fromStart = false
    /// Changed files: label, files, added and removed.
    var changes: Row?
    var image: String?
    var moreImages = 0
    /// Icon ids by file name.
    var icons: [String: String] = [:]
    var since: Date?
    var minimal = false

    init() {}
    init(_ a: [String: Any]) {
      title = a["title"] as? String ?? ""
      status = a["status"] as? String ?? ""
      tone = a["tone"] as? String ?? ""
      rows = (a["rows"] as? [[String: Any]] ?? []).map(Row.init)
      latest = min(a["latest"] as? Int ?? -1, rows.count - 1)
      hidden = a["hidden"] as? Int ?? 0
      message = a["message"] as? Int ?? -1
      fromStart = a["fromStart"] as? Bool ?? false
      changes = (a["changes"] as? [String: Any]).map(Row.init)
      image = a["image"] as? String
      moreImages = a["moreImages"] as? Int ?? 0
      icons = a["icons"] as? [String: String] ?? [:]
      minimal = a["minimal"] as? Bool ?? false
      since = (a["since"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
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
  /// The last frame without its dot, and the time it shows.
  private var base: CVPixelBuffer?
  private var baseTime = ""
  private var thumbnail: (ref: String, image: UIImage)?
  /// File icons by id. Flutter makes each one once, while it can.
  private var icons: [String: UIImage] = [:]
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
      let newMessage = next.message != content.message && next.latest >= 0
      let reshaped = next.minimal != content.minimal
      content = next
      if reshaped { reshape() }
      if newMessage && active { fadeIn() } else { draw() }
      result(nil)
    case "icon":
      if let args = call.arguments as? [String: Any], let id = args["id"] as? String, let data = (args["bytes"] as? FlutterStandardTypedData)?.data {
        icons[id] = ChatPipFrame.thumbnail(data)
      }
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
    let view = UIView(frame: CGRect(origin: CGPoint(x: 0, y: window.safeAreaInsets.top), size: ChatPipFrame.size(content)))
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

  /// The floating window takes its shape from the layer.
  private func reshape() {
    guard let source, let layer else { return }
    source.frame.size = ChatPipFrame.size(content)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.frame = source.bounds
    CATransaction.commit()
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
    base = nil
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
    guard layer != nil else { return }
    base = ChatPipFrame.pixels(content, textAlpha: textAlpha, thumbnail: thumbnail?.ref == content.image ? thumbnail?.image : nil, icons: icons)
    baseTime = content.since.map { ChatPipFrame.elapsed($0) } ?? ""
    show()
  }

  /// The dot pulses while Claude works, so a long step doesn't look stuck. The rest is drawn again
  /// only when it changes.
  private func tick() {
    guard content.tone == "working" else { return }
    if let since = content.since, ChatPipFrame.elapsed(since) != baseTime { draw() } else { show() }
  }

  private func show() {
    guard let layer, let base, let frame = ChatPipFrame.sample(base, content, dot: active && content.tone == "working" ? ChatPipFrame.pulse() : 1) else { return }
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
    clock = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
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
  static func size(_ c: ChatPip.Content) -> CGSize { CGSize(width: 300, height: c.minimal ? 150 : 250) }
  private static let scale: CGFloat = 3
  private static let pad: CGFloat = 13
  private static let top: CGFloat = 37
  private static let line: CGFloat = 18
  private static let row: CGFloat = 17
  private static let code: CGFloat = 16
  private static let gap: CGFloat = 3
  private static let inset: CGFloat = 5
  private static let iconSize: CGFloat = 13
  private static let more = "Open Rift to read more"

  private static let text = rgb(0xECEAF2)
  private static let dim = rgb(0x9D9BA9)
  private static let accent = rgb(0xA9ACE6)
  private static let failure = rgb(0xEF6B6B)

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

  /// How visible the dot is now: down and up again every 1.2 seconds.
  static func pulse(_ now: Date = Date()) -> CGFloat {
    0.575 + 0.425 * CGFloat(cos(now.timeIntervalSinceReferenceDate / 1.2 * 2 * .pi))
  }

  /// A new frame to draw in, scaled to points from the top left.
  private static func canvas(_ size: CGSize, _ body: (CGContext, CVPixelBuffer) -> Void) -> CVPixelBuffer? {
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
    body(ctx, buffer)
    return buffer
  }

  /// `base` with the status dot on it. The frame before may still be on screen, so it's a copy.
  static func dotted(_ base: CVPixelBuffer, _ c: ChatPip.Content, dot: CGFloat) -> CVPixelBuffer? {
    canvas(size(c)) { ctx, buffer in
      CVPixelBufferLockBaseAddress(base, .readOnly)
      defer { CVPixelBufferUnlockBaseAddress(base, .readOnly) }
      guard let from = CVPixelBufferGetBaseAddress(base), let to = CVPixelBufferGetBaseAddress(buffer), CVPixelBufferGetDataSize(base) == CVPixelBufferGetDataSize(buffer) else { return }
      memcpy(to, from, CVPixelBufferGetBytesPerRow(base) * CVPixelBufferGetHeight(base))
      tint(c.tone).withAlphaComponent(dot).setFill()
      ctx.fillEllipse(in: CGRect(x: pad, y: 15.5, width: 8, height: 8))
    }
  }

  /// Everything but the dot.
  static func pixels(_ c: ChatPip.Content, textAlpha: CGFloat = 1, thumbnail: UIImage? = nil, icons: [String: UIImage] = [:]) -> CVPixelBuffer? {
    canvas(size(c)) { ctx, _ in paint(c, ctx, textAlpha, thumbnail, icons) }
  }

  // MARK: Layout

  /// A row in its place: how much of it shows.
  struct Piece {
    var row: ChatPip.Content.Row?
    var height: CGFloat
    var lines = 1
    /// Show the last lines rather than the first.
    var tail = false
    var title = false
    var files = false
    /// Text of its own, instead of a row.
    var note = ""
    var latest = false
  }

  private static let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
  private static let messageFont = UIFont.systemFont(ofSize: 14)
  private static let small = UIFont.systemFont(ofSize: 12.5)
  private static let mono = UIFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  private static let plainStep = UIFont.systemFont(ofSize: 13)

  private static func wrapped(_ s: String, _ font: UIFont, _ color: UIColor, _ lineHeight: CGFloat) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = lineHeight
    style.maximumLineHeight = lineHeight
    return NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
  }

  /// UIKit puts text at the bottom of a taller line: moving it up by this centers it. (A baseline
  /// offset would shrink the lines.)
  private static func lift(_ font: UIFont, _ lineHeight: CGFloat) -> CGFloat { max(0, (lineHeight - font.lineHeight) / 2) }

  private static func count(_ s: String, _ font: UIFont, _ lineHeight: CGFloat, _ width: CGFloat) -> CGFloat {
    let bounds = wrapped(s, font, text, lineHeight).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: options, context: nil)
    return max(1, (bounds.height / lineHeight).rounded())
  }

  /// Fits the rows into `room`: the newest message keeps three lines, the newest steps after it come
  /// next, then the rest of the message, then what came before.
  static func arrange(_ c: ChatPip.Content, width: CGFloat, room: CGFloat) -> [Piece] {
    let after = Array(c.rows[(c.latest + 1)...])
    let total = c.latest < 0 ? 0 : count(c.rows[c.latest].text, messageFont, line, width)
    let kept = c.latest < 0 ? 0 : min(total, 3) * line + gap
    var left = room - kept
    var hidden = c.hidden
    var below: [Piece] = []
    for k in after.indices.reversed() {
      guard let p = fit(after[k], width, left - (k > 0 || hidden > 0 ? row + gap : 0), stepLines: after.count > 1 ? 2 : 4) else {
        hidden += k + 1
        break
      }
      below.insert(p, at: 0)
      left -= p.height + gap
    }
    if hidden > 0 {
      below.insert(Piece(height: row, note: "+\(hidden) earlier step\(hidden == 1 ? "" : "s")"), at: 0)
      left -= row + gap
    }
    guard c.latest >= 0 else { return below }

    left += kept
    let lines = max(1, min(total, (left / line).rounded(.down)))
    let cut = total > lines
    let hint = cut && c.fromStart && lines > 1
    let shown = hint ? lines - 1 : lines
    var message = [Piece(row: c.rows[c.latest], height: shown * line, lines: Int(shown), tail: cut && !c.fromStart && after.isEmpty, latest: true)]
    if hint { message.append(Piece(height: line - gap, note: more)) }
    left -= lines * line + gap
    var above: [Piece] = []
    for r in c.rows[..<c.latest].reversed() {
      guard let p = fit(r, width, left) else { break }
      above.insert(p, at: 0)
      left -= p.height + gap
    }
    return above + message + below
  }

  private static func fit(_ r: ChatPip.Content.Row, _ width: CGFloat, _ room: CGFloat, stepLines: CGFloat = 4) -> Piece? {
    switch r.kind {
    case "message":
      let lines = min(count(r.text, messageFont, line, width), 2, (room / line).rounded(.down))
      return lines < 1 ? nil : Piece(row: r, height: lines * line, lines: Int(lines))
    case "step":
      // The command first, then its description, the files it names, and more of its lines.
      var left = room - inset * 2 - code
      guard left >= 0 else { return nil }
      let title = !r.label.isEmpty && left >= row
      if title { left -= row }
      let files = !r.files.isEmpty && left >= row
      if files { left -= row }
      let lines = min(1 + (left / code).rounded(.down), stepLines, count(r.text, r.mono ? mono : plainStep, code, width - 16))
      return Piece(row: r, height: inset * 2 + lines * code + (title ? row : 0) + (files ? row : 0), lines: Int(lines), title: title, files: files)
    default:
      return room < row ? nil : Piece(row: r, height: row)
    }
  }

  // MARK: Drawing

  /// Draws one line and returns its width; `right` aligns it to end at `x`.
  @discardableResult
  private static func put(_ s: String, _ font: UIFont, _ color: UIColor, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = row, right: Bool = false) -> CGFloat {
    guard width > 0 else { return 0 }
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
    let w = min(width, ceil((s as NSString).size(withAttributes: attributes).width))
    let h = font.lineHeight
    (s as NSString).draw(in: CGRect(x: right ? x - w : x, y: y + (height - h) / 2, width: w, height: h + 1), withAttributes: attributes)
    return w
  }

  /// File names on one line, each with its icon, as far as they fit.
  private static func putFiles(_ files: String, _ font: UIFont, _ color: UIColor, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ icon: (String) -> UIImage?) {
    var x = x
    let end = x + width
    for name in files.components(separatedBy: "\n") {
      guard end - x >= 30 else { return }
      if let image = icon(name) {
        image.draw(in: CGRect(x: x, y: y + (row - iconSize) / 2, width: iconSize, height: iconSize))
        x += iconSize + 4
      }
      x += put(name, font, color, x, y, end - x) + 9
    }
  }

  /// "+12 −3", ending at `x`; returns where it starts.
  private static func counts(_ r: ChatPip.Content.Row, _ x: CGFloat, _ y: CGFloat) -> CGFloat {
    var x = x
    let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    for (n, sign, color) in [(r.removed, "−", 0xE5776B), (r.added, "+", 0x7FC89A)] where n > 0 {
      x -= put(sign + String(n), font, rgb(color), x, y, 80, right: true) + 6
    }
    return x
  }

  private static func paint(_ c: ChatPip.Content, _ ctx: CGContext, _ textAlpha: CGFloat, _ thumbnail: UIImage?, _ icons: [String: UIImage]) {
    let size = size(c)
    rgb(0x16161A).setFill()
    ctx.fill(CGRect(origin: .zero, size: size))
    let width = size.width - pad * 2, right = size.width - pad
    let icon = { (name: String) in c.icons[name].flatMap { icons[$0] } }

    // The status first, then the time; the project's name takes what's left.
    let statusFont = UIFont.systemFont(ofSize: 16, weight: .semibold)
    var end = right
    if let since = c.since { end -= put(elapsed(since), .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular), dim, right, 11, 70, right: true) + 8 }
    let status = put(c.status, statusFont, tint(c.tone), pad + 15, 9, end - pad - 15, 21)
    let room = end - pad - 15 - status - 10
    if room >= 40 { put(c.title, small, dim, end, 11, room, right: true) }

    var bottom = size.height - 11
    if let changes = c.changes {
      bottom -= row
      let x = counts(changes, right, bottom)
      let label = changes.label.isEmpty ? 0 : put(changes.label, small, dim, pad, bottom, 90) + 8
      putFiles(changes.files, small, text, pad + label, bottom, x - pad - label - 4, icon)
      bottom -= 6
      rgb(0x303038).setFill()
      ctx.fill(CGRect(x: pad, y: bottom, width: width, height: 1))
      bottom -= 6
    }

    var body = width
    if c.image != nil {
      // An empty box until it's loaded.
      var fit = CGSize(width: 56, height: 56)
      if let thumbnail, thumbnail.size.width > 0, thumbnail.size.height > 0 {
        let k = min(100 / thumbnail.size.width, min(150, bottom - top - 3) / thumbnail.size.height)
        fit = CGSize(width: thumbnail.size.width * k, height: thumbnail.size.height * k)
      }
      let box = CGRect(origin: CGPoint(x: right - fit.width, y: top + 3), size: fit)
      ctx.saveGState()
      UIBezierPath(roundedRect: box, cornerRadius: 6).addClip()
      rgb(0x25252B).setFill()
      ctx.fill(box)
      thumbnail?.draw(in: box)
      ctx.restoreGState()
      if c.moreImages > 0 {
        let s = "+\(c.moreImages)", font = UIFont.systemFont(ofSize: 11, weight: .semibold)
        let w = ceil((s as NSString).size(withAttributes: [.font: font]).width)
        let pill = CGRect(x: box.maxX - 14 - w, y: box.maxY - 20, width: w + 10, height: 16)
        rgb(0x16161A).withAlphaComponent(0.8).setFill()
        UIBezierPath(roundedRect: pill, cornerRadius: 8).fill()
        put(s, font, text, pill.minX + 5, pill.minY, w, 16)
      }
      body -= fit.width + 10
    }

    var y = top
    for p in arrange(c, width: body, room: bottom - top) {
      defer { y += p.height + gap }
      guard let r = p.row else {
        put(p.note, small, p.note == more ? accent : dim, pad, y, body)
        continue
      }
      switch r.kind {
      case "message":
        let box = CGRect(x: pad, y: y, width: body, height: p.height)
        let s = wrapped(r.text, messageFont, p.latest ? text.withAlphaComponent(textAlpha) : dim, line)
        let up = lift(messageFont, line)
        ctx.saveGState()
        ctx.clip(to: box)
        if p.tail {
          let height = count(r.text, messageFont, line, body) * line
          s.draw(with: CGRect(x: pad, y: box.maxY - height - up, width: body, height: height), options: options, context: nil)
        } else {
          s.draw(with: box.offsetBy(dx: 0, dy: -up), options: options.union(.truncatesLastVisibleLine), context: nil)
        }
        ctx.restoreGState()
      case "step":
        rgb(0x25252B).setFill()
        UIBezierPath(roundedRect: CGRect(x: pad, y: y, width: body, height: p.height), cornerRadius: 7).fill()
        var at = y + inset
        if p.title {
          put(r.label, small, r.failed ? failure : dim, pad + 8, at, body - 16)
          at += row
        }
        let height = CGFloat(p.lines) * code
        let font = r.mono ? mono : plainStep
        wrapped(r.text, font, text, code).draw(with: CGRect(x: pad + 8, y: at - lift(font, code), width: body - 16, height: height), options: options.union(.truncatesLastVisibleLine), context: nil)
        if p.files { putFiles(r.files, small, accent, pad + 8, at + height, body - 16, icon) }
      default:
        let end = counts(r, pad + body, y)
        let label = put(r.label, small, r.failed ? failure : r.kind == "user" ? accent : dim, pad, y, 90)
        let color = text.withAlphaComponent(0.85), x = pad + label + 7, room = end - pad - label - 9
        if r.text.isEmpty { putFiles(r.files, small, color, x, y, room, icon) } else { put(r.text, r.mono ? mono : small, color, x, y, room) }
      }
    }
  }

  static func sample(_ base: CVPixelBuffer, _ c: ChatPip.Content, dot: CGFloat) -> CMSampleBuffer? {
    guard let buffer = dotted(base, c, dot: dot) else { return nil }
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
