import AppIntents
import Network
import SwiftUI
import WidgetKit

/// Runs one tile's action on the computer, without opening Rift.
struct RunActionIntent: AppIntent {
  static let title: LocalizedStringResource = "Run on your computer"
  static let isDiscoverable = false
  /// Running things on the computer needs an unlocked phone.
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

  @Parameter(title: "Action") var id: String

  init() {}
  init(id: String) { self.id = id }

  func perform() async throws -> some IntentResult {
    TileStatus.set(await WidgetClient.run(id), for: id)
    if TileStatus.all()[id]?.mark == .running {
      // Show the dot, then stay for as long as iOS lets a tap take: most scripts end within that.
      WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.kind)
      await WidgetClient.update(waitingFor: id, seconds: 15)
    }
    return .result()
  }
}

/// How a tile's action is doing, and what to say about its last tap for a while.
struct TileStatus: Codable {
  enum Mark: String, Codable { case running, done, failed }

  /// Shown in place of the name.
  var text: String?
  var isProblem = false
  var mark: Mark?
  var at = Date.now

  /// Results only flash; a problem stays long enough to be noticed.
  var flashEnds: Date { at.addingTimeInterval(isProblem ? 600 : 5) }

  /// What is left of it at `date`: running and failed stay until something changes.
  func shown(at date: Date) -> TileStatus {
    guard date >= flashEnds else { return self }
    return TileStatus(mark: mark == .done ? nil : mark, at: at)
  }

  private static let key = "status"

  /// What the widget found out by itself.
  static func all() -> [String: TileStatus] {
    guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
    return (try? JSONDecoder().decode([String: TileStatus].self, from: data)) ?? [:]
  }

  static func set(_ status: TileStatus, for id: String) {
    var all = all()
    all[id] = status
    UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: key)
  }

  /// Each tile's status: the widget's own, or the app's where that is newer.
  static func current(_ config: WidgetConfig) -> [String: TileStatus] {
    let own = all()
    let written = Date(timeIntervalSince1970: (config.at ?? 0) / 1000)
    return Dictionary(config.tiles.map { tile in
      if let mine = own[tile.id], mine.at > written { return (tile.id, mine) }
      return (tile.id, TileStatus(mark: tile.run.flatMap { Mark(rawValue: $0) }, at: written))
    }, uniquingKeysWith: { $1 })
  }
}

enum WidgetClient {
  static func run(_ id: String) async -> TileStatus {
    func problem(_ text: String) -> TileStatus { TileStatus(text: text, isProblem: true) }
    guard let config = WidgetStore.load() else { return problem("Open Rift") }
    do {
      // Sent once, never retried: the computer may have run it even if the answer got lost.
      let (status, reply) = try await post(config, "run", ["id": id], timeout: 12)  // answered within 6 s
      switch status {
      case 200:
        switch reply["state"] as? String {
        // Controls say what they left behind ("Muted").
        case "done":
          if let result = reply["result"] as? String { return TileStatus(text: result) }
          return TileStatus(mark: .done)
        case "running": return TileStatus(mark: .running)
        case "stopped": return TileStatus()
        default: return TileStatus(mark: .failed)
        }
      case 429: return problem("Wait a minute")
      default: return problem("Open Rift")
      }
    } catch {
      return problem("Offline")
    }
  }

  /// Asks the computer how the tiles' actions are doing, once `id` ended or after `seconds`.
  static func update(waitingFor id: String?, seconds: Int) async {
    guard let config = WidgetStore.load() else { return }
    var body: [String: Any] = ["wait": seconds]
    if let id { body["id"] = id }
    // Offline: a running action keeps its dot until the computer can be asked.
    guard let (status, reply) = try? await post(config, "state", body, timeout: TimeInterval(seconds) + 6) else { return }
    let runs = status == 200 ? reply["runs"] as? [String: Any] ?? [:] : [:]
    for (id, was) in TileStatus.current(config) where was.mark != .done {
      var mark = (runs[id] as? String).flatMap { TileStatus.Mark(rawValue: $0) }
      if mark == .done && was.mark != .running { mark = nil }
      if mark != was.mark { TileStatus.set(TileStatus(mark: mark), for: id) }
    }
  }

