# Mutes (or re-enables) the beeper of a Powercom (PCM) UPS over USB HID.
# No vendor software needed: talks to the HID Power Device directly.
#
#   Mute-UpsBeeper.ps1            mute the beeper if it is enabled (default)
#   Mute-UpsBeeper.ps1 -Enable    enable the beeper if it is muted
#   Mute-UpsBeeper.ps1 -Status    only print the current state
#   Mute-UpsBeeper.ps1 -Watch     run forever, re-mute within ~5 s (used by the scheduled task)
#
# How it works (found by experiment on a 0D9F:0004 unit, 2026-12-20):
#   Feature AudibleAlarmControl (usage page 0x84, usage 0x5A) READS 2 = enabled, 3 = muted.
#   WRITING to it (value 1 or 3) does not set a state, it TOGGLES it, and the new
#   state shows up in the read-back only a few seconds later. So this script never
#   writes blindly: it reads first, writes once only when the state is wrong, then
#   polls until the UPS reports the new state. That makes it safe to run repeatedly.
#
# Log: Mute-UpsBeeper.log next to the script (only changes and errors are logged).
[CmdletBinding(DefaultParameterSetName='Mute')]
param(
  [Parameter(ParameterSetName='Enable')][switch]$Enable,
  [Parameter(ParameterSetName='Status')][switch]$Status,
  [Parameter(ParameterSetName='Status')][switch]$Detailed,
  [Parameter(ParameterSetName='Watch')][switch]$Watch,
  [Parameter(ParameterSetName='Watch')][ValidateRange(2,3600)][int]$PollSeconds = 5,
  [ValidateRange(1,256)][int]$MaxLogMB = 5,
  [Parameter(ParameterSetName='Status')][ValidatePattern('^[a-fA-F0-9]{4}$')][string]$ProductId = '0004',
  [Parameter(ParameterSetName='List')][switch]$List
)

$ErrorActionPreference = 'Stop'
if ($PSCmdlet.ParameterSetName -eq 'List' -and !$List) { throw 'Use -List to enumerate UPS devices.' }
if ($PSCmdlet.ParameterSetName -eq 'Status' -and !$Status) { throw 'Status parameters require -Status.' }
if ($List) {
  Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -like 'HID\VID_0D9F&PID_*' } |
    ForEach-Object {
      if ($_.InstanceId -match 'PID_([0-9A-F]{4})') {
        [pscustomobject]@{ ProductId=$Matches[1]; Name=$_.FriendlyName; Status=$_.Status; Writable=($Matches[1] -eq '0004') }
      }
    }
  return
}
if ($PSBoundParameters.ContainsKey('PollSeconds') -and !$Watch) { throw 'Use -PollSeconds with -Watch.' }
$scriptPath = $MyInvocation.MyCommand.Path
$logFile = [System.IO.Path]::ChangeExtension($scriptPath, '.log')

function Log([string]$message) {
  $line = "{0} - {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $message
  Write-Output $line
  # Retry transient file locks.
  for ($try = 0; $try -lt 10; $try++) {
    try {
      if ((Test-Path -LiteralPath $logFile) -and (Get-Item -LiteralPath $logFile).Length -ge ($MaxLogMB * 1MB)) {
        Move-Item -LiteralPath $logFile -Destination "$logFile.1" -Force
      }
      Add-Content -LiteralPath $logFile -Value $line -ErrorAction Stop
      break
    } catch {
      if ($try -eq 9) { Write-Warning 'Unable to update beeper log.' }
      Start-Sleep -Milliseconds 500
    }
  }
}

