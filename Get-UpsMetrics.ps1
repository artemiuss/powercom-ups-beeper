# Reads Powercom UPS telemetry over USB HID. This script never writes to the UPS:
# it opens the device read-only and its embedded C# declares only Get functions.
#
#   Get-UpsMetrics.ps1                    battery, input, output and status values
#   Get-UpsMetrics.ps1 -Diagnostics       raw HID dump for local troubleshooting
#   Get-UpsMetrics.ps1 -Sample            decode the included example without USB access
#   Get-UpsMetrics.ps1 -Sample -Preview   show the sample as Home Assistant states offline
#   Get-UpsMetrics.ps1 -HomeAssistant     push the values to Home Assistant once
#   Get-UpsMetrics.ps1 -HomeAssistant -IntervalSeconds 30    keep pushing (scheduled task)
#   Get-UpsMetrics.ps1 -SaveToken         store a Home Assistant token for this Windows user
#
# Home Assistant settings live in Get-UpsMetrics.local.json beside this script, for example
#   { "url": "https://ha.example.org", "entityPrefix": "powercom_ups" }
# The token is encrypted with Windows DPAPI under %LOCALAPPDATA%\PowercomUpsBeeper.
# Loop mode logs changes and errors to Get-UpsMetrics.log beside the script.
[CmdletBinding(DefaultParameterSetName='Metrics')]
param(
  [Parameter(ParameterSetName='Sample')][switch]$Sample,
  [Parameter(ParameterSetName='Sample')][switch]$Preview,
  [Parameter(ParameterSetName='Metrics')]
  [Parameter(ParameterSetName='Diagnostics')]
  [Parameter(ParameterSetName='HomeAssistant')]
  [ValidatePattern('^[a-fA-F0-9]{4}$')][string]$ProductId = '0004',
  [Parameter(ParameterSetName='Diagnostics')][switch]$Diagnostics,
  [Parameter(ParameterSetName='HomeAssistant')][switch]$HomeAssistant,
  [Parameter(ParameterSetName='HomeAssistant')][string]$Url,
  [Parameter(ParameterSetName='HomeAssistant')][string]$EntityPrefix,
  [Parameter(ParameterSetName='HomeAssistant')][ValidateRange(10,3600)][int]$IntervalSeconds,
  [Parameter(ParameterSetName='HomeAssistant')][switch]$RemoveStates,
  [Parameter(ParameterSetName='HomeAssistant')][ValidateRange(1,256)][int]$MaxLogMB = 5,
  [Parameter(ParameterSetName='HomeAssistant')]
  [Parameter(ParameterSetName='SaveToken')][string]$TokenPath,
  [Parameter(ParameterSetName='SaveToken')][switch]$SaveToken
)