  private static func post(_ config: WidgetConfig, _ what: String, _ body: [String: Any], timeout: TimeInterval) async throws -> (Int, [String: Any]) {
    // The address the app gives ends in /actions/run.
    guard let url = URL(string: config.url)?.deletingLastPathComponent().appendingPathComponent(what) else { throw URLError(.badURL) }
    let json = try JSONSerialization.data(withJSONObject: body)
    let (status, data) = try await send(url, config, json, timeout)
    return (status, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
  }

  private static func send(_ url: URL, _ config: WidgetConfig, _ body: Data, _ timeout: TimeInterval) async throws -> (Int, Data) {
    // By Tailscale IP when it's known, like the app: the name may not resolve outside of it.
    if let ip = config.ip, let host = url.host {
      return try await DirectPost.send(host: host, ip: ip, path: url.path, token: config.token, body: body, timeout: timeout)
    }
    var req = URLRequest(url: url, timeoutInterval: timeout)
    req.httpMethod = "POST"
    req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = body
    let (data, res) = try await URLSession(configuration: .ephemeral).data(for: req)
    return ((res as? HTTPURLResponse)?.statusCode ?? 0, data)
  }
}

/// One HTTPS POST to a known IP address. TLS still asks for, and checks, the certificate of the
/// real host name: only the DNS lookup is skipped.
enum DirectPost {
  static func send(host: String, ip: String, path: String, token: String, body: Data, timeout: TimeInterval) async throws -> (status: Int, body: Data) {
    let tls = NWProtocolTLS.Options()
    sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, host)
    let connection = NWConnection(host: NWEndpoint.Host(ip), port: 443, using: NWParameters(tls: tls))
    // HTTP/1.0: the reply ends with the connection and is never chunked.
    let head = Data("POST \(path) HTTP/1.0\r\nHost: \(host)\r\nAuthorization: Bearer \(token)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n".utf8)
    let request = head + body
    let queue = DispatchQueue(label: "rift.post")
    defer { connection.cancel() }
    let reply: Data = try await withCheckedThrowingContinuation { continuation in
      var finished = false  // only touched on `queue`
      func finish(_ result: Result<Data, Error>) {
        if finished { return }
        finished = true
        continuation.resume(with: result)
      }
      var received = Data()
      func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, ended, error in
          if let data { received.append(data) }
          if ended || received.count > 65536 { return finish(.success(received)) }
          if let error { return finish(.failure(error)) }
          receive()
        }
      }
      connection.stateUpdateHandler = { state in
        switch state {
        case .ready:
          connection.send(content: request, completion: .contentProcessed { if let error = $0 { finish(.failure(error)) } })
          receive()
        // The network or the VPN is still coming up: it goes on by itself, and nothing was sent yet.
        case .waiting(.posix(.ENETDOWN)), .waiting(.posix(.ENETUNREACH)): break
        // Otherwise waiting means it couldn't connect, or didn't trust the certificate.
        case .failed(let error), .waiting(let error): finish(.failure(error))
        case .cancelled: finish(.failure(URLError(.cancelled)))
        default: break
        }
      }
      queue.asyncAfter(deadline: .now() + timeout) { finish(.failure(URLError(.timedOut))) }
      connection.start(queue: queue)
    }
    guard let end = reply.range(of: Data("\r\n\r\n".utf8)),
      let line = String(data: reply[..<end.lowerBound], encoding: .utf8)?.split(separator: "\r\n").first,
      let status = line.split(separator: " ").dropFirst().first.flatMap({ Int($0) })
    else { throw URLError(.badServerResponse) }
    return (status, reply[end.upperBound...])
  }
}

struct Entry: TimelineEntry {
  let date: Date
  let tiles: [WidgetConfig.Tile]
  let status: [String: TileStatus]
}

struct Provider: TimelineProvider {
  func placeholder(in context: Context) -> Entry {
    Entry(date: .now, tiles: Self.samples, status: [:])
  }

  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    let tiles = WidgetStore.load()?.tiles ?? []
    completion(Entry(date: .now, tiles: tiles.isEmpty && context.isPreview ? Self.samples : tiles, status: [:]))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    Task {
      var running = Self.running()
      if !running.isEmpty {
        await WidgetClient.update(waitingFor: nil, seconds: 0)
        running = Self.running()
      }
      let config = WidgetStore.load()
      let status = config.map(TileStatus.current) ?? [:]
      let now = Date.now
      // One entry now, and one each time a result has been shown long enough.
      let dates = [now] + Set(status.values.map(\.flashEnds)).filter { $0 > now }.sorted()
      let entries = dates.map { d in Entry(date: d, tiles: config?.tiles ?? [], status: status.mapValues { $0.shown(at: d) }) }
      // iOS decides when it really asks again; a long job doesn't need it often.
      let next = running.map { now.timeIntervalSince($0.at) < 600 ? 60.0 : 900.0 }.min()
      completion(Timeline(entries: entries, policy: next.map { .after(now.addingTimeInterval($0)) } ?? .never))
    }
  }

  private static func running() -> [TileStatus] {
    WidgetStore.load().map { TileStatus.current($0).values.filter { $0.mark == .running } } ?? []
  }

  static let samples = [
    WidgetConfig.Tile(id: "1", name: "Lock", icon: "lock", open: false, run: nil),
    WidgetConfig.Tile(id: "2", name: "Display off", icon: "monitor", open: false, run: nil),
    WidgetConfig.Tile(id: "3", name: "Mute", icon: "volume-off", open: false, run: nil),
    WidgetConfig.Tile(id: "4", name: "Backup", icon: "cloud-upload", open: false, run: nil),
  ]
}

