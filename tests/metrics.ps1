# Offline checks for Get-UpsMetrics.ps1, the metrics launcher and Set-WatchTask.ps1.
# Uses reports captured from a real 0D9F:0004 unit (tests\fixtures). Never opens a device.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$fixtures = Join-Path $PSScriptRoot 'fixtures'
$metricsScript = Join-Path $root 'Get-UpsMetrics.ps1'
$errors = $null
$tree = [Management.Automation.Language.Parser]::ParseFile($metricsScript, [ref]$null, [ref]$errors)
if ($errors) { throw $errors[0] }
function Assert($Condition, [string]$Message) { if (-not $Condition) { throw "Check failed: $Message" } }

# The telemetry code stays read-only: no write or set API, and a GENERIC_READ handle.
$code = $tree.Find({ param($n) $n -is [Management.Automation.Language.StringConstantExpressionAst] -and $n.Value.Contains('class PcmUpsTelemetry') }, $true).Value
foreach ($forbidden in 'SetFeature', 'SetOutputReport', 'WriteFile', 'HidP_Set', 'DeviceIoControl', '0xC0000000', '0x40000000') {
  Assert (-not $code.Contains($forbidden)) "telemetry code must not contain $forbidden"
}
Assert ($code.Contains('GenericRead = 0x80000000')) 'the device must be opened with GENERIC_READ'
if (-not ('PcmUpsTelemetry' -as [type])) { Add-Type -TypeDefinition $code }

foreach ($name in 'Get-HidUsageName', 'Get-HidFieldPath', 'ConvertTo-HidFieldInfo', 'Get-UpsTextFrame', 'ConvertFrom-UpsTextFrame',
                  'ConvertTo-UpsMetrics', 'ConvertTo-HomeAssistantStates', 'Test-UpsReplyChannel', 'Get-HomeAssistantSettings', 'Read-HomeAssistantToken', 'Send-HomeAssistantStates', 'Get-HomeAssistantErrorText') {
  $f = $tree.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
  . ([scriptblock]::Create($f.Extent.Text))
}

# Usage names and NUT-style paths.
Assert ((Get-HidUsageName 0x84 0x5A) -eq 'AudibleAlarmControl') 'usage name'
Assert ((Get-HidUsageName 0xFF86 0x80) -eq 'ff860080') 'unknown usages are shown as hex'
$field = [pscustomobject]@{ Collection = @([long]0x840004, [long]0x840024); UsagePage = 0x85; Usage = 0x66 }
Assert ((Get-HidFieldPath $field) -eq 'UPS.PowerSummary.RemainingCapacity') 'usage path'

# Value validation: declared logical range and no declared units.
$raw = { param($v, $min, $max, $units) [pscustomobject]@{ Type = 'Feature'; ReportId = 1; Collection = @([long]0x840004); UsagePage = 0x84; Usage = 0x56
  Value = $v; Bytes = $null; LogicalMin = $min; LogicalMax = $max; BitSize = 32; ReportCount = 1; Units = $units; UnitExponent = 0; IsButton = $false; IsConstant = $false; Error = $null } }
Assert ((ConvertTo-HidFieldInfo (& $raw 892418104 0 99999 0)).Valid -eq $false) 'ASCII bytes in DelayBeforeStartup are rejected'
Assert ((ConvertTo-HidFieldInfo (& $raw 60 0 99999 0)).Valid) 'in-range value accepted'
Assert ((ConvertTo-HidFieldInfo (& $raw 60 0 99999 0x1001)).Valid -eq $false) 'values with declared units are not interpreted'
Assert ((ConvertTo-HidFieldInfo (& $raw $null 0 99999 0)).Valid -eq $false) 'unread value rejected'