$src = @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class PcmUpsBeeper {
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
  static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sa, uint disp, uint flags, IntPtr tmpl);
  [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_GetPreparsedData(SafeFileHandle h, out IntPtr pp);
  [DllImport("hid.dll")] static extern bool HidD_FreePreparsedData(IntPtr pp);
  [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_GetFeature(SafeFileHandle h, byte[] buf, int len);
  [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_SetFeature(SafeFileHandle h, byte[] buf, int len);
  [DllImport("hid.dll")] static extern int HidP_GetCaps(IntPtr pp, byte[] caps);
  [DllImport("hid.dll")] static extern int HidP_GetValueCaps(int type, byte[] caps, ref ushort len, IntPtr pp);
  [DllImport("hid.dll")] static extern int HidP_GetUsageValue(int type, ushort page, ushort link, ushort usage, out uint val, IntPtr pp, byte[] rep, uint len);
  [DllImport("hid.dll")] static extern int HidP_SetUsageValue(int type, ushort page, ushort link, ushort usage, uint val, IntPtr pp, byte[] rep, uint len);

  const int Feature = 2;
  const int HIDP_STATUS_SUCCESS = 0x00110000;
  const ushort PagePower = 0x84;
  const ushort UsageAudibleAlarmControl = 0x5A;

  // Reads AudibleAlarmControl; when write >= 0 also writes that value first-found report.
  // Returns the value read BEFORE any write. Throws on any failure.
  static uint Access(string path, int write) {
    SafeFileHandle h = CreateFile(path, 0xC0000000u, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
    if (h.IsInvalid) throw new Exception("cannot open HID device, Win32 error " + Marshal.GetLastWin32Error());
    using (h) {
      IntPtr pp;
      if (!HidD_GetPreparsedData(h, out pp)) throw new Exception("HidD_GetPreparsedData failed, Win32 error " + Marshal.GetLastWin32Error());
      try {
        byte[] caps = new byte[64];
        if (HidP_GetCaps(pp, caps) != HIDP_STATUS_SUCCESS) throw new Exception("HidP_GetCaps failed");
        int featLen = BitConverter.ToUInt16(caps, 8);
        ushort n = BitConverter.ToUInt16(caps, 60);
        if (n == 0 || featLen == 0) throw new Exception("device has no HID feature values");
        byte[] vc = new byte[72 * n];
        int st = HidP_GetValueCaps(Feature, vc, ref n, pp);
        if (st != HIDP_STATUS_SUCCESS) throw new Exception("HidP_GetValueCaps status 0x" + st.ToString("X8"));

        for (int i = 0; i < n; i++) {
          int o = i * 72;
          ushort page = BitConverter.ToUInt16(vc, o);
          bool isRange = vc[o + 12] != 0;
          ushort umin = BitConverter.ToUInt16(vc, o + 56);
          ushort umax = isRange ? BitConverter.ToUInt16(vc, o + 58) : umin;
          if (page != PagePower || UsageAudibleAlarmControl < umin || UsageAudibleAlarmControl > umax) continue;

          byte rid = vc[o + 2];
          ushort link = BitConverter.ToUInt16(vc, o + 6);
          byte[] buf = new byte[featLen];
          buf[0] = rid;
          if (!HidD_GetFeature(h, buf, featLen)) throw new Exception("HidD_GetFeature failed, Win32 error " + Marshal.GetLastWin32Error());
          uint current;
          st = HidP_GetUsageValue(Feature, PagePower, link, UsageAudibleAlarmControl, out current, pp, buf, (uint)featLen);
          if (st != HIDP_STATUS_SUCCESS) throw new Exception("HidP_GetUsageValue status 0x" + st.ToString("X8"));
          if (write >= 0) {
            st = HidP_SetUsageValue(Feature, PagePower, link, UsageAudibleAlarmControl, (uint)write, pp, buf, (uint)featLen);
            if (st != HIDP_STATUS_SUCCESS) throw new Exception("HidP_SetUsageValue status 0x" + st.ToString("X8"));
            if (!HidD_SetFeature(h, buf, featLen)) throw new Exception("HidD_SetFeature failed, Win32 error " + Marshal.GetLastWin32Error());
          }
          return current;
        }
        throw new Exception("AudibleAlarmControl feature not found on this device");
      } finally { HidD_FreePreparsedData(pp); }
    }
  }

  // Raw 8-byte feature report (used to read the UPS status text, reports 0xA0..0xA6).
  public static byte[] Raw(string path, byte rid) {
    using (SafeFileHandle h = CreateFile(path, 0xC0000000u, 3, IntPtr.Zero, 3, 0, IntPtr.Zero)) {
      if (h.IsInvalid) throw new Exception("cannot open HID device, Win32 error " + Marshal.GetLastWin32Error());
      byte[] b = new byte[8]; b[0] = rid;
      if (!HidD_GetFeature(h, b, 8)) throw new Exception("HidD_GetFeature " + rid + " failed, Win32 error " + Marshal.GetLastWin32Error());
      return b;
    }
  }

  public static uint Read(string path) { return Access(path, -1); }
  public static void Toggle(string path) { Access(path, 1); }
}
'@
if (-not ('PcmUpsBeeper' -as [type])) { Add-Type -TypeDefinition $src }

function Get-StateName([uint32]$v) {
  switch ($v) { 2 { 'enabled' } 3 { 'muted' } default { "unknown($v)" } }
}

function Find-UpsPath {
  param([ValidatePattern('^[0-9a-fA-F]{4}$')][string]$PidHex = '0004')
  # The device may not be enumerated yet right after logon/boot: retry for ~30 s.
  for ($i = 0; $i -lt 10; $i++) {
    $dev = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
      Where-Object { $_.InstanceId -like "HID\VID_0D9F&PID_$PidHex\*" -or $_.InstanceId -like "HID\VID_0D9F&PID_$PidHex&*" })
    if ($dev.Count -gt 1) { throw 'Multiple matching HID interfaces found. Refusing to choose one.' }
    if ($dev.Count -eq 1) {
      return '\\?\' + ($dev[0].InstanceId -replace '\\', '#') + '#{4d1e55b2-f16f-11cf-88cb-001111000030}'
    }
    Start-Sleep -Seconds 3
  }
  return $null
}

# UPS status flags from its status text, e.g. "00001001":
# 1st char = on battery (utility fail), last char = beeper active.
# Reports 0xA0..0xA6 hold the last serial reply: a byte count, then the text. The buffer also carries
# replies without flags and leftovers of earlier ones, so flags are used only from a complete status
# reply that reads the same twice. Returns '?' if none arrives in time. A timeout of 0 tries once.
function Get-UpsFlags([string]$path, [int]$TimeoutMs = 0) {
  $timer = [Diagnostics.Stopwatch]::StartNew()
  do {
    try {
      $first, $again = foreach ($pass in 1, 2) {
        -join $(foreach ($r in 0xA0..0xA6) { [char[]][PcmUpsBeeper]::Raw($path, [byte]$r)[1..7] })
      }
      $n = [int]$first[0]
      # Equals compares ordinally. -ceq would ignore zero bytes.
      if ($n -le 48 -and $first.Equals($again) -and $first.Substring(1, $n) -cmatch
          '^\(\d{3}\.\d \d{3}\.\d \d{3}\.\d \d{3} \d{2}\.\d (?:\d\.\d\d|\d\d\.\d|\d{4}) \d{2}\.\d ([01]{8})\r$') { return $Matches[1] }
    } catch { }
    if ($TimeoutMs) { Start-Sleep -Milliseconds 100 }
  } while ($timer.ElapsedMilliseconds -lt $TimeoutMs)
  return '?'
}

function Get-PowerSource([string]$Flags) {
  if ($Flags -cmatch '^1[01]{7}$') { return 'battery' }
  if ($Flags -cmatch '^0[01]{7}$') { return 'mains' }
  return 'unknown'
}

# Only one writer may toggle the device in this session.
$lock = New-Object Threading.Mutex($false, 'PowercomUpsBeeper-0D9F-0004')
$held = $false
try {
  if (-not $Status) {
    try { $held = $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $held = $true }
    if (-not $held) { throw 'Another writer is active. Stop the watcher first.' }
  }
if ($Watch) {
  # Runs forever: the UPS on its own re-enables the beeper every 0.5..3 h, so poll at the
  # configured interval, re-mute it at once and log every state change (to find out what resets it).
  Log 'watch started'
  $path = $null; $prevCur = $null; $prevFlags = ''; $missed = 0; $lastErr = ''; $hold = Get-Date
  while ($true) {
    try {
      if (-not $path) { $path = Find-UpsPath; if (-not $path) { throw 'Powercom UPS (USB 0D9F:0004) not found' } }
      $cur = [PcmUpsBeeper]::Read($path)
      $flags = Get-UpsFlags $path
      # A poll can fall between two status replies. Log missing flags only with a beeper change
      # or after 12 polls in a row.
      if ($flags -eq '?') { $missed++ } else { $missed = 0 }
      if ($cur -ne $prevCur -or ($flags -ne $prevFlags -and ($flags -ne '?' -or $missed -ge 12))) {
        $src = Get-PowerSource $flags
        Log ("state: beeper=" + (Get-StateName $cur) + " flags=$flags power=$src")
        $prevCur = $cur; $prevFlags = $flags
      }
      if ($cur -eq 2 -and (Get-Date) -ge $hold) {
        [PcmUpsBeeper]::Toggle($path)
        Log '  beeper was enabled -> mute sent'
        $hold = (Get-Date).AddSeconds(20)   # the UPS reports the new state with a delay
      }
      $lastErr = ''
    } catch {
      $msg = $_.Exception.Message
      if ($msg -ne $lastErr) { Log ("ERROR: " + $msg); $lastErr = $msg }
      $path = $null
      Start-Sleep -Seconds 25
    }
    Start-Sleep -Seconds $PollSeconds
  }
}

try {
  $path = Find-UpsPath -PidHex $ProductId
  if (-not $path) { Log "ERROR: Powercom UPS (USB 0D9F:$ProductId) not found"; exit 2 }

  $current = [PcmUpsBeeper]::Read($path)
  if ($Status) {
    if ($Detailed) {
      $flags = if ($ProductId -eq '0004') { Get-UpsFlags $path 4000 } else { '?' }
      [pscustomobject]@{
        Device = 'Powercom USB HID'
        UsbId = "0D9F:$ProductId"
        Beeper = if ($ProductId -eq '0004') { Get-StateName $current } else { "raw($current)" }
        Power = Get-PowerSource $flags
        Flags = $flags
      }
    } else {
      if ($ProductId -ne '0004') { Write-Output "AudibleAlarmControl raw value: $current"; exit 0 }
      Write-Output ("UPS beeper: " + (Get-StateName $current))
    }
    exit 0
  }

  $wanted = if ($Enable) { 2 } else { 3 }
  if ($current -eq $wanted) { Write-Output ("UPS beeper already " + (Get-StateName $current)); exit 0 }
  if ($current -ne 2 -and $current -ne 3) { Log "ERROR: unexpected beeper state $current, not touching it"; exit 3 }

  # One toggle, then wait for the UPS to report the new state (it lags a few seconds).
  # Never send a second toggle before the first one is confirmed or timed out.
  for ($attempt = 1; $attempt -le 2; $attempt++) {
    $confirmed = [PcmUpsBeeper]::Read($path)
    if ($confirmed -eq $wanted) { exit 0 }
    if ($confirmed -notin 2,3) { throw 'Unexpected state before toggle' }
    [PcmUpsBeeper]::Toggle($path)
    for ($i = 0; $i -lt 20; $i++) {
      Start-Sleep -Seconds 1
      $now = [PcmUpsBeeper]::Read($path)
      if ($now -eq $wanted) {
        Log ("UPS beeper: " + (Get-StateName $current) + " -> " + (Get-StateName $now))
        exit 0
      }
    }
  }
  Log ("ERROR: beeper still " + (Get-StateName ([PcmUpsBeeper]::Read($path))) + " after 2 attempts")
  exit 4
} catch {
  Log ("ERROR: " + $_.Exception.Message)
  exit 1
}
} finally {
  if ($held) { $lock.ReleaseMutex() }
  $lock.Dispose()
}