private enum Palette {
  static let bg = Color(red: 0x16 / 255, green: 0x16 / 255, blue: 0x1A / 255)
  static let tile = Color(red: 0x25 / 255, green: 0x25 / 255, blue: 0x2B / 255)
  static let text = Color(red: 0xEC / 255, green: 0xEA / 255, blue: 0xF2 / 255)
  static let dim = Color(red: 0x9D / 255, green: 0x9B / 255, blue: 0xA9 / 255)
  static let icon = Color(red: 0xA9 / 255, green: 0xAC / 255, blue: 0xE6 / 255)
  static let ok = Color(red: 0x7F / 255, green: 0xC8 / 255, blue: 0x9A / 255)
  static let error = Color(red: 0xEF / 255, green: 0x6B / 255, blue: 0x6B / 255)
}

struct TileView: View {
  let tile: WidgetConfig.Tile
  let status: TileStatus?

  var body: some View {
    VStack(spacing: 4) {
      Image(tile.icon).resizable().renderingMode(.template).frame(width: 24, height: 24)
        .foregroundStyle(Palette.icon).widgetAccentable()
      Text(status?.text ?? tile.name).font(.system(size: 11.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        .foregroundStyle(status?.text == nil ? Palette.text : status?.isProblem == true ? Palette.error : Palette.ok)
        .invalidatableContent()
    }
    .padding(4)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Palette.tile, in: RoundedRectangle(cornerRadius: 14))
    .overlay(alignment: .topTrailing) { mark.padding(8) }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel([tile.name, status?.text ?? status?.mark?.rawValue].compactMap { $0 }.joined(separator: ", "))
  }

  @ViewBuilder private var mark: some View {
    switch status?.mark {
    case .running: Circle().fill(Palette.ok).frame(width: 7, height: 7)
    case .failed: Circle().fill(Palette.error).frame(width: 7, height: 7)
    case .done: Image("check").resizable().renderingMode(.template).frame(width: 13, height: 13).foregroundStyle(Palette.ok)
    case nil: EmptyView()
    }
  }
}

struct ActionsView: View {
  @Environment(\.widgetFamily) private var family
  let entry: Entry

  var body: some View {
    let columns = family == .systemSmall ? 2 : 4
    let tiles = Array(entry.tiles.prefix(columns * 2))
    Group {
      if tiles.isEmpty {
        Text("Open Rift, edit an action and turn on “Show in the home screen widget”.")
          .font(.system(size: 12)).foregroundStyle(Palette.dim).multilineTextAlignment(.center)
      } else {
        VStack(spacing: 8) {
          ForEach(Array(stride(from: 0, to: tiles.count, by: columns)), id: \.self) { start in
            HStack(spacing: 8) {
              ForEach(tiles[start..<min(start + columns, tiles.count)]) { tile($0) }
              // Keep tiles the same width in a row that isn't full.
              if tiles.count > columns {
                ForEach(0..<max(0, start + columns - tiles.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
              }
            }
          }
        }
      }
    }
    .padding(10)
    // Where the whole widget is one link (small, or between tiles), it opens the Actions screen.
    .widgetURL(URL(string: "rift://actions"))
    .containerBackground(Palette.bg, for: .widget)
  }

  @ViewBuilder private func tile(_ t: WidgetConfig.Tile) -> some View {
    let view = TileView(tile: t, status: entry.status[t.id])
    if !t.open {
      Button(intent: RunActionIntent(id: t.id)) { view }.buttonStyle(.plain)
    } else if family != .systemSmall, let url = URL(string: "rift://action/\(t.id)") {
      Link(destination: url) { view }
    } else {
      view  // small widgets can't have links of their own: widgetURL takes the tap
    }
  }
}

@main
struct RiftWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: WidgetStore.kind, provider: Provider()) { ActionsView(entry: $0) }
      .configurationDisplayName("Run on your computer")
      .description("One-tap controls and scripts on your Mac or PC.")
      .supportedFamilies([.systemSmall, .systemMedium])
      .contentMarginsDisabled()
  }
}
