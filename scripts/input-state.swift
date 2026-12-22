// input-state: checks the Mac's system-wide input state when window dragging breaks
// (for example, Chromium/Electron windows that won't move). Prints:
//   - pressed mouse buttons and modifier flags (combined session state and HID state)
//   - every installed event tap (owner, mask, mode, latency), flagging active mouse-button taps
//     and slow ones. Run it once while things work to get a baseline to compare against.
//   - running simulator/emulator processes
//
//   swift scripts/input-state.swift              report
//   swift scripts/input-state.swift --recover    post mouse-ups + clear modifiers, then report again
//   swift scripts/input-state.swift --json       report as JSON
//   --avg-us N / --max-us N                      latency thresholds (default 5000 / 250000 µs)
//
// Read-only unless --recover is given. --recover posts through a private event source, so it
// doesn't touch the real keyboard's state.

import CoreGraphics
import Darwin
import Foundation

// ---- args ----------------------------------------------------------------------------------------

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool { if let i = args.firstIndex(of: name) { args.remove(at: i); return true }; return false }
func number(_ name: String, _ def: Double) -> Double {
  guard let i = args.firstIndex(of: name), i + 1 < args.count, let v = Double(args[i + 1]) else { return def }
  args.removeSubrange(i...i + 1)
  return v
}
let recover = flag("--recover")
let asJSON = flag("--json")
let avgLimit = number("--avg-us", 5000)
let maxLimit = number("--max-us", 250_000)
if flag("--help") || flag("-h") || !args.isEmpty {
  print("usage: swift scripts/input-state.swift [--recover] [--json] [--avg-us N] [--max-us N]")
  exit(args.isEmpty ? 0 : 2)
}

// ---- state ---------------------------------------------------------------------------------------

let buttons: [(String, CGMouseButton)] = [("left", .left), ("right", .right), ("center", .center)]

let flagNames: [(String, CGEventFlags)] = [
  ("capsLock", .maskAlphaShift), ("shift", .maskShift), ("control", .maskControl), ("option", .maskAlternate),
  ("command", .maskCommand), ("help", .maskHelp), ("fn", .maskSecondaryFn), ("numericPad", .maskNumericPad),
]

func decodeFlags(_ f: CGEventFlags) -> [String] {
  var out = flagNames.filter { f.contains($0.1) }.map { $0.0 }
  // 0x100 (kCGEventFlagMaskNonCoalesced) is always set on real events; don't report it as stuck.
  let known = flagNames.reduce(UInt64(0x100)) { $0 | $1.1.rawValue }
  let rest = f.rawValue & ~known & 0xffff_0000
  if rest != 0 { out.append(String(format: "0x%llx", rest)) }
  return out
}

/// Modifiers that count as "held" (caps lock is a toggle, not a stuck key).
let heldMask: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]

struct SourceState: Codable {
  var buttons: [String: Bool]
  var flagsHex: String
  var flags: [String]
}

func readState(_ s: CGEventSourceStateID) -> SourceState {
  var b: [String: Bool] = [:]
  for (n, btn) in buttons { b[n] = CGEventSource.buttonState(s, button: btn) }
  let f = CGEventSource.flagsState(s)
  return SourceState(buttons: b, flagsHex: String(format: "0x%llx", f.rawValue), flags: decodeFlags(f))
}

// ---- event taps ----------------------------------------------------------------------------------

let eventNames: [(String, CGEventType)] = [
  ("leftMouseDown", .leftMouseDown), ("leftMouseUp", .leftMouseUp), ("leftMouseDragged", .leftMouseDragged),
  ("rightMouseDown", .rightMouseDown), ("rightMouseUp", .rightMouseUp), ("rightMouseDragged", .rightMouseDragged),
  ("otherMouseDown", .otherMouseDown), ("otherMouseUp", .otherMouseUp), ("otherMouseDragged", .otherMouseDragged),
  ("mouseMoved", .mouseMoved), ("scrollWheel", .scrollWheel),
  ("keyDown", .keyDown), ("keyUp", .keyUp), ("flagsChanged", .flagsChanged),
  ("tabletPointer", .tabletPointer), ("tabletProximity", .tabletProximity),
]
let buttonEvents: [CGEventType] = [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
                                   .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged]