# Reply buffers captured from the unit, decoded under a decimal-comma culture.
$hexToBytes = { param($hex) [byte[]]@(for ($i = 0; $i -lt $hex.Length; $i += 2) { [Convert]::ToByte($hex.Substring($i, 2), 16) }) }
$buffers = @{}
& {
  $saved = [Threading.Thread]::CurrentThread.CurrentCulture
  [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('uk-UA')
  try {
    Assert ((1.5).ToString() -eq '1,5') 'culture switch for the parsing checks'
    foreach ($line in Get-Content (Join-Path $fixtures '0d9f-0004-reply-buffers.txt')) {
      if ($line -match '^\s*(#|$)') { continue }
      $kind, $hex, $label = -split ($line -replace '#.*$', '')
      $frame = Get-UpsTextFrame (& $hexToBytes $hex)
      $parsed = if ($frame) { ConvertFrom-UpsTextFrame $frame }
      $got = if ($parsed) { $parsed.Kind } else { 'none' }
      Assert ($got -eq $kind) "reply buffer '$label' decoded as $got, expected $kind"
      $buffers[$label] = $parsed
    }
    $q1 = $buffers['status']
    Assert ($q1.InputVoltage -eq 218 -and $q1.OutputVoltage -eq 218 -and $q1.Load -eq 10 -and $q1.InputFrequency -eq 50) 'Q1 line values'
    Assert ($q1.BatteryVoltage -eq 26.5 -and $q1.Temperature -eq 35 -and $q1.Flags -eq '00001000') 'Q1 battery voltage, temperature and flags'
    Assert ($buffers['dq1'].BatteryLevel -eq 100 -and $buffers['dq1'].Temperature -eq 50) 'DQ1 battery level'
    $f = $buffers['rating']
    Assert ($f.Voltage -eq 230 -and $f.Current -eq 9 -and $f.BatteryVoltage -eq 24 -and $f.Frequency -eq 50) 'F rating values'
    Assert ($buffers['beeper-on'].Flags -eq '00001001') 'beeper bit in DQ1'
  } finally { [Threading.Thread]::CurrentThread.CurrentCulture = $saved }
}
Assert ($null -eq (Get-UpsTextFrame ([byte[]]@(1, 2, 3)))) 'short block rejected'
# Two complete Q1 replies of the same length can share the first seven bytes, which is all the
# in-block check compares. A buffer that changed between two full reads must be rejected.
$replyBytes = & $hexToBytes ((Get-Content (Join-Path $fixtures '0d9f-0004-reply-buffers.txt') | Where-Object { $_ -match '^status ' }) -split ' ')[1]
$hybrid = [byte[]]$replyBytes.Clone()
$hybrid[46] = [byte][char]'1'   # last flag of the Q1 reply: beeper on instead of off
Assert ((Get-UpsTextFrame $replyBytes) -and (Get-UpsTextFrame $hybrid)) 'each block alone passes the in-block check'
Assert ((Get-UpsTextFrame $replyBytes $replyBytes) -eq (Get-UpsTextFrame $replyBytes)) 'two identical reads are accepted'
Assert ($null -eq (Get-UpsTextFrame $replyBytes $hybrid) -and $null -eq (Get-UpsTextFrame $hybrid $replyBytes)) 'a block that changed between reads is rejected'
Assert ($null -eq (Get-UpsTextFrame $replyBytes $null) -and $null -eq (Get-UpsTextFrame $replyBytes ([byte[]]@(1)))) 'a missing second read is rejected'
# Replies are polled only where report 0xA0 holds 7 bytes of an 8-byte feature report.
$a0 = [pscustomobject]@{ Type = 'Feature'; ReportId = 0xA0; ReportCount = 7 }
Assert (Test-UpsReplyChannel @($a0) 8) 'reply channel present'
Assert (-not (Test-UpsReplyChannel @($a0) 17)) 'binary family with longer reports'
Assert (-not (Test-UpsReplyChannel @([pscustomobject]@{ Type = 'Feature'; ReportId = 0xA0; ReportCount = 2 }) 8)) 'other layout of 0xA0'
Assert (-not (Test-UpsReplyChannel @([pscustomobject]@{ Type = 'Input'; ReportId = 0xA0; ReportCount = 7 }) 8)) 'input reports do not count'
Assert (-not (Test-UpsReplyChannel @() 8)) 'no 0xA0 report'
Assert ($null -eq (ConvertFrom-UpsTextFrame "(218.0 218.0 218.0 010 50.0 26.5 35.0 0000100`r")) 'malformed reply rejected'

# Metrics from selected, anonymized fields of the real diagnostics dump.
$diag = Get-Content (Join-Path $fixtures '0d9f-0004-diagnostics.json') -Raw | ConvertFrom-Json
$m = ConvertTo-UpsMetrics -Fields $diag.Fields -Frames $diag.TextFrames -ProductId '0004'
foreach ($p in $diag.Metrics.PSObject.Properties) {
  Assert ("$($m.($p.Name))" -eq "$($p.Value)") "metric $($p.Name) is $($m.($p.Name)), the live run gave $($p.Value)"
}
Assert ($m.Power -eq 'mains' -and $m.Status -eq 'OL' -and $m.Flags -eq '00001000') 'power state'
Assert ($m.BatteryCharge -eq 100 -and $m.BatteryRuntime -eq 800 -and $m.BatteryVoltage -eq 26.5) 'battery values'
Assert ($m.InputVoltage -eq 224 -and $m.OutputVoltage -eq 224 -and $m.InputFrequency -eq 50 -and $m.Load -eq 11) 'input and output values'
Assert ($m.Beeper -eq 'muted' -and $m.Temperature -eq 35) 'beeper and temperature'
Assert ($m.NominalVoltage -eq 230 -and $m.NominalCurrent -eq 9 -and $m.NominalFrequency -eq 50 -and $m.NominalBatteryVoltage -eq 24) 'ratings'

# Public sample mode must not discover a device or read the publisher's configuration.
function Get-PnpDevice { throw 'Unexpected device access' }
$sample = & $metricsScript -Sample
Assert ($sample.UsbId -eq '0D9F:0004' -and $sample.BatteryCharge -eq 100 -and $sample.Load -eq 11) 'offline sample'
$sampleStates = @(& $metricsScript -Sample -Preview)
Assert ($sampleStates.Count -eq 9 -and $sampleStates[0].EntityId -eq 'sensor.powercom_ups_battery_charge' -and $sampleStates[0].Unit -eq '%') 'offline preview'
$refused = $false
try { & $metricsScript -Sample -HomeAssistant } catch [Management.Automation.ParameterBindingException] { $refused = $true }
Assert $refused 'sample data cannot be published'
Assert (@($diag.Fields | Where-Object { $_.Path -match 'Serial|Date|Name' -or $_.Bytes }).Count -eq 0) 'fixture omits identity fields and raw bytes'

# HID values alone: without a reply the firmware family is unknown, so report 0x1A is not decoded.
$hidOnly = ConvertTo-UpsMetrics -Fields $diag.Fields -Frames @() -ProductId '0004'
Assert ($null -eq $hidOnly.BatteryVoltage -and $hidOnly.Beeper -eq 'raw(3)' -and $hidOnly.Power -eq 'mains' -and $hidOnly.Flags -eq '?' -and $null -eq $hidOnly.Temperature) 'without replies the firmware family is unknown'
# Other 0D9F:0004 firmware reports 2 while muted (NUT issue #3903); never call that enabled without replies.
$binary = @($diag.Fields | ForEach-Object { $c = $_.PSObject.Copy(); if ($c.Path -like '*AudibleAlarmControl') { $c.Value = 2 }; $c })
Assert ((ConvertTo-UpsMetrics -Fields $binary -Frames @() -ProductId '0004').Beeper -eq 'raw(2)') 'alarm values need the Megatec family'
Assert ((ConvertTo-UpsMetrics -Fields $binary -Frames $diag.TextFrames -ProductId '0004').Beeper -eq 'raw(2)') 'alarm value must agree with the beeper bit'
# Captured together on the real unit: AudibleAlarmControl 2 and a DQ1 reply with the beeper bit set.
Assert ((ConvertTo-UpsMetrics -Fields $binary -Frames @($buffers['beeper-on']) -ProductId '0004').Beeper -eq 'enabled') 'enabled alarm'
Assert ((ConvertTo-UpsMetrics -Fields $diag.Fields -Frames @($buffers['beeper-on']) -ProductId '0004').Beeper -eq 'raw(3)') 'disagreeing values stay raw'
$onlyRating = @($diag.TextFrames | Where-Object { $_.Kind -eq 'rating' })
Assert ((ConvertTo-UpsMetrics -Fields $diag.Fields -Frames $onlyRating -ProductId '0004').BatteryVoltage -eq 26.5) 'any valid reply identifies the family'
# Replies alone.
$repliesOnly = ConvertTo-UpsMetrics -Fields @() -Frames $diag.TextFrames -ProductId '0004'
Assert ($repliesOnly.Power -eq 'mains' -and $repliesOnly.InputVoltage -eq 224 -and $repliesOnly.BatteryCharge -eq 100 -and $repliesOnly.BatteryVoltage -eq 26.5) 'metrics without HID values'
# A different product ID: no vendor decoding and no alarm semantics.
$other = ConvertTo-UpsMetrics -Fields $diag.Fields -Frames $diag.TextFrames -ProductId '0005'
Assert ($other.Beeper -eq 'raw(3)' -and $null -eq $other.BatteryVoltage -and $null -eq $other.Temperature -and $other.Flags -eq '?' -and $other.UsbId -eq '0D9F:0005') 'unverified product IDs'

# Reject absolute capacities and out-of-range percentages.
$absolute = @($diag.Fields | ForEach-Object { $c = $_.PSObject.Copy(); if ($c.Path -like '*.CapacityMode') { $c.Value = 1 }; $c })
Assert ($null -eq (ConvertTo-UpsMetrics -Fields $absolute -Frames @() -ProductId '0005').BatteryCharge) 'absolute capacities are not percentages'
$invalidCharge = [pscustomobject]@{ Kind = 'dq1'; Flags = '00001000'; BatteryLevel = 105 }
Assert ($null -eq (ConvertTo-UpsMetrics -Fields @() -Frames @($invalidCharge)).BatteryCharge) 'impossible percentage'
# Synthetic outage (no on-battery capture exists): ACPresent off, Discharging on, utility-fail and low-battery bits set.
$outage = @($diag.Fields | ForEach-Object { $_.PSObject.Copy() })
foreach ($f in $outage) {
  if ($f.Path -like '*.PresentStatus.ACPresent') { $f.Value = 0 }
  if ($f.Path -like '*.PresentStatus.Discharging') { $f.Value = 1 }
  if ($f.Path -eq 'UPS.Battery.Voltage') { $f.Value = 0x0718 }
}
$frames = @($diag.TextFrames | ForEach-Object { $c = $_.PSObject.Copy(); if ($c.Flags) { $c.Flags = '11001000' }; $c })
$ob = ConvertTo-UpsMetrics -Fields $outage -Frames $frames -ProductId '0004'
Assert ($ob.Power -eq 'battery' -and $ob.Status -eq 'OB LB DISCHRG' -and $ob.BatteryVoltage -eq 24.7) 'synthetic outage'
$bad = @($diag.Fields | ForEach-Object { $c = $_.PSObject.Copy(); if ($c.Path -eq 'UPS.Battery.Voltage') { $c.Value = 0x0A1A }; $c })
Assert ($null -eq (ConvertTo-UpsMetrics -Fields $bad -Frames $onlyRating -ProductId '0004').BatteryVoltage) 'battery voltage bytes outside volts.tenths are ignored'

# Home Assistant states.
& {
  $saved = [Threading.Thread]::CurrentThread.CurrentCulture
  [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('uk-UA')
  try {
    $states = @(ConvertTo-HomeAssistantStates -Metrics $m -Prefix 'powercom_ups_test')
    $byId = @{}; foreach ($s in $states) { $byId[$s.EntityId] = $s }
    Assert ($states.Count -eq 9) "nine entities, got $($states.Count)"
    Assert ($byId['sensor.powercom_ups_test_battery_voltage'].State -eq '26.5') 'invariant number format'
    Assert ($byId['sensor.powercom_ups_test_battery_charge'].State -eq '100') 'charge state'
    $a = $byId['sensor.powercom_ups_test_battery_charge'].Attributes
    Assert ($a.unit_of_measurement -eq '%' -and $a.device_class -eq 'battery' -and $a.state_class -eq 'measurement') 'charge attributes'
    $a = $byId['sensor.powercom_ups_test_battery_runtime'].Attributes
    Assert ($a.unit_of_measurement -eq 's' -and $a.device_class -eq 'duration') 'runtime attributes'
    $p = $byId['sensor.powercom_ups_test_power_source']
    Assert ($p.State -eq 'mains' -and $p.Attributes.device_class -eq 'enum' -and $p.Attributes.ups_status -eq 'OL' -and $p.Attributes.flags -eq '00001000') 'power source'
    Assert ($byId['sensor.powercom_ups_test_beeper'].State -eq 'muted') 'beeper state'
    Assert (-not $byId.ContainsKey('sensor.powercom_ups_test_temperature')) 'temperature is not published'
    $down = @(ConvertTo-HomeAssistantStates -Metrics $null -Prefix 'powercom_ups_test')
    Assert ($down.Count -eq 9 -and @($down | Where-Object { $_.State -ne 'unavailable' }).Count -eq 0) 'unavailable states'
    Assert (@(ConvertTo-HomeAssistantStates -Metrics $hidOnly).Count -eq 9) 'default prefix'
    $partial = $m.PSObject.Copy(); $partial.BatteryVoltage = $null; $partial.Power = 'unknown'; $partial.Load = 0
    $ps = @(ConvertTo-HomeAssistantStates -Metrics $partial)
    Assert ($ps.Count -eq 9 -and ($ps | Where-Object { $_.EntityId -eq 'sensor.powercom_ups_power_source' }).State -eq 'unknown') 'unknown power'
    Assert (($ps | Where-Object { $_.EntityId -eq 'sensor.powercom_ups_battery_voltage' }).State -eq 'unavailable') 'missing values expire'
    Assert (($ps | Where-Object { $_.EntityId -eq 'sensor.powercom_ups_load' }).State -eq '0') 'zero is a measurement'
    $loud = $m.PSObject.Copy(); $loud.Beeper = 'enabled'
    Assert ((@(ConvertTo-HomeAssistantStates -Metrics $loud) | Where-Object { $_.EntityId -like '*_beeper' }).Attributes.icon -eq 'mdi:volume-high') 'enabled beeper icon'
    # The Home Assistant files are tested against these exact payloads (tests/test_home_assistant.py).
    $contract = Get-Content (Join-Path $fixtures 'home-assistant-states.json') -Raw | ConvertFrom-Json
    foreach ($case in @(@('reading', $m), @('unreadable', $null))) {
      $expected = $contract.($case[0]) | ConvertTo-Json -Depth 5 -Compress
      $actual = [ordered]@{}
      foreach ($s in ConvertTo-HomeAssistantStates -Metrics $case[1]) { $actual[$s.EntityId] = [ordered]@{ state = $s.State; attributes = $s.Attributes } }
      Assert (($actual | ConvertTo-Json -Depth 5 -Compress) -eq $expected) "Home Assistant payloads match tests\fixtures\home-assistant-states.json ($($case[0]))"
    }
  } finally { [Threading.Thread]::CurrentThread.CurrentCulture = $saved }
}

# Settings: CLI values win over Get-UpsMetrics.local.json; invalid values are refused.
$config = Join-Path $env:TEMP ('ups-metrics-' + [guid]::NewGuid() + '.json')
try {
  Set-Content -LiteralPath $config -Value '{ "url": "http://ha.example:8123/", "entityPrefix": "my_ups" }'
  $s = Get-HomeAssistantSettings $config '' ''
  Assert ($s.Url -eq 'http://ha.example:8123' -and $s.EntityPrefix -eq 'my_ups') 'settings file'
  $s = Get-HomeAssistantSettings $config 'https://10.0.0.5:8123' 'powercom_ups_test'
  Assert ($s.Url -eq 'https://10.0.0.5:8123' -and $s.EntityPrefix -eq 'powercom_ups_test') 'parameters override the file'
  Assert ((Get-HomeAssistantSettings '' 'http://ha:8123' '').EntityPrefix -eq 'powercom_ups') 'default prefix'
  foreach ($case in @(@('', ''), @('http://ha:8123/api/states', ''), @('ftp://ha', ''), @('http://user:pw@ha:8123', ''), @('http://ha:8123', 'Bad-Prefix'), @('http://ha:8123', 'x.y'),
                        @('http://ha:8123', 'bad__prefix'), @('http://ha:8123', 'bad_'), @('https://ha:99999', ''), @('https://ha\path', ''))) {
    $refused = $false
    try { $null = Get-HomeAssistantSettings '' $case[0] $case[1] }
    catch {
      Assert ($_.Exception.Message -notmatch 'user:pw') 'invalid URL must not echo credentials'
      $refused = $true
    }
    Assert $refused "settings '$($case -join ' ')' must be refused"
  }
} finally { Remove-Item -LiteralPath $config -Force -ErrorAction SilentlyContinue }

# Token file: DPAPI round trip for the current user.
$tokenFile = Join-Path $env:TEMP ('ups-token-' + [guid]::NewGuid() + '.txt')
try {
  ConvertTo-SecureString 'test-token-123' -AsPlainText -Force | ConvertFrom-SecureString | Set-Content -LiteralPath $tokenFile
  Assert ((Get-Content -LiteralPath $tokenFile -Raw) -notmatch 'test-token') 'token is stored encrypted'
  Assert ((Read-HomeAssistantToken $tokenFile) -eq 'test-token-123') 'token round trip'
} finally { Remove-Item -LiteralPath $tokenFile -Force -ErrorAction SilentlyContinue }

# -SaveToken stores the prompted token with DPAPI, with Read-Host replaced by a fake prompt.
$tokenDir = Join-Path $env:TEMP ('ups-token-' + [guid]::NewGuid())
$fakePrompt = @{ token = 'saved-token-456' }
function Read-Host { param([switch]$AsSecureString, $Prompt) if ($fakePrompt.token) { ConvertTo-SecureString $fakePrompt.token -AsPlainText -Force } else { New-Object Security.SecureString } }
try {
  $saved = Join-Path $tokenDir 'homeassistant.token'
  $null = & $metricsScript -SaveToken -TokenPath $saved
  Assert ((Get-Content -LiteralPath $saved -Raw) -notmatch 'saved-token') 'saved token is encrypted'
  Assert ((Read-HomeAssistantToken $saved) -eq 'saved-token-456') 'saved token round trip'
  $fakePrompt.token = ''
  $refused = $false
  try { $null = & $metricsScript -SaveToken -TokenPath (Join-Path $tokenDir 'empty.token') } catch { $refused = $true }
  Assert ($refused -and -not (Test-Path -LiteralPath (Join-Path $tokenDir 'empty.token'))) 'an empty token is refused'
} finally {
  Remove-Item function:Read-Host
  Remove-Item -LiteralPath $tokenDir -Recurse -Force -ErrorAction SilentlyContinue
}

# REST calls, with Invoke-RestMethod replaced by a recorder (found through dynamic scoping).
$recorder = @{ calls = New-Object Collections.ArrayList; failAfter = -1 }
function Invoke-RestMethod {
  param($Method, $Uri, $Headers, $ContentType, $Body, $TimeoutSec, $MaximumRedirection, [switch]$UseBasicParsing)
  Assert ($MaximumRedirection -eq 0) 'do not follow redirects'
  if ($recorder.failAfter -ge 0 -and $recorder.calls.Count -ge $recorder.failAfter) { throw 'connection refused' }
  $text = if ($Body) { [Text.Encoding]::UTF8.GetString($Body) }
  $null = $recorder.calls.Add([pscustomobject]@{ Method = "$Method"; Uri = "$Uri"; Auth = $Headers.Authorization; ContentType = $ContentType; Body = $text; Timeout = $TimeoutSec })
}
$states = @(ConvertTo-HomeAssistantStates -Metrics $m -Prefix 'powercom_ups_test')
Send-HomeAssistantStates 'http://ha.example:8123' 'tkn' $states
$calls = $recorder.calls
Assert ($calls.Count -eq $states.Count) 'one request per entity'
$first = $calls[0]
Assert ($first.Method -eq 'Post' -and $first.Uri -eq 'http://ha.example:8123/api/states/sensor.powercom_ups_test_battery_charge') 'POST /api/states/<entity_id>'
Assert ($first.Auth -eq 'Bearer tkn' -and $first.ContentType -like 'application/json*' -and $first.Timeout -eq 5) 'request headers'
$body = $first.Body | ConvertFrom-Json
Assert ($body.state -eq '100' -and $body.attributes.unit_of_measurement -eq '%' -and $body.attributes.device_class -eq 'battery') 'request body'
$source = ($calls | Where-Object { $_.Uri -like '*power_source' }).Body | ConvertFrom-Json
Assert ($source.state -eq 'mains' -and @($source.attributes.options).Count -eq 2) 'enum options'
$calls.Clear(); $recorder.failAfter = 1
$failed = $false
try { Send-HomeAssistantStates 'http://ha.example:8123' 'tkn' $states } catch { $failed = $true }
Assert ($failed -and $calls.Count -eq 1) 'a failed request stops the cycle'
$calls.Clear(); $recorder.failAfter = -1
Send-HomeAssistantStates 'http://ha.example:8123' 'tkn' $states -Remove
Assert (@($calls | Where-Object { $_.Method -ne 'Delete' }).Count -eq 0 -and $calls.Count -eq $states.Count) 'DELETE on removal'
Remove-Item function:Invoke-RestMethod

# Complete read failures, through a copy of the script with a fake HID class and its own mutex name.
# The copy never compiles the real class, so it cannot open a device or meet a running publisher.
Add-Type @'
using System;
using System.Collections.Generic;
public static class FakeUpsTelemetry {
  public static Queue<object> Reads = new Queue<object>();
  public static byte[] Block;
  public static object Read(string path, bool includeInput) { return Reads.Dequeue(); }
  public static IDisposable Open(string path) { return new System.IO.MemoryStream(); }
  public static byte[] ReadBlock(object h, byte first, int count, int size) {
    if (Block == null) throw new Exception("HidD_GetFeature 0xA0 failed, Win32 error 31");
    return Block;
  }
}
'@
# A snapshot where every report fails with Win32 error 31, except for the given values.
function New-FakeSnapshot([hashtable]$Values = @{}, [switch]$ReplyChannel) {
  $snapshot = New-Object PcmUpsSnapshot
  $snapshot.FeatureLength = 8
  $layout = @(@('Charge', 0x0E, 0x85, 0x66, 0x840024), @('ACPresent', 0x0A, 0x85, 0xD0, 0x840024, 0x840002), @('Load', 0x1F, 0x84, 0x35, 0x84001C))
  if ($ReplyChannel) { $layout += , @('Reply', 0xA0, 0xFF86, 0x80) }
  foreach ($d in $layout) {
    $f = New-Object PcmUpsField
    $f.Type = 'Feature'; $f.ReportId = $d[1]; $f.UsagePage = $d[2]; $f.Usage = $d[3]; $f.LogicalMax = 255
    $f.Collection = [long[]](@(0x840004) + @($d | Select-Object -Skip 4))
    $f.IsButton = $d[0] -eq 'ACPresent'
    $f.ReportCount = if ($d[0] -eq 'Reply') { 7 } else { 1 }
    if ($Values.ContainsKey($d[0])) { $f.Value = $Values[$d[0]] } else { $f.Error = 'Win32 error 31' }
    $snapshot.Fields.Add($f)
  }
  $snapshot
}
& {
  $fakeDir = Join-Path $env:TEMP ('ups-fake-' + [guid]::NewGuid())
  $fakeScript = Join-Path $fakeDir 'Get-UpsMetrics.ps1'
  [FakeUpsTelemetry]::Reads.Clear(); [FakeUpsTelemetry]::Block = $null
  $fakeToken = Join-Path $fakeDir 'fake.token'
  $fake = @{ posts = New-Object Collections.ArrayList; cycles = New-Object Collections.ArrayList }
  function Get-PnpDevice { [pscustomobject]@{ InstanceId = 'HID\VID_0D9F&PID_0004\FAKE' } }
  function Invoke-RestMethod { param($Method, $Uri, $Headers, $ContentType, $Body, $TimeoutSec, $MaximumRedirection, [switch]$UseBasicParsing)
    $null = $fake.posts.Add([pscustomobject]@{ EntityId = "$Uri" -replace '^.*/'; Body = [Text.Encoding]::UTF8.GetString($Body) }) }
  # Ends each loop cycle, and the loop itself after the last fake read.
  function Start-Sleep { param($Seconds, $Milliseconds)
    if (-not $Seconds) { return }
    $null = $fake.cycles.Add(@($fake.posts)); $fake.posts.Clear()
    if ([FakeUpsTelemetry]::Reads.Count -eq 0) { throw 'end of the fake reads' } }
  try {
    $null = New-Item -ItemType Directory -Path $fakeDir
    $text = [IO.File]::ReadAllText($metricsScript).Replace('PcmUpsTelemetry', 'FakeUpsTelemetry').Replace("'PowercomUpsMetrics'", "'$([guid]::NewGuid())'")
    Assert (-not $text.Contains('PcmUpsTelemetry') -and -not $text.Contains("'PowercomUpsMetrics'")) 'the copy uses only the fakes'
    [IO.File]::WriteAllText($fakeScript, $text)
    ConvertTo-SecureString 'fake' -AsPlainText -Force | ConvertFrom-SecureString | Set-Content -LiteralPath $fakeToken
    $publish = @{ HomeAssistant = $true; Url = 'http://ha.example:8123'; TokenPath = $fakeToken }

    # Partial samples are readings: a lone zero, or a reply when every HID value failed.
    [FakeUpsTelemetry]::Reads.Enqueue((New-FakeSnapshot @{ Load = 0 }))
    $got = & $fakeScript
    Assert ($got.Load -eq 0 -and $null -ne $got.Load -and $null -eq $got.BatteryCharge) 'a single zero value is a reading'
    [FakeUpsTelemetry]::Reads.Enqueue((New-FakeSnapshot @{ ACPresent = 0 }))
    Assert ((& $fakeScript).Power -eq 'battery') 'a single zero flag is a reading'
    [FakeUpsTelemetry]::Block = $replyBytes
    [FakeUpsTelemetry]::Reads.Enqueue((New-FakeSnapshot -ReplyChannel))
    $got = & $fakeScript
    Assert ($got.Power -eq 'mains' -and $got.InputVoltage -eq 218 -and $got.Flags -eq '00001000') 'a reply alone is a reading'
    [FakeUpsTelemetry]::Block = $null

    # Loop mode. tests\fixtures\home-assistant-states.json names what two failed reads publish.
    foreach ($values in @{ Load = 11 }, @{}, @{}, @{ Load = 0 }, @{}) { [FakeUpsTelemetry]::Reads.Enqueue((New-FakeSnapshot $values)) }
    try { $null = & $fakeScript @publish -IntervalSeconds 10 } catch { if ($_.Exception.Message -ne 'end of the fake reads') { throw } }
    $counts = @($fake.cycles | ForEach-Object { $_.Count }) -join ' '
    $sent = @($fake.cycles[2] | ForEach-Object { ($_.Body | ConvertFrom-Json).state }) -join ' '
    Assert ($counts -eq '9 0 9 9 0') "one complete read failure publishes nothing: requests per cycle are $counts, the second failure sent $sent"
    $contract = Get-Content (Join-Path $fixtures 'home-assistant-states.json') -Raw | ConvertFrom-Json
    for ($i = 0; $i -lt 2; $i++) {
      $name = $contract.failed_reads[$i]
      $expected = if ($name) { @($contract.$name.PSObject.Properties | ForEach-Object { $_.Name + ($_.Value | ConvertTo-Json -Depth 5 -Compress) }) -join "`n" } else { '' }
      Assert ((@($fake.cycles[1 + $i] | ForEach-Object { $_.EntityId + $_.Body }) -join "`n") -ceq $expected) "failed read $($i + 1) publishes '$name'"
    }
    Assert ((($fake.cycles[3] | Where-Object { $_.EntityId -like '*_load' }).Body | ConvertFrom-Json).state -eq '0') 'a partial sample with a zero is published'
    $log = @(Get-Content -LiteralPath ([IO.Path]::ChangeExtension($fakeScript, '.log')) | ForEach-Object { $_.Substring(22) })
    Assert ($log.Count -eq 4 -and $log[1] -like 'ERROR: UPS: *Win32 error 31*' -and $log[2] -eq 'UPS readable again' -and $log[3] -eq $log[1]) "each failure is logged once: $($log -join ' | ')"

    # Single runs report the failure and publish nothing.
    $fake.posts.Clear()
    foreach ($run in @{}, $publish) {
      [FakeUpsTelemetry]::Reads.Enqueue((New-FakeSnapshot -ReplyChannel))
      $message = ''
      try { $null = & $fakeScript @run } catch { $message = $_.Exception.Message }
      Assert ($message -like '*Win32 error 31*' -and $fake.posts.Count -eq 0) "a complete read failure is an error, got '$message' and $($fake.posts.Count) requests"
    }
  } finally { Remove-Item -LiteralPath $fakeDir -Recurse -Force -ErrorAction SilentlyContinue }
}

# Home Assistant errors from a real Invoke-RestMethod against a loopback socket: a proxy's 502 with
# a multi-line HTML body, the same 502 again, and a redirect, which the publisher refuses.
$page = "<html>`r`n<head><title>502 Bad Gateway</title></head>`r`n<body>`r`n<center><h1>502 Bad Gateway</h1></center>`r`n" + ('<p>padding</p>' * 40) + "`r`n</body>`r`n</html>`r`n"
$badGateway = "HTTP/1.1 502 Bad Gateway`r`nContent-Type: text/html`r`nContent-Length: $($page.Length)`r`nConnection: close`r`n`r`n$page"
$redirect = "HTTP/1.1 302 Found`r`nLocation: http://127.0.0.1:9/elsewhere`r`nContent-Length: 0`r`nConnection: close`r`n`r`n"
$listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
$server = [powershell]::Create()
try {
  $listener.Start()
  $null = $server.AddScript({
    param($Listener, $Replies)
    foreach ($reply in $Replies) {
      $client = $Listener.AcceptTcpClient()
      try {
        $client.ReceiveTimeout = 5000
        $stream = $client.GetStream()
        $reader = New-Object IO.StreamReader($stream, [Text.Encoding]::ASCII)
        $length = 0; $continue = $false
        while ($line = $reader.ReadLine()) {
          if ($line -match '^Content-Length:\s*(\d+)') { $length = [int]$Matches[1] }
          if ($line -match '^Expect:\s*100-continue') { $continue = $true }
        }
        if ($continue) { $length = 0 }
        $buffer = New-Object char[] 4096
        while ($length -gt 0) { $n = $reader.Read($buffer, 0, [Math]::Min($length, 4096)); if ($n -le 0) { break }; $length -= $n }
        $bytes = [Text.Encoding]::ASCII.GetBytes($reply)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
        $client.Client.Shutdown([Net.Sockets.SocketShutdown]::Send)
      } finally { $client.Close() }
    }
  }).AddArgument($listener).AddArgument(@($badGateway, $badGateway, $redirect))
  $async = $server.BeginInvoke()
  $url = "http://127.0.0.1:$($listener.LocalEndpoint.Port)"
  $texts = foreach ($i in 1..3) {
    try { Send-HomeAssistantStates $url 'tkn' @($states[0]); throw "Check failed: request $i succeeded" }
    catch { if ($_.Exception.Message -like 'Check failed*') { throw }; Get-HomeAssistantErrorText $_ }
  }
  Assert ($texts[0] -match '\b502\b' -and $texts[0] -notmatch '[\r\n]' -and $texts[0].Length -le 300) "a 502 is logged on one line with its status code: $($texts[0])"
  Assert ($texts[0] -notmatch 'padding') "only the first line of the body is logged: $($texts[0])"
  Assert ($texts[0] -ceq $texts[1]) 'a repeated 502 gives the same text, so it is logged once'
  if ($PSVersionTable.PSEdition -eq 'Desktop') {
    Assert ($texts[2] -like '*maximum redirection count has been exceeded*-MaximumRedirection parameter.') "the redirect refusal is logged in full: $($texts[2])"
  } else {
    Assert ($texts[2] -match '302|redirect') "the redirect refusal is logged: $($texts[2])"
  }
  $null = $async.AsyncWaitHandle.WaitOne(10000)
} finally {
  $listener.Stop()
  $server.Dispose()
}

# Loop mode logs startup errors beside the script, because the scheduled task has no console.
# Runs a copy in a temporary folder with a dead URL and a temporary token path. Never reaches the loop.
$work = Join-Path $env:TEMP ('ups-startup-' + [guid]::NewGuid())
$null = New-Item -ItemType Directory -Path $work
$copy = Join-Path $work 'Get-UpsMetrics.ps1'
Copy-Item -LiteralPath $metricsScript -Destination $copy
$startLoop = {
  param([string]$TokenFile)
  $p = Start-Process powershell.exe -PassThru -WindowStyle Hidden -ArgumentList @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
    '-File', "`"$copy`"", '-HomeAssistant', '-IntervalSeconds', '10', '-Url', 'http://127.0.0.1:9', '-TokenPath', "`"$TokenFile`"")
  if (-not $p.WaitForExit(60000)) { $p.Kill(); throw 'Check failed: loop mode did not stop at startup' }
  $p.ExitCode
}
$mutex = $null
try {
  $code = & $startLoop (Join-Path $work 'missing.token')
  $log = Get-Content -LiteralPath (Join-Path $work 'Get-UpsMetrics.log') -Raw
  Assert ($code -eq 1 -and $log -match 'ERROR: startup: No Home Assistant token') "a missing token is logged (exit $code)"
  $tokenFile = Join-Path $work 'dummy.token'
  ConvertTo-SecureString 'dummy-token' -AsPlainText -Force | ConvertFrom-SecureString | Set-Content -LiteralPath $tokenFile
  $mutex = New-Object Threading.Mutex($false, 'PowercomUpsMetrics')
  $held = $false
  try { $held = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $held = $true }
  if ($held) {
    $code = & $startLoop $tokenFile
    $log = Get-Content -LiteralPath (Join-Path $work 'Get-UpsMetrics.log') -Raw
    Assert ($code -eq 1 -and $log -match 'ERROR: startup: Another metrics publisher is running') "a second loop is logged (exit $code)"
    Assert ($log -notmatch 'metrics started') 'neither run reached the loop'
  } else {
    # A real publisher runs in this session. Leave it alone.
    $mutex.Dispose(); $mutex = $null
    Write-Warning 'Skipped the second-instance check: a metrics publisher is running in this session.'
  }
} finally {
  if ($mutex) { try { $mutex.ReleaseMutex() } catch { }; $mutex.Dispose() }
  Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

# Parameter rules are enforced before any device access.
foreach ($case in @(@{ Preview = $true }, @{ IntervalSeconds = 30 }, @{ HomeAssistant = $true; RemoveStates = $true; IntervalSeconds = 30 }, @{ TokenPath = 'x' })) {
  $refused = $false
  try { $null = & $metricsScript @case } catch { $refused = $true }
  Assert $refused "parameters $($case.Keys -join ', ') must be refused"
}
$conflict = $false
try { & $metricsScript -SaveToken -ProductId '0005' } catch [Management.Automation.ParameterBindingException] { $conflict = $true }
Assert $conflict '-SaveToken does not accept a product ID'

# Launchers refuse unknown arguments without starting PowerShell.
$cscript = Join-Path $env:SystemRoot 'System32\cscript.exe'
if (Test-Path -LiteralPath $cscript) {
  foreach ($vbs in 'Get-UpsMetrics.vbs', 'Mute-UpsBeeper.vbs') {
    & $cscript //nologo (Join-Path $root $vbs) -Enable2 | Out-Null
    Assert ($LASTEXITCODE -eq 2) "$vbs must refuse unknown arguments"
  }
  & $cscript //nologo (Join-Path $root 'Get-UpsMetrics.vbs') -IntervalSeconds | Out-Null
  Assert ($LASTEXITCODE -eq 2) 'a missing number is refused'
  foreach ($bad in '1e3', '&H10', '1,5', '12345', '-5', '3.5') {
    & $cscript //nologo (Join-Path $root 'Get-UpsMetrics.vbs') -IntervalSeconds $bad | Out-Null
    Assert ($LASTEXITCODE -eq 2) "interval '$bad' is refused"
  }
  # GitHub Actions propagates the most recent native exit code. All three
  # rejected launches returned the expected 2, so consume that result here.
  $global:LASTEXITCODE = 0
}

# Scheduled tasks, with the ScheduledTasks cmdlets replaced by recorders. Refuses to run if any real cmdlet is still visible.
$tasks = @{ registered = $null; unregistered = $null }
function New-ScheduledTaskAction { param($Execute, $Argument) [pscustomobject]@{ Execute = $Execute; Arguments = $Argument } }
function New-ScheduledTaskTrigger { 'trigger' }
function New-ScheduledTaskSettingsSet { 'settings' }
function Register-ScheduledTask { param($TaskName, $Action, $Trigger, $User, $Settings) $tasks.registered = [pscustomobject]@{ Name = $TaskName; Action = $Action } }
function Get-ScheduledTask { param($TaskName, $TaskPath) [pscustomobject]@{ Actions = $tasks.registered.Action; State = 'Ready'; Name = $TaskName } }
function Stop-ScheduledTask { param($InputObject) throw 'unexpected stop' }
function Unregister-ScheduledTask { param($InputObject, [switch]$Confirm) $tasks.unregistered = $InputObject.Name }
$mocked = 'New-ScheduledTaskAction', 'New-ScheduledTaskTrigger', 'New-ScheduledTaskSettingsSet', 'Register-ScheduledTask', 'Get-ScheduledTask', 'Stop-ScheduledTask', 'Unregister-ScheduledTask'
foreach ($n in $mocked) { $c = Get-Command $n; if ($c.CommandType -ne 'Function' -or $c.ModuleName) { throw "Refusing to run task checks: $n is not replaced." } }
$taskScript = Join-Path $root 'Set-WatchTask.ps1'
& $taskScript -PollSeconds 15 -MaxLogMB 10
$launcher = Join-Path $root 'Mute-UpsBeeper.vbs'
Assert ($tasks.registered.Name -eq 'Powercom UPS beeper watch' -and $tasks.registered.Action.Arguments -eq "//B //Nologo `"$launcher`" -Watch -PollSeconds 15 -MaxLogMB 10") 'beeper task arguments are unchanged'
& $taskScript -Remove
Assert ($tasks.unregistered -eq 'Powercom UPS beeper watch') 'beeper task removal'
& $taskScript -Metrics -IntervalSeconds 60 3>$null
$launcher = Join-Path $root 'Get-UpsMetrics.vbs'
Assert ($tasks.registered.Name -eq 'Powercom UPS metrics' -and $tasks.registered.Action.Arguments -eq "//B //Nologo `"$launcher`" -HomeAssistant -IntervalSeconds 60 -MaxLogMB 5") 'metrics task arguments'
& $taskScript -Metrics -Remove
Assert ($tasks.unregistered -eq 'Powercom UPS metrics') 'metrics task removal'
$tasks.registered.Action.Execute = 'another-host.exe'
$tasks.unregistered = $null
$refused = $false
try { & $taskScript -Metrics -Remove } catch { $refused = $true }
Assert ($refused -and -not $tasks.unregistered) 'never unregister a task with another executable'
$refused = $false
try { & $taskScript -Metrics -PollSeconds 5 } catch { $refused = $true }
Assert $refused '-PollSeconds is refused with -Metrics'
$refused = $false
try { & $taskScript -IntervalSeconds 60 } catch { $refused = $true }
Assert $refused '-IntervalSeconds requires -Metrics'
foreach ($n in $mocked) { Remove-Item "function:$n" }

'Metrics checks passed'