$ErrorActionPreference = 'Stop'
switch ($PSCmdlet.ParameterSetName) {
  'Sample' { if (-not $Sample) { throw 'Use -Preview with -Sample.' } }
  'Diagnostics' { if (-not $Diagnostics) { throw 'Use -Diagnostics.' } }
  'HomeAssistant' { if (-not $HomeAssistant) { throw 'Home Assistant parameters require -HomeAssistant.' } }
  'SaveToken' { if (-not $SaveToken) { throw 'Use -TokenPath with -SaveToken or -HomeAssistant.' } }
}
if ($RemoveStates -and $IntervalSeconds) { throw 'Use -RemoveStates without -IntervalSeconds.' }
if (($HomeAssistant -or $SaveToken) -and [Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
  throw 'Home Assistant token storage requires Windows DPAPI.'
}
if (($HomeAssistant -or $SaveToken) -and -not $TokenPath) { $TokenPath = Join-Path $env:LOCALAPPDATA 'PowercomUpsBeeper\homeassistant.token' }
$scriptPath = $MyInvocation.MyCommand.Path
$logFile = [IO.Path]::ChangeExtension($scriptPath, '.log')
$configFile = [IO.Path]::ChangeExtension($scriptPath, '.local.json')

$src = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public sealed class PcmUpsField {
  public string Type;
  public int ReportId;
  public int UsagePage;
  public int Usage;
  public int Link;
  public long[] Collection;
  public int BitSize;
  public int ReportCount;
  public int LogicalMin;
  public int LogicalMax;
  public long Units;
  public long UnitExponent;
  public bool IsButton;
  public bool IsConstant;
  public long? Value;
  public string Bytes;
  public string Error;
}

public sealed class PcmUpsSnapshot {
  public int VendorId;
  public int ProductId;
  public int Version;
  public int UsagePage;
  public int Usage;
  public int InputLength;
  public int OutputLength;
  public int FeatureLength;
  public string Manufacturer;
  public string Product;
  public List<long[]> Collections = new List<long[]>();
  public List<PcmUpsField> Fields = new List<PcmUpsField>();
  public SortedDictionary<int, string> FeatureReports = new SortedDictionary<int, string>();
  public SortedDictionary<int, string> InputReports = new SortedDictionary<int, string>();
}

// Read-only HID access. The handle is opened with GENERIC_READ and no set or write function is declared.
public static class PcmUpsTelemetry {
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
  static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sa, uint disp, uint flags, IntPtr tmpl);
  [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_GetAttributes(SafeFileHandle h, byte[] attributes);
  [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_GetManufacturerString(SafeFileHandle h, byte[] buf, int len);
  [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_GetProductString(SafeFileHandle h, byte[] buf, int len);
  [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_GetPreparsedData(SafeFileHandle h, out IntPtr pp);
  [DllImport("hid.dll")] static extern bool HidD_FreePreparsedData(IntPtr pp);
  [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_GetFeature(SafeFileHandle h, byte[] buf, int len);
  [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_GetInputReport(SafeFileHandle h, byte[] buf, int len);
  [DllImport("hid.dll")] static extern int HidP_GetCaps(IntPtr pp, byte[] caps);
  [DllImport("hid.dll")] static extern int HidP_GetValueCaps(int type, byte[] caps, ref ushort len, IntPtr pp);
  [DllImport("hid.dll")] static extern int HidP_GetButtonCaps(int type, byte[] caps, ref ushort len, IntPtr pp);
  [DllImport("hid.dll")] static extern int HidP_GetLinkCollectionNodes(byte[] nodes, ref uint len, IntPtr pp);
  [DllImport("hid.dll")] static extern int HidP_GetUsageValue(int type, ushort page, ushort link, ushort usage, out uint val, IntPtr pp, byte[] rep, uint len);
  [DllImport("hid.dll")] static extern int HidP_GetUsageValueArray(int type, ushort page, ushort link, ushort usage, byte[] val, ushort valLen, IntPtr pp, byte[] rep, uint len);
  [DllImport("hid.dll")] static extern int HidP_GetUsages(int type, ushort page, ushort link, ushort[] list, ref uint len, IntPtr pp, byte[] rep, uint repLen);

  const uint GenericRead = 0x80000000;
  const int InputType = 0;
  const int FeatureType = 2;
  const int Ok = 0x00110000;

  public static SafeFileHandle Open(string path) {
    SafeFileHandle h = CreateFile(path, GenericRead, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
    if (h.IsInvalid) throw new Exception("cannot open HID device read-only, Win32 error " + Marshal.GetLastWin32Error());
    return h;
  }

  // Payloads (report ID stripped) of `count` consecutive feature reports, then the first report again.
  public static byte[] ReadBlock(SafeFileHandle h, byte first, int count, int size) {
    byte[] result = new byte[(count + 1) * (size - 1)];
    for (int i = 0; i <= count; i++) {
      byte[] b = new byte[size];
      b[0] = (byte)(i < count ? first + i : first);
      if (!HidD_GetFeature(h, b, size)) throw new Exception("HidD_GetFeature 0x" + b[0].ToString("X2") + " failed, Win32 error " + Marshal.GetLastWin32Error());
      Array.Copy(b, 1, result, i * (size - 1), size - 1);
    }
    return result;
  }

  public static PcmUpsSnapshot Read(string path, bool includeInput) {
    PcmUpsSnapshot s = new PcmUpsSnapshot();
    using (SafeFileHandle h = Open(path)) {
      byte[] attr = new byte[12];
      BitConverter.GetBytes(12).CopyTo(attr, 0);
      if (HidD_GetAttributes(h, attr)) {
        s.VendorId = BitConverter.ToUInt16(attr, 4);
        s.ProductId = BitConverter.ToUInt16(attr, 6);
        s.Version = BitConverter.ToUInt16(attr, 8);
      }
      byte[] text = new byte[512];
      if (HidD_GetManufacturerString(h, text, text.Length)) s.Manufacturer = Unicode(text);
      text = new byte[512];
      if (HidD_GetProductString(h, text, text.Length)) s.Product = Unicode(text);
      IntPtr pp;
      if (!HidD_GetPreparsedData(h, out pp)) throw new Exception("HidD_GetPreparsedData failed, Win32 error " + Marshal.GetLastWin32Error());
      try {
        byte[] caps = new byte[64];
        if (HidP_GetCaps(pp, caps) != Ok) throw new Exception("HidP_GetCaps failed");
        s.Usage = BitConverter.ToUInt16(caps, 0);
        s.UsagePage = BitConverter.ToUInt16(caps, 2);
        s.InputLength = BitConverter.ToUInt16(caps, 4);
        s.OutputLength = BitConverter.ToUInt16(caps, 6);
        s.FeatureLength = BitConverter.ToUInt16(caps, 8);
        long[][] paths = Collections(pp, BitConverter.ToUInt16(caps, 44));
        s.Collections.AddRange(paths);
        AddFields(s, pp, FeatureType, BitConverter.ToUInt16(caps, 58), BitConverter.ToUInt16(caps, 60), paths);
        if (includeInput) AddFields(s, pp, InputType, BitConverter.ToUInt16(caps, 46), BitConverter.ToUInt16(caps, 48), paths);
        ReadReports(s, h, pp, FeatureType, s.FeatureLength, s.FeatureReports);
        if (includeInput) ReadReports(s, h, pp, InputType, s.InputLength, s.InputReports);
      } finally { HidD_FreePreparsedData(pp); }
    }
    return s;
  }

  static string Unicode(byte[] b) {
    string s = System.Text.Encoding.Unicode.GetString(b);
    int end = s.IndexOf('\0');
    return end >= 0 ? s.Substring(0, end) : s;
  }

  static string TypeName(int type) { return type == FeatureType ? "Feature" : "Input"; }

  // Usage path (page << 16 | usage) from the top-level collection down to each link collection.
  static long[][] Collections(IntPtr pp, int count) {
    if (count == 0) return new long[0][];
    int size = 16 + IntPtr.Size;
    if (size % IntPtr.Size != 0) size += IntPtr.Size - size % IntPtr.Size;
    uint n = (uint)count;
    byte[] nodes = new byte[size * count];
    if (HidP_GetLinkCollectionNodes(nodes, ref n, pp) != Ok) throw new Exception("HidP_GetLinkCollectionNodes failed");
    long[][] paths = new long[n][];
    for (int i = 0; i < n; i++) {
      List<long> chain = new List<long>();
      int j = i;
      for (int guard = 0; guard < 64; guard++) {
        int o = j * size;
        chain.Insert(0, ((long)BitConverter.ToUInt16(nodes, o + 2) << 16) | BitConverter.ToUInt16(nodes, o));
        if (j == 0) break;
        j = BitConverter.ToUInt16(nodes, o + 4);
      }
      paths[i] = chain.ToArray();
    }
    return paths;
  }

  static void AddFields(PcmUpsSnapshot s, IntPtr pp, int type, int buttonCaps, int valueCaps, long[][] paths) {
    if (valueCaps > 0) {
      ushort n = (ushort)valueCaps;
      byte[] vc = new byte[72 * n];
      if (HidP_GetValueCaps(type, vc, ref n, pp) != Ok) throw new Exception("HidP_GetValueCaps failed");
      for (int i = 0; i < n; i++) {
        int o = i * 72;
        if (vc[o + 3] != 0) continue;
        bool range = vc[o + 12] != 0;
        int first = BitConverter.ToUInt16(vc, o + 56);
        int last = range ? BitConverter.ToUInt16(vc, o + 58) : first;
        for (int u = first; u <= last; u++) {
          PcmUpsField f = NewField(type, vc, o, u, paths);
          f.BitSize = BitConverter.ToUInt16(vc, o + 18);
          f.ReportCount = range ? 1 : BitConverter.ToUInt16(vc, o + 20);
          f.UnitExponent = BitConverter.ToUInt32(vc, o + 32);
          f.Units = BitConverter.ToUInt32(vc, o + 36);
          f.LogicalMin = BitConverter.ToInt32(vc, o + 40);
          f.LogicalMax = BitConverter.ToInt32(vc, o + 44);
          s.Fields.Add(f);
        }
      }
    }
    if (buttonCaps > 0) {
      ushort n = (ushort)buttonCaps;
      byte[] bc = new byte[72 * n];
      if (HidP_GetButtonCaps(type, bc, ref n, pp) != Ok) throw new Exception("HidP_GetButtonCaps failed");
      for (int i = 0; i < n; i++) {
        int o = i * 72;
        if (bc[o + 3] != 0) continue;
        bool range = bc[o + 12] != 0;
        int first = BitConverter.ToUInt16(bc, o + 56);
        int last = range ? BitConverter.ToUInt16(bc, o + 58) : first;
        for (int u = first; u <= last; u++) {
          PcmUpsField f = NewField(type, bc, o, u, paths);
          f.IsButton = true;
          f.BitSize = 1;
          f.ReportCount = 1;
          f.LogicalMax = 1;
          s.Fields.Add(f);
        }
      }
    }
  }

  static PcmUpsField NewField(int type, byte[] caps, int o, int usage, long[][] paths) {
    PcmUpsField f = new PcmUpsField();
    f.Type = TypeName(type);
    f.ReportId = caps[o + 2];
    f.UsagePage = BitConverter.ToUInt16(caps, o);
    f.Usage = usage;
    f.Link = BitConverter.ToUInt16(caps, o + 6);
    f.Collection = f.Link < paths.Length ? paths[f.Link] : new long[0];
    f.IsConstant = (BitConverter.ToUInt16(caps, o + 4) & 1) != 0;
    return f;
  }

  static void ReadReports(PcmUpsSnapshot s, SafeFileHandle h, IntPtr pp, int type, int length, SortedDictionary<int, string> raw) {
    if (length == 0) return;
    string name = TypeName(type);
    SortedSet<int> ids = new SortedSet<int>();
    foreach (PcmUpsField f in s.Fields) if (f.Type == name) ids.Add(f.ReportId);
    foreach (int id in ids) {
      byte[] buf = new byte[length];
      buf[0] = (byte)id;
      bool ok = type == FeatureType ? HidD_GetFeature(h, buf, length) : HidD_GetInputReport(h, buf, length);
      string error = ok ? null : "Win32 error " + Marshal.GetLastWin32Error();
      if (ok) raw[id] = BitConverter.ToString(buf).Replace('-', ' ');
      foreach (PcmUpsField f in s.Fields) {
        if (f.Type != name || f.ReportId != id) continue;
        if (ok) Decode(f, type, pp, buf); else f.Error = error;
      }
    }
  }

  static void Decode(PcmUpsField f, int type, IntPtr pp, byte[] buf) {
    int st;
    if (f.IsButton) {
      ushort[] list = new ushort[256];
      uint n = (uint)list.Length;
      st = HidP_GetUsages(type, (ushort)f.UsagePage, (ushort)f.Link, list, ref n, pp, buf, (uint)buf.Length);
      if (st != Ok) { f.Error = "HidP_GetUsages status 0x" + st.ToString("X8"); return; }
      long on = 0;
      for (int i = 0; i < n; i++) if (list[i] == f.Usage) on = 1;
      f.Value = on;
      return;
    }
    if (f.ReportCount > 1) {
      byte[] arr = new byte[(f.BitSize * f.ReportCount + 7) / 8];
      st = HidP_GetUsageValueArray(type, (ushort)f.UsagePage, (ushort)f.Link, (ushort)f.Usage, arr, (ushort)arr.Length, pp, buf, (uint)buf.Length);
      if (st != Ok) { f.Error = "HidP_GetUsageValueArray status 0x" + st.ToString("X8"); return; }
      f.Bytes = BitConverter.ToString(arr).Replace('-', ' ');
      return;
    }
    uint value;
    st = HidP_GetUsageValue(type, (ushort)f.UsagePage, (ushort)f.Link, (ushort)f.Usage, out value, pp, buf, (uint)buf.Length);
    if (st != Ok) { f.Error = "HidP_GetUsageValue status 0x" + st.ToString("X8"); return; }
    long v = value;
    if (f.LogicalMin < 0 && f.BitSize > 0 && f.BitSize <= 32 && (value & (1u << (f.BitSize - 1))) != 0) v -= 1L << f.BitSize;
    f.Value = v;
  }
}
'@

# HID usage names from the USB HID Power Device Class tables (pages 0x84 and 0x85), as named by NUT's libhid.c.
function Get-HidUsageName([int]$Page, [int]$Usage) {
  if (-not $script:HidUsageNames) {
    $table = @'
84:01 iName;84:02 PresentStatus;84:03 ChangedStatus;84:04 UPS;84:05 PowerSupply;84:10 BatterySystem;84:11 BatterySystemID;
84:12 Battery;84:13 BatteryID;84:14 Charger;84:15 ChargerID;84:16 PowerConverter;84:17 PowerConverterID;84:18 OutletSystem;
84:19 OutletSystemID;84:1a Input;84:1b InputID;84:1c Output;84:1d OutputID;84:1e Flow;84:1f FlowID;84:20 Outlet;84:21 OutletID;
84:22 Gang;84:23 GangID;84:24 PowerSummary;84:25 PowerSummaryID;84:30 Voltage;84:31 Current;84:32 Frequency;84:33 ApparentPower;
84:34 ActivePower;84:35 PercentLoad;84:36 Temperature;84:37 Humidity;84:38 BadCount;84:40 ConfigVoltage;84:41 ConfigCurrent;
84:42 ConfigFrequency;84:43 ConfigApparentPower;84:44 ConfigActivePower;84:45 ConfigPercentLoad;84:46 ConfigTemperature;
84:47 ConfigHumidity;84:50 SwitchOnControl;84:51 SwitchOffControl;84:52 ToggleControl;84:53 LowVoltageTransfer;
84:54 HighVoltageTransfer;84:55 DelayBeforeReboot;84:56 DelayBeforeStartup;84:57 DelayBeforeShutdown;84:58 Test;84:59 ModuleReset;
84:5a AudibleAlarmControl;84:60 Present;84:61 Good;84:62 InternalFailure;84:63 VoltageOutOfRange;84:64 FrequencyOutOfRange;
84:65 Overload;84:66 OverCharged;84:67 OverTemperature;84:68 ShutdownRequested;84:69 ShutdownImminent;84:6b SwitchOn/Off;
84:6c Switchable;84:6d Used;84:6e Boost;84:6f Buck;84:70 Initialized;84:71 Tested;84:72 AwaitingPower;84:73 CommunicationLost;
84:fd iManufacturer;84:fe iProduct;84:ff iSerialNumber;85:29 RemainingCapacityLimit;85:2a RemainingTimeLimit;85:2b AtRate;
85:2c CapacityMode;85:42 BelowRemainingCapacityLimit;85:43 RemainingTimeLimitExpired;85:44 Charging;85:45 Discharging;
85:46 FullyCharged;85:47 FullyDischarged;85:4b NeedReplacement;85:64 RelativeStateOfCharge;85:65 AbsoluteStateOfCharge;
85:66 RemainingCapacity;85:67 FullChargeCapacity;85:68 RunTimeToEmpty;85:69 AverageTimeToEmpty;85:6a AverageTimeToFull;
85:6b CycleCount;85:83 DesignCapacity;85:85 ManufacturerDate;85:86 SerialNumber;85:87 iManufacturerName;85:88 iDevicename;
85:89 iDeviceChemistry;85:8b Rechargeable;85:8c WarningCapacityLimit;85:8d CapacityGranularity1;85:8e CapacityGranularity2;
85:8f iOEMInformation;85:d0 ACPresent;85:d1 BatteryPresent;85:d2 PowerFail;85:d3 AlarmInhibited;85:db VoltageNotRegulated
'@
    $script:HidUsageNames = @{}
    foreach ($entry in ($table -split '[;\r\n]+')) {
      if ($entry -match '^\s*([0-9a-f]{2}):([0-9a-f]{2}) (\S+)\s*$') { $script:HidUsageNames['{0}:{1}' -f $Matches[1], $Matches[2]] = $Matches[3] }
    }
  }
  $name = $script:HidUsageNames['{0:x2}:{1:x2}' -f $Page, $Usage]
  if ($name) { return $name }
  return '{0:x4}{1:x4}' -f $Page, $Usage
}

# NUT-style usage path, for example UPS.PowerSummary.RemainingCapacity.
function Get-HidFieldPath($Field) {
  $parts = @(foreach ($c in $Field.Collection) { Get-HidUsageName (([long]$c -shr 16) -band 0xFFFF) ([long]$c -band 0xFFFF) })
  ($parts + (Get-HidUsageName $Field.UsagePage $Field.Usage)) -join '.'
}

# A value counts as valid inside its declared logical range and without declared units.
function ConvertTo-HidFieldInfo($Field) {
  $valid = $null -ne $Field.Value -and ($Field.IsButton -or ($Field.Value -ge $Field.LogicalMin -and $Field.Value -le $Field.LogicalMax -and $Field.Units -eq 0 -and $Field.UnitExponent -eq 0))
  [pscustomobject][ordered]@{
    Type = $Field.Type
    ReportId = $Field.ReportId
    Path = Get-HidFieldPath $Field
    Value = $Field.Value
    Bytes = $Field.Bytes
    Valid = $valid
    LogicalMin = $Field.LogicalMin
    LogicalMax = $Field.LogicalMax
    BitSize = $Field.BitSize
    ReportCount = $Field.ReportCount
    Units = $Field.Units
    UnitExponent = $Field.UnitExponent
    IsButton = $Field.IsButton
    IsConstant = $Field.IsConstant
    Error = $Field.Error
  }
}

# The 0D9F:0004 controller copies each serial reply of the UPS into feature reports 0xA0..0xA6:
# byte 0 counts the bytes received so far and the reply follows. $Block holds the seven payloads
# plus a second read of 0xA0. Returns the reply only when it is complete and the buffer did not
# change while it was read. With $Again, a second read of the whole block must match byte for byte,
# because two complete replies of the same length can start with the same seven bytes.
function Get-UpsTextFrame([byte[]]$Block, [byte[]]$Again) {
  if ($null -eq $Block -or $Block.Count -ne 56) { return $null }
  if ($PSBoundParameters.ContainsKey('Again')) {
    if ($null -eq $Again -or $Again.Count -ne 56) { return $null }
    for ($i = 0; $i -lt 56; $i++) { if ($Block[$i] -ne $Again[$i]) { return $null } }
  }
  for ($i = 0; $i -lt 7; $i++) { if ($Block[$i] -ne $Block[49 + $i]) { return $null } }
  $n = [int]$Block[0]
  if ($n -lt 2 -or $n -gt 48) { return $null }
  $frame = -join ($Block[1..$n] | ForEach-Object { [char]$_ })
  if ($frame -cmatch '^(\(\d{3}\.\d \d{3}\.\d \d{3}\.\d \d{3} \d{2}\.\d (\d\.\d\d|\d\d\.\d|\d{4}) \d{2}\.\d [01]{8}|#\d{3}\.\d \d{3} \d{2}\.\d\d \d{2}\.\d)\r$') { return $frame }
  return $null
}

# Megatec replies: "(" Q1 status, Powercom's DQ1 status (battery level instead of battery volts)
# and "#" F rating.
function ConvertFrom-UpsTextFrame([string]$Frame) {
  $inv = [Globalization.CultureInfo]::InvariantCulture
  $num = { param($s) [double]::Parse($s, $inv) }
  $head = '^\((\d{3}\.\d) (\d{3}\.\d) (\d{3}\.\d) (\d{3}) (\d{2}\.\d) '
  if ($Frame -cmatch ($head + '(\d\.\d\d|\d\d\.\d) (\d{2}\.\d) ([01]{8})\r$')) {
    return [pscustomobject][ordered]@{
      Kind = 'status'; InputVoltage = & $num $Matches[1]; InputFaultVoltage = & $num $Matches[2]; OutputVoltage = & $num $Matches[3]
      Load = [int]$Matches[4]; InputFrequency = & $num $Matches[5]; BatteryVoltage = & $num $Matches[6]
      Temperature = & $num $Matches[7]; Flags = $Matches[8]
    }
  }
  if ($Frame -cmatch ($head + '(\d{4}) (\d{2}\.\d) ([01]{8})\r$')) {
    return [pscustomobject][ordered]@{
      Kind = 'dq1'; InputVoltage = & $num $Matches[1]; InputFaultVoltage = & $num $Matches[2]; OutputVoltage = & $num $Matches[3]
      Load = [int]$Matches[4]; InputFrequency = & $num $Matches[5]; BatteryLevel = [int]$Matches[6]
      Temperature = & $num $Matches[7]; Flags = $Matches[8]
    }
  }
  if ($Frame -cmatch '^#(\d{3}\.\d) (\d{3}) (\d{2}\.\d\d) (\d{2}\.\d)\r$') {
    return [pscustomobject][ordered]@{
      Kind = 'rating'; Voltage = & $num $Matches[1]; Current = [int]$Matches[2]; BatteryVoltage = & $num $Matches[3]; Frequency = & $num $Matches[4]
    }
  }
  return $null
}

# Combines HID values with decoded replies. Replies are used only for 0D9F:0004. The battery
# voltage encoding was verified on a unit that sends Megatec replies, so it is decoded only after
# a valid reply. Another unit with the same ID reports 1 normal and 2 muted (NUT issue #3903),
# so alarm values are named only when they agree with the beeper bit of a valid reply.
function ConvertTo-UpsMetrics {
  param([object[]]$Fields, [object[]]$Frames, [string]$ProductId = '0004')
  $known = $ProductId -eq '0004'
  $hid = @{}
  foreach ($f in $Fields) {
    if ($f.Type -eq 'Feature' -and $f.Valid -and -not $hid.ContainsKey($f.Path)) { $hid[$f.Path] = $f.Value }
  }
  $pick = { foreach ($p in $args) { if ($hid.ContainsKey($p)) { return $hid[$p] } } }
  $on = { foreach ($p in $args) { if ($hid.ContainsKey($p)) { return $hid[$p] -eq 1 } } $false }
  $either = { param($a, $b) if ($null -ne $a) { $a } else { $b } }
  $q1 = $null; $dq1 = $null; $rating = $null; $batteryVolts = $null
  if ($known) {
    $q1 = @($Frames | Where-Object { $_.Kind -eq 'status' }) | Select-Object -Last 1
    $dq1 = @($Frames | Where-Object { $_.Kind -eq 'dq1' }) | Select-Object -Last 1
    $rating = @($Frames | Where-Object { $_.Kind -eq 'rating' }) | Select-Object -Last 1
  }
  $megatec = [bool]($q1 -or $dq1 -or $rating)
  if ($megatec) {
    # UPS.Battery.Voltage holds whole volts in the low byte and tenths in the high byte (1A 05 = 26.5 V).
    $raw = @($Fields | Where-Object { $_.Type -eq 'Feature' -and $_.Path -eq 'UPS.Battery.Voltage' -and $null -ne $_.Value }) | Select-Object -First 1
    if ($raw -and (($raw.Value -shr 8) -band 0xFF) -le 9 -and ($raw.Value -shr 16) -eq 0) { $batteryVolts = ($raw.Value -band 0xFF) + (($raw.Value -shr 8) -band 0xFF) / 10 }
    if ($null -eq $batteryVolts -and $q1) { $batteryVolts = $q1.BatteryVoltage }
  }
  $reply = if ($q1) { $q1 } else { $dq1 }
  $fromReply = { param($name) if ($reply) { $reply.$name } }
  $fromRating = { param($name) if ($rating) { $rating.$name } }

  $ac = & $pick 'UPS.PowerSummary.PresentStatus.ACPresent' 'UPS.PresentStatus.ACPresent'
  $power = 'unknown'
  if ($null -ne $ac) { $power = if ($ac -eq 1) { 'mains' } else { 'battery' } }
  elseif ($reply) { $power = if ($reply.Flags[0] -eq '1') { 'battery' } else { 'mains' } }

  $status = @()
  if ($power -eq 'mains') { $status += 'OL' } elseif ($power -eq 'battery') { $status += 'OB' }
  if ((& $on 'UPS.PowerSummary.PresentStatus.BelowRemainingCapacityLimit' 'UPS.PresentStatus.BelowRemainingCapacityLimit') -or ($reply -and $reply.Flags[1] -eq '1')) { $status += 'LB' }
  if (& $on 'UPS.PowerSummary.PresentStatus.NeedReplacement' 'UPS.PresentStatus.NeedReplacement') { $status += 'RB' }
  if (& $on 'UPS.PowerSummary.PresentStatus.Charging' 'UPS.PresentStatus.Charging') { $status += 'CHRG' }
  if (& $on 'UPS.PowerSummary.PresentStatus.Discharging' 'UPS.PresentStatus.Discharging') { $status += 'DISCHRG' }
  if (& $on 'UPS.PowerSummary.PresentStatus.Overload' 'UPS.PresentStatus.Overload') { $status += 'OVER' }
  if (& $on 'UPS.PresentStatus.Boost') { $status += 'BOOST' }
  if (& $on 'UPS.PresentStatus.Buck') { $status += 'TRIM' }

  $charge = & $pick 'UPS.PowerSummary.RemainingCapacity' 'UPS.Battery.RemainingCapacity'
  # This HID field can hold an absolute capacity on other devices.
  $mode = & $pick 'UPS.PowerSummary.CapacityMode' 'UPS.Battery.CapacityMode'
  if (($null -ne $mode -and $mode -ne 2) -or (-not $known -and $null -eq $mode)) { $charge = $null }
  if ($null -eq $charge -and $dq1) { $charge = $dq1.BatteryLevel }
  if ($charge -lt 0 -or $charge -gt 100) { $charge = $null }

  $alarm = & $pick 'UPS.PowerSummary.AudibleAlarmControl' 'UPS.AudibleAlarmControl'
  $beeper = 'unknown'
  if ($null -ne $alarm) {
    $beeper = "raw($alarm)"
    $bit = if ($reply) { $reply.Flags[7] }
    if ($alarm -eq 2 -and $bit -eq '1') { $beeper = 'enabled' }
    if ($alarm -eq 3 -and $bit -eq '0') { $beeper = 'muted' }
  }

  [pscustomobject][ordered]@{
    Device = 'Powercom USB HID'
    UsbId = '0D9F:' + $ProductId.ToUpperInvariant()
    Power = $power
    Status = $status -join ' '
    BatteryCharge = $charge
    BatteryRuntime = & $pick 'UPS.PowerSummary.RunTimeToEmpty' 'UPS.Battery.RunTimeToEmpty'
    BatteryVoltage = $batteryVolts
    InputVoltage = & $either (& $pick 'UPS.Input.Voltage') (& $fromReply 'InputVoltage')
    InputFrequency = & $either (& $pick 'UPS.Input.Frequency') (& $fromReply 'InputFrequency')
    OutputVoltage = & $either (& $pick 'UPS.Output.Voltage') (& $fromReply 'OutputVoltage')
    OutputFrequency = & $pick 'UPS.Output.Frequency'
    Load = & $either (& $pick 'UPS.Output.PercentLoad') (& $fromReply 'Load')
    Temperature = $(if ($q1) { $q1.Temperature })
    Beeper = $beeper
    Flags = $(if ($reply) { $reply.Flags } else { '?' })
    NominalVoltage = & $either (& $pick 'UPS.Output.ConfigVoltage' 'UPS.Input.ConfigVoltage') (& $fromRating 'Voltage')
    NominalCurrent = & $either (& $pick 'UPS.Output.ConfigCurrent') (& $fromRating 'Current')
    NominalFrequency = & $either (& $pick 'UPS.Output.ConfigFrequency') (& $fromRating 'Frequency')
    NominalBatteryVoltage = & $fromRating 'BatteryVoltage'
  }
}

# States for POST /api/states/<entity_id>. Without metrics every entity becomes unavailable.
# Temperature and output frequency are not published because no second source confirms them.
function ConvertTo-HomeAssistantStates {
  param($Metrics, [string]$Prefix = 'powercom_ups', [string]$Name = 'Powercom UPS')
  $inv = [Globalization.CultureInfo]::InvariantCulture
  $defs = @(
    @('BatteryCharge', 'battery_charge', 'Battery charge', '%', 'battery', $null),
    @('BatteryRuntime', 'battery_runtime', 'Battery runtime', 's', 'duration', $null),
    @('BatteryVoltage', 'battery_voltage', 'Battery voltage', 'V', 'voltage', $null),
    @('InputVoltage', 'input_voltage', 'Input voltage', 'V', 'voltage', $null),
    @('InputFrequency', 'input_frequency', 'Input frequency', 'Hz', 'frequency', $null),
    @('OutputVoltage', 'output_voltage', 'Output voltage', 'V', 'voltage', $null),
    @('Load', 'load', 'Load', '%', $null, 'mdi:gauge')
  )
  foreach ($d in $defs) {
    $value = if ($Metrics) { $Metrics.($d[0]) }
    # Expire stale values when just one report drops out. A reading of 0 is valid.
    $attributes = [ordered]@{ friendly_name = "$Name $($d[2])"; unit_of_measurement = $d[3]; state_class = 'measurement' }
    if ($d[4]) { $attributes.device_class = $d[4] }
    if ($d[5]) { $attributes.icon = $d[5] }
    [pscustomobject]@{
      EntityId = "sensor.${Prefix}_$($d[1])"
      State = if ($null -ne $value) { ([double]$value).ToString('0.###', $inv) } else { 'unavailable' }
      Attributes = $attributes
    }
  }
  $source = [ordered]@{ friendly_name = "$Name Power source"; device_class = 'enum'; options = @('mains', 'battery'); icon = 'mdi:power-plug' }
  if ($Metrics) { $source.ups_status = $Metrics.Status; $source.flags = $Metrics.Flags }
  [pscustomobject]@{
    EntityId = "sensor.${Prefix}_power_source"
    State = if (-not $Metrics) { 'unavailable' } elseif ($Metrics.Power -in 'mains', 'battery') { $Metrics.Power } else { 'unknown' }
    Attributes = $source
  }
  [pscustomobject]@{
    EntityId = "sensor.${Prefix}_beeper"
    State = if (-not $Metrics) { 'unavailable' } elseif ($Metrics.Beeper -in 'enabled', 'muted') { $Metrics.Beeper } else { 'unknown' }
    Attributes = [ordered]@{ friendly_name = "$Name Beeper"; icon = $(if ($Metrics -and $Metrics.Beeper -eq 'enabled') { 'mdi:volume-high' } else { 'mdi:volume-off' }) }
  }
}

function Get-HomeAssistantSettings([string]$ConfigPath, [string]$Url, [string]$EntityPrefix) {
  $config = $null
  if ($ConfigPath -and (Test-Path -LiteralPath $ConfigPath)) {
    try { $config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json -ErrorAction Stop }
    catch { throw 'Cannot read the local Home Assistant configuration. Check the file and its JSON syntax.' }
  }
  if (-not $Url -and $config) { $Url = [string]$config.url }
  if (-not $EntityPrefix -and $config) { $EntityPrefix = [string]$config.entityPrefix }
  if (-not $EntityPrefix) { $EntityPrefix = 'powercom_ups' }
  if (-not $Url) { throw "Set the Home Assistant URL with -Url or in $ConfigPath." }
  $uri = $null
  if ($Url -notmatch '\Ahttps?://[^\s/?#@\\]+/?\z' -or
      -not [uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri) -or
      -not $uri.Host -or $uri.Port -eq 0) {
    throw 'Use a base URL such as https://ha.example.org without credentials or an API path.'
  }
  if ($EntityPrefix -cnotmatch '\A[a-z][a-z0-9]*(?:_[a-z0-9]+)*\z' -or $EntityPrefix.Length -gt 41) {
    throw 'Use a lowercase prefix starting with a letter, with optional digits and single underscores between words (41 characters maximum).'
  }
  [pscustomobject]@{ Url = $Url.TrimEnd('/'); EntityPrefix = $EntityPrefix }
}

function Read-HomeAssistantToken([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { throw "No Home Assistant token at $Path. Run .\Get-UpsMetrics.ps1 -SaveToken first." }
  $secure = (Get-Content -LiteralPath $Path -Raw).Trim() | ConvertTo-SecureString
  $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
  try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

# Stops at the first failure, so an unreachable server costs one timeout per cycle.
function Send-HomeAssistantStates([string]$BaseUrl, [string]$Token, [object[]]$States, [switch]$Remove, [int]$TimeoutSec = 5) {
  if ($BaseUrl -like 'https:*') { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 }
  $headers = @{ Authorization = "Bearer $Token" }
  foreach ($s in $States) {
    $uri = "$BaseUrl/api/states/$($s.EntityId)"
    if ($Remove) {
      try { $null = Invoke-RestMethod -Method Delete -Uri $uri -Headers $headers -TimeoutSec $TimeoutSec -MaximumRedirection 0 -UseBasicParsing }
      catch { if (-not $_.Exception.Response -or [int]$_.Exception.Response.StatusCode -ne 404) { throw } }
      continue
    }
    $json = [ordered]@{ state = $s.State; attributes = $s.Attributes } | ConvertTo-Json -Compress -Depth 4
    $null = Invoke-RestMethod -Method Post -Uri $uri -Headers $headers -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec $TimeoutSec -MaximumRedirection 0 -UseBasicParsing
  }
}

# One line per Home Assistant error, so the loop logs a repeated error only once. For an HTTP
# error, Windows PowerShell 5.1 returns the response body from ToString(), often several lines of
# HTML, and drops the status code. Use the exception's message, which has the status code, and the
# first line of the body. Other errors keep ToString(), which holds the cmdlet's message, for
# example for a refused redirect.
function Get-HomeAssistantErrorText($ErrorRecord) {
  if ($ErrorRecord.Exception.Response) {
    $text = $ErrorRecord.Exception.Message
    $details = if ($ErrorRecord.ErrorDetails) { $ErrorRecord.ErrorDetails.Message }
    $first = @("$details" -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) | Select-Object -First 1
    if ($first) {
      if ($first.Length -gt 100) { $first = $first.Substring(0, 100) + '...' }
      $text = "$text $first"
    }
  } else {
    $text = $ErrorRecord.ToString()
  }
  $text = ($text -replace '\s+', ' ').Trim()
  if ($text.Length -gt 300) { $text = $text.Substring(0, 300) + '...' }
  $text
}

function Log([string]$message) {
  $line = "{0} - {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $message
  Write-Output $line
  for ($try = 0; $try -lt 10; $try++) {
    try {
      if ((Test-Path -LiteralPath $logFile) -and (Get-Item -LiteralPath $logFile).Length -ge ($MaxLogMB * 1MB)) {
        Move-Item -LiteralPath $logFile -Destination "$logFile.1" -Force
      }
      Add-Content -LiteralPath $logFile -Value $line -ErrorAction Stop
      break
    } catch {
      if ($try -eq 9) { Write-Warning 'Unable to update metrics log.' }
      Start-Sleep -Milliseconds 500
    }
  }
}

function Find-UpsInterface([string]$PidHex, [int]$Attempts = 3) {
  for ($i = 0; $i -lt $Attempts; $i++) {
    $dev = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
      Where-Object { $_.InstanceId -like "HID\VID_0D9F&PID_$PidHex\*" -or $_.InstanceId -like "HID\VID_0D9F&PID_$PidHex&*" })
    if ($dev.Count -gt 1) { throw 'Multiple matching HID interfaces found. Refusing to choose one.' }
    if ($dev.Count -eq 1) { return '\\?\' + ($dev[0].InstanceId -replace '\\', '#') + '#{4d1e55b2-f16f-11cf-88cb-001111000030}' }
    if ($i -lt $Attempts - 1) { Start-Sleep -Seconds 2 }
  }
  throw "Powercom UPS (USB 0D9F:$PidHex) not found."
}

# Megatec replies appear only where report 0xA0 holds seven bytes of an 8-byte feature report.
# Units of the binary family use these reports differently, so they are not polled there.
function Test-UpsReplyChannel([object[]]$Fields, [int]$FeatureLength) {
  $FeatureLength -eq 8 -and @($Fields | Where-Object { $_.Type -eq 'Feature' -and $_.ReportId -eq 0xA0 -and $_.ReportCount -eq 7 }).Count -gt 0
}

# Polls the reply buffer until a Q1 status and an F rating reply were seen.
# The controller refreshes the buffer about every 3 s.
function Read-UpsTextFrames([string]$Path, [int]$TimeoutMs = 4000) {
  $found = @{}
  $h = [PcmUpsTelemetry]::Open($Path)
  try {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
      $frame = $null
      try { $frame = Get-UpsTextFrame ([PcmUpsTelemetry]::ReadBlock($h, 0xA0, 7, 8)) ([PcmUpsTelemetry]::ReadBlock($h, 0xA0, 7, 8)) } catch { }
      if ($frame) { $parsed = ConvertFrom-UpsTextFrame $frame; if ($parsed) { $found[$parsed.Kind] = $parsed } }
      if ($found.ContainsKey('status') -and $found.ContainsKey('rating')) { break }
      Start-Sleep -Milliseconds 100
    } while ($timer.ElapsedMilliseconds -lt $TimeoutMs)
  } finally { $h.Dispose() }
  @($found.Values)
}

# Throws when the UPS opens but gives neither a valid HID value nor a reply, so callers treat it
# like a device that cannot be opened. A valid zero or a partial sample is a reading.
function Read-UpsMetrics([string]$Path, [string]$PidHex) {
  $snapshot = [PcmUpsTelemetry]::Read($Path, $false)
  $fields = @($snapshot.Fields | ForEach-Object { ConvertTo-HidFieldInfo $_ })
  $frames = if ($PidHex -eq '0004' -and (Test-UpsReplyChannel $fields $snapshot.FeatureLength)) { Read-UpsTextFrames $Path } else { @() }
  if (-not $frames -and @($fields | Where-Object { $_.Valid }).Count -eq 0) {
    $cause = $fields | Where-Object { $_.Error } | Select-Object -First 1 -ExpandProperty Error
    throw "The UPS opened but returned no usable data$(if ($cause) { " ($cause)" })."
  }
  ConvertTo-UpsMetrics -Fields $fields -Frames $frames -ProductId $PidHex
}

if ($Sample) {
  $fixture = Join-Path $PSScriptRoot 'tests\fixtures\0d9f-0004-diagnostics.json'
  $data = Get-Content -LiteralPath $fixture -Raw | ConvertFrom-Json
  $metrics = ConvertTo-UpsMetrics -Fields $data.Fields -Frames $data.TextFrames -ProductId '0004'
  if ($Preview) {
    ConvertTo-HomeAssistantStates -Metrics $metrics | Select-Object EntityId, State, @{ Name = 'Unit'; Expression = { $_.Attributes.unit_of_measurement } }
  } else { $metrics }
  return
}

if ($SaveToken) {
  $secure = Read-Host -AsSecureString 'Home Assistant long-lived access token'
  if ($secure.Length -eq 0) { throw 'No token entered.' }
  $dir = Split-Path -Parent $TokenPath
  if ($dir -and -not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir }
  $secure | ConvertFrom-SecureString | Set-Content -LiteralPath $TokenPath -Encoding ASCII
  "Token saved for $env:USERNAME in $TokenPath"
  return
}

if (-not ('PcmUpsTelemetry' -as [type])) { Add-Type -TypeDefinition $src }
$ProductId = $ProductId.ToUpperInvariant()

if ($Diagnostics) {
  $path = Find-UpsInterface $ProductId
  $snapshot = [PcmUpsTelemetry]::Read($path, $true)
  $fields = @($snapshot.Fields | ForEach-Object { ConvertTo-HidFieldInfo $_ })
  $frames = @()
  if ($ProductId -eq '0004' -and (Test-UpsReplyChannel $fields $snapshot.FeatureLength)) { $frames = Read-UpsTextFrames $path 6000 }
  [pscustomobject][ordered]@{
    Generated = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    UsbId = '{0:X4}:{1:X4}' -f $snapshot.VendorId, $snapshot.ProductId
    Version = '{0:X4}' -f $snapshot.Version
    Manufacturer = $snapshot.Manufacturer
    Product = $snapshot.Product
    TopCollection = Get-HidUsageName $snapshot.UsagePage $snapshot.Usage
    ReportLengths = [ordered]@{ Input = $snapshot.InputLength; Output = $snapshot.OutputLength; Feature = $snapshot.FeatureLength }
    Collections = @($snapshot.Collections | ForEach-Object { (@($_ | ForEach-Object { Get-HidUsageName (($_ -shr 16) -band 0xFFFF) ($_ -band 0xFFFF) })) -join '.' })
    Fields = $fields
    FeatureReports = @($snapshot.FeatureReports.Values)
    InputReports = @($snapshot.InputReports.Values)
    TextFrames = $frames
    WindowsBattery = @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object EstimatedChargeRemaining, EstimatedRunTime, BatteryStatus)
    Metrics = ConvertTo-UpsMetrics -Fields $fields -Frames $frames -ProductId $ProductId
  }
  return
}

if (-not $HomeAssistant) {
  Read-UpsMetrics (Find-UpsInterface $ProductId) $ProductId
  return
}

# The scheduled task has no console, so loop mode also logs why it could not start.
try {
  $settings = Get-HomeAssistantSettings $configFile $Url $EntityPrefix
  $token = Read-HomeAssistantToken $TokenPath
} catch {
  if ($IntervalSeconds) { Log "ERROR: startup: $($_.Exception.Message)" }
  throw
}
if ($RemoveStates) {
  $states = @(ConvertTo-HomeAssistantStates -Metrics $null -Prefix $settings.EntityPrefix)
  Send-HomeAssistantStates $settings.Url $token $states -Remove
  $states | ForEach-Object { "removed $($_.EntityId)" }
  return
}
if (-not $IntervalSeconds) {
  $metrics = Read-UpsMetrics (Find-UpsInterface $ProductId) $ProductId
  $states = @(ConvertTo-HomeAssistantStates -Metrics $metrics -Prefix $settings.EntityPrefix)
  Send-HomeAssistantStates $settings.Url $token $states
  $states | Select-Object EntityId, State
  return
}

# Long-running publisher. A single failed UPS read keeps the previous states; the second
# marks the entities unavailable. Home Assistant errors back off up to 10 minutes.
# The lock is per Windows session and ignores the prefix: one loop per signed-in user.
$lock = New-Object Threading.Mutex($false, 'PowercomUpsMetrics')
$held = $false
try {
  try { $held = $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $held = $true }
  if (-not $held) {
    Log 'ERROR: startup: Another metrics publisher is running in this Windows session.'
    throw 'Another metrics publisher is running.'
  }
  Log "metrics started: $($settings.Url) as $($settings.EntityPrefix), every $IntervalSeconds s"
  $upsError = ''; $haError = ''; $failures = 0; $retryAt = [datetime]::MinValue; $backoff = $IntervalSeconds; $path = $null
  while ($true) {
    $metrics = $null
    try {
      if (-not $path) { $path = Find-UpsInterface $ProductId 1 }
      $metrics = Read-UpsMetrics $path $ProductId
      $failures = 0
      if ($upsError) { Log 'UPS readable again'; $upsError = '' }
    } catch {
      $path = $null
      $failures++
      if ($_.Exception.Message -ne $upsError) { $upsError = $_.Exception.Message; Log "ERROR: UPS: $upsError" }
    }
    if ((Get-Date) -ge $retryAt -and ($metrics -or $failures -ge 2)) {
      try {
        Send-HomeAssistantStates $settings.Url $token @(ConvertTo-HomeAssistantStates -Metrics $metrics -Prefix $settings.EntityPrefix)
        if ($haError) { Log 'Home Assistant reachable again'; $haError = '' }
        $backoff = $IntervalSeconds
      } catch {
        $message = Get-HomeAssistantErrorText $_
        if ($message -ne $haError) { $haError = $message; Log "ERROR: Home Assistant: $haError" }
        $retryAt = (Get-Date).AddSeconds($backoff)
        $backoff = [Math]::Min($backoff * 2, 600)
      }
    }
    Start-Sleep -Seconds $IntervalSeconds
  }
} finally {
  if ($held) { $lock.ReleaseMutex() }
  $lock.Dispose()
}