func bit(_ t: CGEventType) -> UInt64 { 1 << UInt64(t.rawValue) }

func decodeMask(_ m: UInt64) -> [String] {
  if m == UInt64.max { return ["ALL"] }
  var out = eventNames.filter { m & bit($0.1) != 0 }.map { $0.0 }
  let known = eventNames.reduce(UInt64(0)) { $0 | bit($1.1) }
  let rest = m & ~known
  if rest != 0 { out.append(String(format: "other 0x%llx", rest)) }
  return out
}

func processName(_ pid: pid_t) -> String {
  if pid <= 0 { return pid == 0 ? "(all)" : "?" }
  var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
  if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
    let p = String(cString: path)
    // Show the app bundle name when there is one ("Foo.app"), else the binary name.
    if let r = p.range(of: ".app/") { return (String(p[..<r.lowerBound]) as NSString).lastPathComponent + ".app" }
    return (p as NSString).lastPathComponent
  }
  var name = [CChar](repeating: 0, count: 256)
  if proc_name(pid, &name, UInt32(name.count)) > 0 { return String(cString: name) }
  return "? (exited or no access)"
}

func tapPointName(_ p: CGEventTapLocation) -> String {
  switch p {
  case .cghidEventTap: return "HID"
  case .cgSessionEventTap: return "session"
  case .cgAnnotatedSessionEventTap: return "annotated-session"
  @unknown default: return "point-\(p.rawValue)"
  }
}

struct Tap: Codable {
  var id: UInt32
  var tapPoint: String
  var ownerPid: Int32
  var owner: String
  var targetPid: Int32
  var target: String
  var enabled: Bool
  var mode: String
  var maskHex: String
  var events: [String]
  var minUsec: Float
  var avgUsec: Float
  var maxUsec: Float
  var warnings: [String]
}

func readTaps() -> (taps: [Tap], error: String?) {
  var count: UInt32 = 0
  var err = CGGetEventTapList(0, nil, &count)
  guard err == .success else { return ([], "CGGetEventTapList failed (\(err.rawValue))") }
  if count == 0 { return ([], nil) }
  var list = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count) + 8)
  err = CGGetEventTapList(UInt32(list.count), &list, &count)
  guard err == .success else { return ([], "CGGetEventTapList failed (\(err.rawValue))") }
  return (list.prefix(Int(count)).map { t in
    let active = t.options != .listenOnly
    let mouseButtons = buttonEvents.contains { t.eventsOfInterest & bit($0) != 0 }
    var w: [String] = []
    if t.enabled && active && mouseButtons { w.append("ACTIVE MOUSE TAP") }
    if Double(t.avgUsecLatency) >= avgLimit || Double(t.maxUsecLatency) >= maxLimit { w.append("HIGH LATENCY") }
    return Tap(
      id: t.eventTapID, tapPoint: tapPointName(t.tapPoint),
      ownerPid: t.tappingProcess, owner: processName(t.tappingProcess),
      targetPid: t.processBeingTapped, target: processName(t.processBeingTapped),
      enabled: t.enabled, mode: active ? "active" : "listen-only",
      maskHex: String(format: "0x%llx", t.eventsOfInterest), events: decodeMask(t.eventsOfInterest),
      minUsec: t.minUsecLatency, avgUsec: t.avgUsecLatency, maxUsec: t.maxUsecLatency, warnings: w)
  }, nil)
}

// ---- related processes ---------------------------------------------------------------------------

func relatedProcesses() -> [String] {
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/bin/ps")
  p.arguments = ["-axo", "pid=,comm="]
  let pipe = Pipe()
  p.standardOutput = pipe
  guard (try? p.run()) != nil else { return [] }
  let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
  p.waitUntilExit()
  let patterns = ["qemu-system", "Simulator.app", "idb_companion", "/.rift/runtime/", "Rift Agent.app"]
  return out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    .filter { l in patterns.contains { l.contains($0) } }
}

// ---- recover -------------------------------------------------------------------------------------

