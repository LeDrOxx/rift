# Computer controls Windows has no command for. Works in Windows PowerShell 5.1 and PowerShell 7.
#   rift-control.ps1 -Action display-off | sleep | volume [-Value 0-100] | volume-up | volume-down [-Value 0-100] | mute [-Set on|off|toggle]
#   rift-control.ps1 -Action watch -ParentId <pid>   prints the state of the controls as a JSON line,
#                                                   now and on every change, until that process ends
param(
  [Parameter(Mandatory = $true)][ValidateSet('display-off', 'sleep', 'mute', 'volume', 'volume-up', 'volume-down', 'watch')][string]$Action,
  [ValidateRange(0, 100)][int]$Value = 50,
  [ValidateSet('on', 'off', 'toggle')][string]$Set = 'toggle',
  [int]$ParentId = 0
)
$ErrorActionPreference = 'Stop'

if ($Action -eq 'sleep') {
  Add-Type -AssemblyName System.Windows.Forms
  # Returns once the PC wakes up again.
  if (-not [System.Windows.Forms.Application]::SetSuspendState('Suspend', $false, $false)) { throw 'Windows refused to sleep' }
  exit 0
}

if ($Action -eq 'display-off') {
  Add-Type -Namespace Rift -Name Display -MemberDefinition @'
[DllImport("user32.dll", SetLastError = true)]
public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
'@
  # HWND_BROADCAST, WM_SYSCOMMAND, SC_MONITORPOWER, 2 = off. Posted, so a hung window can't block it.
  if (-not [Rift.Display]::PostMessage([IntPtr]0xffff, 0x0112, [IntPtr]0xF170, [IntPtr]2)) { throw 'Windows refused to turn off the display' }
  exit 0
}

# Core Audio: the default playback device. Methods Rift doesn't call only hold their vtable slot.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Rift {
  [Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown), ComImport]
  interface IAudioEndpointVolume {
    int RegisterControlChangeNotify(IntPtr p);
    int UnregisterControlChangeNotify(IntPtr p);
    int GetChannelCount(out uint n);
    int SetMasterVolumeLevel(float db, IntPtr ctx);
    int SetMasterVolumeLevelScalar(float level, IntPtr ctx);
    int GetMasterVolumeLevel(out float db);
    int GetMasterVolumeLevelScalar(out float level);
    int SetChannelVolumeLevel(uint c, float db, IntPtr ctx);
    int SetChannelVolumeLevelScalar(uint c, float level, IntPtr ctx);
    int GetChannelVolumeLevel(uint c, out float db);
    int GetChannelVolumeLevelScalar(uint c, out float level);
    int SetMute([MarshalAs(UnmanagedType.Bool)] bool mute, IntPtr ctx);
    int GetMute([MarshalAs(UnmanagedType.Bool)] out bool mute);
  }
  [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown), ComImport]
  interface IMMDevice {
    int Activate(ref Guid iid, int clsCtx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o);
  }
  [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown), ComImport]
  interface IMMDeviceEnumerator {
    int EnumAudioEndpoints(int flow, int mask, out IntPtr devices);
    int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
  }
  [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumerator { }
  public static class Audio {
    static IAudioEndpointVolume Endpoint() {
      IMMDevice dev;
      Marshal.ThrowExceptionForHR(((IMMDeviceEnumerator)(object)new MMDeviceEnumerator()).GetDefaultAudioEndpoint(0, 1, out dev));
      Guid iid = typeof(IAudioEndpointVolume).GUID;
      object o;
      Marshal.ThrowExceptionForHR(dev.Activate(ref iid, 23, IntPtr.Zero, out o));
      return (IAudioEndpointVolume)o;
    }
    // Leaves mute as it is.
    public static void SetLevel(int percent) { Marshal.ThrowExceptionForHR(Endpoint().SetMasterVolumeLevelScalar(percent / 100f, IntPtr.Zero)); }
    public static void SetVolume(int percent) {
      SetLevel(percent);
      if (percent > 0) SetMuted(false);
    }
    public static bool Muted() {
      bool muted;
      Marshal.ThrowExceptionForHR(Endpoint().GetMute(out muted));
      return muted;
    }
    public static int Volume() {
      float level;
      Marshal.ThrowExceptionForHR(Endpoint().GetMasterVolumeLevelScalar(out level));
      return (int)Math.Round(level * 100);
    }
    // S_FALSE (already in that state) isn't an error.
    public static void SetMuted(bool muted) { Marshal.ThrowExceptionForHR(Endpoint().SetMute(muted, IntPtr.Zero)); }
  }
  // Whether the display is on, which Windows only tells through a callback (the first one right away).
  public static class DisplayState {
    delegate uint Callback(IntPtr context, uint type, IntPtr setting);
    [StructLayout(LayoutKind.Sequential)] struct Subscription { public IntPtr Callback; public IntPtr Context; }
    [DllImport("powrprof.dll")]
    static extern uint PowerSettingRegisterNotification(ref Guid setting, uint flags, ref Subscription recipient, out IntPtr handle);
    static Callback callback; // kept here so it isn't garbage collected while Windows holds it
    static volatile int state = -1;
    public static int State { get { return state; } } // -1 unknown, 0 off, 1 on, 2 dimmed
    static uint OnChange(IntPtr context, uint type, IntPtr setting) {
      // POWERBROADCAST_SETTING: a GUID (16 bytes), the data length (4), then the data.
      if (type == 0x8013 && setting != IntPtr.Zero) state = Marshal.ReadInt32(setting, 20);
      return 0;
    }
    public static void Follow() {
      callback = OnChange;
      Subscription s = new Subscription();
      s.Callback = Marshal.GetFunctionPointerForDelegate(callback);
      Guid console = new Guid("6FE69556-704A-47A0-8F24-C28D936FDA47"); // GUID_CONSOLE_DISPLAY_STATE
      IntPtr handle;
      PowerSettingRegisterNotification(ref console, 2, ref s, out handle); // 2: DEVICE_NOTIFY_CALLBACK
    }
  }
}
'@
if ($Action -eq 'volume') {
  [Rift.Audio]::SetVolume($Value)
  exit 0
}

