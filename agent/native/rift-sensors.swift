// rift-sensors: prints the Mac's temperature as one JSON line every N seconds (default 2) until
// stdin closes, so it dies with the agent. No root needed.
//
//   {"cpuC":48.2,"state":"nominal"}
//
// `cpuC` is the CPU temperature menu-bar monitors show: the average of the SMC's per-core CPU
// sensors (Apple Silicon `Tpxx`, flt; the cluster `TCxy` ones read ~5 °C lower and are only a
// fallback) or Intel's `TC0P`/`TC0D` (sp78), read from the AppleSMC user
// client without root. Without those it falls back to the average of the die sensors behind
// IOHIDEventSystemClient (private, root-free, looked up with dlsym), which read ~10 °C lower.
// `state` is the public ProcessInfo.thermalState.
//
// Build: swiftc -O -target arm64-apple-macos13 rift-sensors.swift -o rift-sensors

import Foundation
import IOKit


// ---- SMC ----------------------------------------------------------------------------------------

struct SMCVers { var major: UInt8 = 0; var minor: UInt8 = 0; var build: UInt8 = 0; var reserved: UInt8 = 0; var release: UInt16 = 0 }
struct SMCPLimit { var version: UInt16 = 0; var length: UInt16 = 0; var cpu: UInt32 = 0; var gpu: UInt32 = 0; var mem: UInt32 = 0 }
// Explicit tail padding: Swift would otherwise pack the next fields into it (C's struct is 12 bytes).
struct SMCKeyInfo { var dataSize: UInt32 = 0; var dataType: UInt32 = 0; var attributes: UInt8 = 0; var pad: (UInt8, UInt8, UInt8) = (0, 0, 0) }
typealias SMCBytes = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                      UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
/// AppleSMC's SMCKeyData_t (80 bytes).
struct SMCParam {
  var key: UInt32 = 0
  var vers = SMCVers()
  var pLimit = SMCPLimit()
  var keyInfo = SMCKeyInfo()
  var result: UInt8 = 0
  var status: UInt8 = 0
  var data8: UInt8 = 0
  var data32: UInt32 = 0
  var bytes: SMCBytes = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
}

func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
func keyName(_ v: UInt32) -> String { String(bytes: [24, 16, 8, 0].map { UInt8(v >> $0 & 0xff) }, encoding: .ascii) ?? "" }

final class SMC {
  private var conn: io_connect_t = 0
  /// CPU temperature keys with their types, found once.
  private var keys: [(key: UInt32, type: String)] = []

  init?() {
    guard MemoryLayout<SMCParam>.stride == 80 else { return nil }
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
    guard svc != 0 else { return nil }
    defer { IOObjectRelease(svc) }
    guard IOServiceOpen(svc, mach_task_self_, 0, &conn) == kIOReturnSuccess else { return nil }
    guard let count = read(fourCC("#KEY")) else { return nil }
    let n = count.bytes.reduce(0) { $0 << 8 | Int($1) }
    var cores: [(UInt32, String)] = []
    var cluster: [(UInt32, String)] = []
    var intel: [(UInt32, String)] = []
    for i in 0..<min(n, 10000) {
      var p = SMCParam()
      p.data8 = 8 // kSMCGetKeyFromIndex
      p.data32 = UInt32(i)
      guard let o = call(&p) else { continue }
      let name = keyName(o.key)
      let chars = Array(name)
      // Apple Silicon: Tp + two characters (CPU cores), TC + two digits (clusters).
      // Intel: TC0P (proximity) / TC0D (die).
      if chars.count == 4, chars[0] == "T", chars[1] == "p", chars[2].isNumber || chars[2].isLetter, chars[3].isNumber || chars[3].isLetter {
        if let info = read(o.key), info.type == "flt " { cores.append((o.key, info.type)) }
      } else if chars.count == 4, chars[0] == "T", chars[1] == "C", chars[2].isNumber, chars[3].isNumber {
        if let info = read(o.key), info.type == "flt " { cluster.append((o.key, info.type)) }
      } else if name == "TC0P" || name == "TC0D" {
        if let info = read(o.key), info.type == "sp78" { intel.append((o.key, info.type)) }
      }
    }
    keys = (!cores.isEmpty ? cores : !cluster.isEmpty ? cluster : intel).map { (key: $0.0, type: $0.1) }
    if keys.isEmpty { return nil }
  }

  private func call(_ input: inout SMCParam) -> SMCParam? {
    var out = SMCParam()
    var size = MemoryLayout<SMCParam>.stride
    let r = IOConnectCallStructMethod(conn, 2, &input, MemoryLayout<SMCParam>.stride, &out, &size)
    return r == kIOReturnSuccess && out.result == 0 ? out : nil
  }

  private func read(_ key: UInt32) -> (type: String, bytes: [UInt8])? {
    var p = SMCParam()
    p.key = key
    p.data8 = 9 // kSMCGetKeyInfo
    guard let info = call(&p) else { return nil }
    var q = SMCParam()
    q.key = key
    q.keyInfo.dataSize = info.keyInfo.dataSize
    q.data8 = 5 // kSMCReadKey
    guard let o = call(&q) else { return nil }
    let size = min(Int(info.keyInfo.dataSize), 32)
    return (keyName(info.keyInfo.dataType), withUnsafeBytes(of: o.bytes) { Array($0.prefix(size)) })
  }