func doRecover() {
  guard let src = CGEventSource(stateID: .privateState) else { print("could not create event source"); return }
  let at = CGEvent(source: nil)?.location ?? .zero
  let ups: [(CGEventType, CGMouseButton)] = [(.leftMouseUp, .left), (.rightMouseUp, .right), (.otherMouseUp, .center)]
  for (type, btn) in ups where CGEventSource.buttonState(.combinedSessionState, button: btn) {
    CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: at, mouseButton: btn)?.post(tap: .cghidEventTap)
  }
  // Always post the left-up: harmless if nothing is down, and the documented fix for stuck drags.
  CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
  if let e = CGEvent(source: src) {
    e.type = .flagsChanged
    e.flags = []
    e.post(tap: .cghidEventTap)
  }
  usleep(200_000)
}

// ---- report --------------------------------------------------------------------------------------

struct Report: Codable {
  var combined: SourceState
  var hid: SourceState
  var taps: [Tap]
  var tapError: String?
  var processes: [String]
  var recovered: Bool
}

func report() -> Report {
  let t = readTaps()
  return Report(combined: readState(.combinedSessionState), hid: readState(.hidSystemState),
                taps: t.taps, tapError: t.error, processes: relatedProcesses(), recovered: recover)
}

func stuck(_ s: SourceState) -> (buttons: [String], flags: [String]) {
  let b = s.buttons.filter { $0.value }.map { $0.key }.sorted()
  let f = decodeFlags(CGEventFlags(rawValue: UInt64(s.flagsHex.dropFirst(2), radix: 16) ?? 0).intersection(heldMask))
  return (b, f)
}

func printReport(_ r: Report) {
  func line(_ name: String, _ s: SourceState) {
    let b = buttons.map { "\($0.0)=\(s.buttons[$0.0]! ? "DOWN" : "up")" }.joined(separator: " ")
    print("  \(name.padding(toLength: 9, withPad: " ", startingAt: 0)) \(b)   flags \(s.flagsHex) [\(s.flags.joined(separator: ", "))]")
  }
  print("Input state")
  line("combined", r.combined)
  line("hid", r.hid)

  print("\nEvent taps (\(r.taps.count))")
  if let e = r.tapError { print("  \(e)") }
  for t in r.taps {
    let warn = t.warnings.isEmpty ? "" : "  ⚠ " + t.warnings.joined(separator: ", ⚠ ")
    // Disabled taps are common (macOS turns off unused accessibility taps); shown, not flagged.
    print("  #\(t.id) \(t.mode) \(t.enabled ? "enabled" : "DISABLED") @\(t.tapPoint)  owner \(t.ownerPid) \(t.owner)  target \(t.target)\(warn)")
    print("     events \(t.maskHex): \(t.events.joined(separator: " "))")
    print(String(format: "     latency µs min %.0f avg %.0f max %.0f", t.minUsec, t.avgUsec, t.maxUsec))
  }

  print("\nSimulator / emulator / Rift processes")
  if r.processes.isEmpty { print("  none") }
  for p in r.processes { print("  \(p)") }

  let s = stuck(r.combined)
  let flagged = r.taps.filter { !$0.warnings.isEmpty }
  print("\nSummary: buttons \(s.buttons.isEmpty ? "ok" : "STUCK (\(s.buttons.joined(separator: ",")))"), " +
        "modifiers \(s.flags.isEmpty ? "ok" : "STUCK (\(s.flags.joined(separator: ",")))"), " +
        "\(flagged.count) flagged tap(s)" +
        (flagged.isEmpty ? "" : ": " + Set(flagged.map { "\($0.owner) (\($0.ownerPid))" }).sorted().joined(separator: ", ")))
  if !s.buttons.isEmpty || !s.flags.isEmpty { print("Try: swift scripts/input-state.swift --recover") }
}

if recover {
  let before = report()
  doRecover()
  let after = report()
  if asJSON {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(data: try! enc.encode(["before": before, "after": after]), encoding: .utf8)!)
  } else {
    print("== before recover"); printReport(before)
    print("\n== after recover (posted mouse-up and cleared modifiers)"); printReport(after)
  }
} else {
  let r = report()
  if asJSON {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(data: try! enc.encode(r), encoding: .utf8)!)
  } else {
    printReport(r)
  }
}
