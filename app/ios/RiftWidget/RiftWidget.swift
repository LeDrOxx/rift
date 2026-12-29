import AppIntents
import Network
import SwiftUI
import WidgetKit

/// Runs one tile's action on the computer, without opening Rift.
struct RunActionIntent: AppIntent {
  static let title: LocalizedStringResource = "Run Rift action"
  static let isDiscoverable = false
  /// Running things on the computer needs an unlocked phone.
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

  @Parameter(title: "Action") var id: String

  init() {}
  init(id: String) { self.id = id }

  func perform() async throws -> some IntentResult {
    TileStatus.set(await WidgetClient.run(id), for: id)
    return .result()
  }
}

/// The result of a tile's last tap, shown in place of its name for a while.
struct TileStatus: Codable {
  var text: String
  var failed: Bool
  var at: Date

  /// Successes only flash; a failure stays long enough to be noticed.
  var until: Date { at.addingTimeInterval(failed ? 600 : 5) }

  private static let key = "status"

  static func all() -> [String: TileStatus] {
    guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
    return (try? JSONDecoder().decode([String: TileStatus].self, from: data)) ?? [:]
  }

  static func set(_ result: (text: String, failed: Bool), for id: String) {
    var all = all().filter { $0.value.until > .now }
    all[id] = TileStatus(text: result.text, failed: result.failed, at: .now)
    UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: key)
  }
}

enum WidgetClient {
  static func run(_ id: String) async -> (text: String, failed: Bool) {
    guard let config = WidgetStore.load(), let url = URL(string: config.url) else { return ("Open Rift", true) }
    do {
      let body = try JSONSerialization.data(withJSONObject: ["id": id])
      // Sent once, never retried: the computer may have run it even if the answer got lost.
      let (status, data) = try await post(url, config, body)
      switch status {
      case 200:
        let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        switch reply?["state"] as? String {
        // Controls say what they left behind ("Muted").
        case "done": return (reply?["result"] as? String ?? "Done", false)
        case "running": return ("Started", false)
        case "stopped": return ("Stopped", false)
        default: return ("Failed", true)
        }
      case 429: return ("Wait a minute", true)
      default: return ("Open Rift", true)
      }
    } catch {
      return ("Offline", true)
    }
  }

  private static func post(_ url: URL, _ config: WidgetConfig, _ body: Data) async throws -> (Int, Data) {
    let timeout: TimeInterval = 12  // the agent answers within 6 s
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
    let tiles = WidgetStore.load()?.tiles ?? []
    let status = TileStatus.all().filter { $0.value.until > .now }
    // One entry now, and one each time a result has been shown long enough.
    let dates = [Date.now] + Set(status.values.map(\.until)).sorted()
    let entries = dates.map { d in Entry(date: d, tiles: tiles, status: status.filter { $0.value.until > d }) }
    completion(Timeline(entries: entries, policy: .never))
  }

  static let samples = [
    WidgetConfig.Tile(id: "1", name: "Lock", icon: "lock", open: false),
    WidgetConfig.Tile(id: "2", name: "Display off", icon: "monitor", open: false),
    WidgetConfig.Tile(id: "3", name: "Mute", icon: "volume-off", open: false),
    WidgetConfig.Tile(id: "4", name: "Backup", icon: "cloud-upload", open: false),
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
        .foregroundStyle(status.map { $0.failed ? Palette.error : Palette.ok } ?? Palette.text)
        .invalidatableContent()
    }
    .padding(4)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Palette.tile, in: RoundedRectangle(cornerRadius: 14))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(status.map { "\(tile.name), \($0.text)" } ?? tile.name)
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
      .configurationDisplayName("Actions")
      .description("Run actions on your computer.")
      .supportedFamilies([.systemSmall, .systemMedium])
      .contentMarginsDisabled()
  }
}
