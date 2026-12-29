// rift-control: computer controls macOS has no command for. No root needed.
//
//   rift-control lock           locks the screen now, whatever the password delay is set to
//   rift-control watch          prints the state of the controls as a JSON line, now and on every
//                               change, until its input closes:
//                               {"displayOff":false,"locked":false,"muted":true,"volume":25}
//   rift-control can-automate   exit 0 if System Events may be scripted or macOS would still ask,
//                               exit 1 if the user or the system refused (never shows the prompt)
//
// Lock uses SACLockScreenImmediate from the private login framework (what the Apple menu calls),
// looked up with dlsym so a macOS without it gives an error instead of a crash.
//
// Build: swiftc -O -target arm64-apple-macos13 rift-control.swift -o rift-control

import AudioToolbox
import CoreAudio
import CoreGraphics
import CoreServices
import Foundation

func fail(_ message: String) -> Never {
  FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
  exit(1)
}

func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ initial: T) -> T? {
  var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
  guard AudioObjectHasProperty(object, &address) else { return nil }
  var value = initial
  var size = UInt32(MemoryLayout<T>.size)
  let status = withUnsafeMutableBytes(of: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!) }
  return status == noErr ? value : nil
}

/// What can't be read is left out (an HDMI display often has no volume or mute of its own).
func state() -> String {
  var out: [String: Any] = [:]
  if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
    // Only there while the screen is locked.
    out["locked"] = (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
  }
  out["displayOff"] = CGDisplayIsAsleep(CGMainDisplayID()) != 0
  if let device = property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, AudioDeviceID(0)), device != 0 {
    if let muted = property(device, kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput, UInt32(0)) { out["muted"] = muted != 0 }
    if let volume = property(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput, Float32(0)) {
      out["volume"] = Int((min(max(volume, 0), 1) * 100).rounded())
    }
  }
  let data = (try? JSONSerialization.data(withJSONObject: out, options: .sortedKeys)) ?? Data("{}".utf8)
  return String(decoding: data, as: UTF8.self)
}

switch CommandLine.arguments.dropFirst().first {
case "lock":
  guard let lib = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
    let sym = dlsym(lib, "SACLockScreenImmediate")
  else { fail("This version of macOS doesn't let Rift lock the screen") }
  let lock = unsafeBitCast(sym, to: (@convention(c) () -> Int32).self)
  let code = lock()
  if code != 0 { fail("macOS refused to lock the screen (\(code))") }
case "watch":
  // Ends with the agent, even if the agent was killed.
  Thread.detachNewThread {
    while readLine() != nil {}
    exit(0)
  }
  var last = ""
  let check = {
    let now = state()
    if now == last { return }
    last = now
    FileHandle.standardOutput.write(Data((now + "\n").utf8))
  }
  check()
  // On a run loop, so the display and audio systems can deliver their changes to this process.
  Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in check() }
  RunLoop.main.run()
case "can-automate":
  let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.systemevents")
  let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
  // procNotFound: System Events isn't running yet, so macOS can't say. It starts on demand.
  exit(status == OSStatus(errAEEventNotPermitted) ? 1 : 0)
default:
  fail("usage: rift-control lock|watch|can-automate")
}