  func cpuCelsius() -> Double? {
    var values: [Double] = []
    for k in keys {
      guard let v = read(k.key) else { continue }
      var c: Double
      if k.type == "flt ", v.bytes.count == 4 {
        c = Double(v.bytes.withUnsafeBytes { $0.load(as: Float.self) })
      } else if k.type == "sp78", v.bytes.count == 2 {
        c = Double(Int16(bitPattern: UInt16(v.bytes[0]) << 8 | UInt16(v.bytes[1]))) / 256
      } else { continue }
      if c > 5 && c < 130 { values.append(c) }
    }
    guard !values.isEmpty else { return nil }
    return values.reduce(0, +) / Double(values.count)
  }
}

// ---- HID sensors (fallback) -----------------------------------------------------------------------

// Raw pointers for the private CF types; ownership is handled by hand (Copy/Create → release).
typealias Ref = UnsafeMutableRawPointer
typealias ClientCreate = @convention(c) (CFAllocator?) -> Ref?
typealias ClientSetMatching = @convention(c) (Ref, CFDictionary) -> Int32
typealias ClientCopyServices = @convention(c) (Ref) -> Unmanaged<CFArray>?
typealias ServiceCopyProperty = @convention(c) (Ref, CFString) -> Unmanaged<CFTypeRef>?
typealias ServiceCopyEvent = @convention(c) (Ref, Int64, Int32, Int64) -> Ref?
typealias EventGetFloat = @convention(c) (Ref, Int32) -> Double

let kIOHIDEventTypeTemperature: Int64 = 15
let temperatureField = Int32(kIOHIDEventTypeTemperature << 16)

final class Sensors {
  private let copyProperty: ServiceCopyProperty
  private let copyEvent: ServiceCopyEvent
  private let getFloat: EventGetFloat
  private let services: [Ref]
  /** Kept alive for as long as we read its services. */
  private let client: Ref

  init?() {
    guard let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return nil }
    func sym<T>(_ name: String, _ type: T.Type) -> T? {
      guard let p = dlsym(iokit, name) else { return nil }
      return unsafeBitCast(p, to: type)
    }
    guard let create = sym("IOHIDEventSystemClientCreate", ClientCreate.self),
          let setMatching = sym("IOHIDEventSystemClientSetMatching", ClientSetMatching.self),
          let copyServices = sym("IOHIDEventSystemClientCopyServices", ClientCopyServices.self),
          let copyProperty = sym("IOHIDServiceClientCopyProperty", ServiceCopyProperty.self),
          let copyEvent = sym("IOHIDServiceClientCopyEvent", ServiceCopyEvent.self),
          let getFloat = sym("IOHIDEventGetFloatValue", EventGetFloat.self),
          let client = create(kCFAllocatorDefault)
    else { return nil }
    self.client = client
    // Apple vendor page 0xff00, usage 5: temperature sensors.
    let matching = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary
    _ = setMatching(client, matching)
    guard let array = copyServices(client)?.takeRetainedValue() else { return nil }
    let list: [Ref] = (0..<CFArrayGetCount(array)).compactMap { i in
      guard let p = CFArrayGetValueAtIndex(array, i) else { return nil }
      // The array goes away with this scope: keep our own reference to each service.
      return Unmanaged<CFTypeRef>.fromOpaque(p).retain().toOpaque()
    }
    guard !list.isEmpty else { return nil }
    self.copyProperty = copyProperty
    self.copyEvent = copyEvent
    self.getFloat = getFloat
    // Keep only the sensors on the CPU dies (M1: "PMU tdie*", M2 and later: "PMU tdie*" or
    // "SOC MTR Temp Sensor*"), not battery, NAND or ambient ones.
    let cpu = list.filter { s in
      let name = (copyProperty(s, "Product" as CFString)?.takeRetainedValue() as? String) ?? ""
      return name.contains("tdie") || name.hasPrefix("SOC MTR Temp")
    }
    guard !cpu.isEmpty else { return nil }
    services = cpu
  }

  func cpuCelsius() -> Double? {
    var values: [Double] = []
    for s in services {
      guard let ev = copyEvent(s, kIOHIDEventTypeTemperature, 0, 0) else { continue }
      let v = getFloat(ev, temperatureField)
      Unmanaged<CFTypeRef>.fromOpaque(ev).release()
      if v > 5 && v < 130 { values.append(v) }
    }
    guard !values.isEmpty else { return nil }
    return values.reduce(0, +) / Double(values.count)
  }
}

func thermalState() -> String {
  switch ProcessInfo.processInfo.thermalState {
  case .nominal: return "nominal"
  case .fair: return "fair"
  case .serious: return "serious"
  case .critical: return "critical"
  @unknown default: return "nominal"
  }
}

let interval = max(0.5, Double(CommandLine.arguments.dropFirst().first ?? "") ?? 2)
let smc = SMC()
let sensors = smc == nil ? Sensors() : nil

// Exit when the agent closes our stdin (or dies).
Thread.detachNewThread {
  while FileHandle.standardInput.availableData.count > 0 {}
  exit(0)
}

setvbuf(stdout, nil, _IOLBF, 0)
while true {
  var parts = ["\"state\":\"\(thermalState())\""]
  if let c = smc?.cpuCelsius() ?? sensors?.cpuCelsius() { parts.insert(String(format: "\"cpuC\":%.1f", c), at: 0) }
  print("{\(parts.joined(separator: ","))}")
  Thread.sleep(forTimeInterval: interval)
}