if ($Action -eq 'volume-up' -or $Action -eq 'volume-down') {
  $now = [Rift.Audio]::Volume()
  if ($Action -eq 'volume-up') { [Rift.Audio]::SetVolume([Math]::Min(100, $now + $Value)) }
  else { [Rift.Audio]::SetLevel([Math]::Max(0, $now - $Value)) }
  # The agent reads this line (actions.ts).
  [Rift.Audio]::Volume()
  exit 0
}

if ($Action -eq 'mute') {
  $mute = if ($Set -eq 'toggle') { -not [Rift.Audio]::Muted() } else { $Set -eq 'on' }
  [Rift.Audio]::SetMuted($mute)
  # The agent reads this line (controls.ts).
  if ([Rift.Audio]::Muted()) { 'Muted' } else { 'Sound on' }
  exit 0
}

# watch. What can't be read is left out.
$session = (Get-Process -Id $PID).SessionId
try { [Rift.DisplayState]::Follow() } catch { }
$last = ''
while (Get-Process -Id $ParentId -ErrorAction SilentlyContinue) {
  $state = [ordered]@{}
  $display = [Rift.DisplayState]::State
  if ($display -ge 0) { $state.displayOff = ($display -eq 0) }
  # The sign-in screen runs in the user's session exactly while it is locked.
  $state.locked = @(Get-Process -Name LogonUI -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session }).Count -gt 0
  try {
    $state.muted = [Rift.Audio]::Muted()
    $state.volume = [Rift.Audio]::Volume()
  } catch { }
  $line = ConvertTo-Json -Compress $state
  if ($line -ne $last) {
    [Console]::Out.WriteLine($line)
    [Console]::Out.Flush()
    $last = $line
  }
  Start-Sleep -Milliseconds 1000
}
