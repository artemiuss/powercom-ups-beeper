$ErrorActionPreference = 'Stop'
$script = Join-Path (Split-Path $PSScriptRoot) 'Mute-UpsBeeper.ps1'
$errors = $null
$tree = [Management.Automation.Language.Parser]::ParseFile($script, [ref]$null, [ref]$errors)
if ($errors) { throw $errors[0] }
$code = $tree.Find({param($n) $n -is [Management.Automation.Language.StringConstantExpressionAst] -and $n.Value.Contains('class PcmUpsBeeper')}, $true)
if (-not ('PcmUpsBeeper' -as [type])) { Add-Type -TypeDefinition $code.Value }
$function = $tree.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Find-UpsPath'}, $true)
. ([scriptblock]::Create($function.Extent.Text))
function Get-PnpDevice { $devices }
function Start-Sleep {}
$devices = @([pscustomobject]@{ InstanceId = 'HID\VID_0D9F&PID_0005\1' })
if (Find-UpsPath) { throw 'Wrong PID accepted' }
$devices += [pscustomobject]@{ InstanceId = 'HID\VID_0D9F&PID_0004\2' }
if ((Find-UpsPath) -notlike '*PID_0004#2#*') { throw 'Expected exact match' }
$devices += [pscustomobject]@{ InstanceId = 'HID\VID_0D9F&PID_0004\3' }
try { Find-UpsPath; throw 'Ambiguous selection' }
catch { if ($_.Exception.Message -notlike 'Multiple matching*') { throw } }
foreach ($name in 'Get-StateName','Get-PowerSource') {
    $f = $tree.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name}, $true)
    . ([scriptblock]::Create($f.Extent.Text))
}
foreach ($case in @{'2'='enabled'; '3'='muted'; '4'='unknown(4)'}.GetEnumerator()) {
    if ((Get-StateName $case.Key) -ne $case.Value) { throw "Wrong state for $($case.Key)" }
}
foreach ($case in @{'00001000'='mains'; '10001001'='battery'; '?'='unknown'; '1'='unknown'; '00002abc'='unknown'}.GetEnumerator()) {
    if ((Get-PowerSource $case.Key) -ne $case.Value) { throw "Wrong source for $($case.Key)" }
}

if ((Find-UpsPath -PidHex '0005') -notlike '*PID_0005#1#*') { throw 'Read-only PID selection failed' }
$conflict = $false
try { & $script -ProductId '0005' -Enable }
catch [Management.Automation.ParameterBindingException] { $conflict = $true }
if (!$conflict) { throw 'Alternate PID must reject writes.' }
$logger = $tree.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Log'}, $true)
. ([scriptblock]::Create($logger.Extent.Text))
$MaxLogMB = 1
$logFile = Join-Path $env:TEMP ("ups-" + [guid]::NewGuid() + ".log")
try {
    [IO.File]::WriteAllText($logFile, ('a' * 1MB))
    Log 'rotation test' | Out-Null
    if (!(Test-Path "$logFile.1") -or (Get-Item $logFile).Length -gt 1024) { throw 'Rotation failed' }
} finally {
    Remove-Item -LiteralPath $logFile,"$logFile.1" -Force -ErrorAction SilentlyContinue
}

# Status replies, through a copy of the script with a fake HID class and its own mutex name.
# The copy never compiles the real class, so it cannot open a device or meet a running watcher.
Add-Type @"
using System;
using System.Collections.Generic;
public static class FakeUpsBeeper {
  // One beeper value per Read and the reply buffer to serve after it. Each entry of the buffer is
  // one pass over reports 0xA0..0xA6, the last one repeats, and null fails the read.
  public static Queue<uint> Beepers = new Queue<uint>();
  public static Queue<byte[][]> Replies = new Queue<byte[][]>();
  public static int Toggles;
  static byte[][] passes;
  static int pass;
  public static void Serve(byte[][] buffer) { passes = buffer; pass = -1; }
  public static uint Read(string path) { Serve(Replies.Dequeue()); return Beepers.Dequeue(); }
  public static void Toggle(string path) { Toggles++; }
  public static byte[] Raw(string path, byte rid) {
    if (rid == 0xA0) pass++;
    byte[] source = passes[Math.Min(pass, passes.Length - 1)];
    if (source == null) throw new Exception("HidD_GetFeature failed, Win32 error 31");
    byte[] b = new byte[8];
    b[0] = rid;
    Array.Copy(source, (rid - 0xA0) * 7, b, 1, 7);
    return b;
  }
}
"@
& {
    $fakeDir = Join-Path $env:TEMP ('ups-fake-' + [guid]::NewGuid())
    $fakeScript = Join-Path $fakeDir 'Mute-UpsBeeper.ps1'
    [FakeUpsBeeper]::Beepers.Clear(); [FakeUpsBeeper]::Replies.Clear(); [FakeUpsBeeper]::Toggles = 0
    function Get-PnpDevice { [pscustomobject]@{ InstanceId = 'HID\VID_0D9F&PID_0004\FAKE' } }
    function Start-Sleep { param($Seconds, $Milliseconds) if ($Seconds -and [FakeUpsBeeper]::Beepers.Count -eq 0) { throw 'end of the fake polls' } }
    try {
        $null = New-Item -ItemType Directory -Path $fakeDir
        $text = [IO.File]::ReadAllText($script).Replace('PcmUpsBeeper', 'FakeUpsBeeper').Replace("'PowercomUpsBeeper-0D9F-0004'", "'$([guid]::NewGuid())'")
        if ($text.Contains('PcmUpsBeeper') -or $text.Contains("'PowercomUpsBeeper-0D9F-0004'")) { throw 'The copy must use only the fakes' }
        [IO.File]::WriteAllText($fakeScript, $text)
        $f = $tree.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-UpsFlags'}, $true)
        . ([scriptblock]::Create($f.Extent.Text.Replace('PcmUpsBeeper', 'FakeUpsBeeper')))

        # Captured buffers: only a complete Q1 or DQ1 status gives flags. The last seven bytes of each are 0xA0 read again.
        $replies = @{ failed = [byte[][]]@(, $null) }
        $wrong = @()
        foreach ($line in Get-Content (Join-Path $PSScriptRoot 'fixtures\0d9f-0004-reply-buffers.txt')) {
            if ($line -match '^\s*(#|$)') { continue }
            $kind, $hex, $label = -split ($line -replace '#.*$', '')
            $bytes = [byte[]]@(for ($i = 0; $i -lt $hex.Length; $i += 2) { [Convert]::ToByte($hex.Substring($i, 2), 16) })
            $replies[$label] = [byte[][]]@($bytes[0..48], ($bytes[49..55] + $bytes[7..48]))
            $expected = if ($kind -in 'status','dq1') { if ($label -eq 'beeper-on') { '00001001 mains' } else { '00001000 mains' } } else { '? unknown' }
            [FakeUpsBeeper]::Serve($replies[$label])
            $flags = Get-UpsFlags 'fake'
            $got = "$flags $(Get-PowerSource $flags)"
            if ($got -ne $expected) { $wrong += "$label gives '$got', expected '$expected'" }
        }
        if ($wrong) { throw "Wrong flags: $($wrong -join '; ')" }
        # On battery (no capture exists): the same Q1 reply with the utility-fail flag set.
        $outage = [byte[]]$replies['status'][0].Clone()
        $outage[39] = [byte][char]'1'
        $replies['battery'] = [byte[][]]@(, $outage)
        # Two complete replies that differ only in the last flag, mixed by an update between the passes.
        $changed = [byte[]]$replies['status'][0].Clone()
        $changed[46] = [byte][char]'1'
        $replies['changed'] = [byte[][]]@($replies['status'][0], $changed)
        foreach ($case in @{ battery = '10001000'; changed = '?'; failed = '?' }.GetEnumerator()) {
            [FakeUpsBeeper]::Serve($replies[$case.Key])
            $flags = Get-UpsFlags 'fake'
            if ($flags -ne $case.Value) { throw "Reply '$($case.Key)' gives flags $flags" }
        }

        # Detailed status waits for the next status reply, because the buffer also holds other replies.
        $replies['waiting'] = [byte[][]]@($replies['idle'] + $replies['rating'] + $replies['failed'] + $replies['p31'] + $replies['battery'])
        foreach ($case in @(@('battery', 'battery 10001000'), @('waiting', 'battery 10001000'), @('idle', 'unknown ?'))) {
            [FakeUpsBeeper]::Beepers.Enqueue(3)
            [FakeUpsBeeper]::Replies.Enqueue($replies[$case[0]])
            $got = & $fakeScript -Status -Detailed
            if ("$($got.Power) $($got.Flags)" -ne $case[1] -or $got.Beeper -ne 'muted') { throw "Detailed status for '$($case[0])' is $got" }
        }

        # Watch mode: other replies between two status replies add no log lines and never delay or repeat a mute.
        $polls = @(@(3, 'status'), @(3, 'idle'), @(3, 'rating'), @(3, 'status'), @(3, 'battery'), @(2, 'idle'), @(2, 'p13'), @(3, 'battery')) +
            @(1..15 | ForEach-Object { , @(3, 'idle') }) + @(, @(3, 'battery'))
        foreach ($poll in $polls) { [FakeUpsBeeper]::Beepers.Enqueue($poll[0]); [FakeUpsBeeper]::Replies.Enqueue($replies[$poll[1]]) }
        try { $null = & $fakeScript -Watch } catch { if ($_.Exception.Message -ne 'end of the fake polls') { throw } }
        $expected = 'watch started',
            'state: beeper=muted flags=00001000 power=mains',
            'state: beeper=muted flags=10001000 power=battery',
            'state: beeper=enabled flags=? power=unknown',
            '  beeper was enabled -> mute sent',
            'state: beeper=muted flags=10001000 power=battery',
            'state: beeper=muted flags=? power=unknown',
            'state: beeper=muted flags=10001000 power=battery'
        $log = @(Get-Content -LiteralPath ([IO.Path]::ChangeExtension($fakeScript, '.log')) | ForEach-Object { $_.Substring(22) })
        if (($log -join "`n") -cne ($expected -join "`n")) { throw "Wrong watch log:`n$($log -join "`n")" }
        if ([FakeUpsBeeper]::Toggles -ne 1) { throw "Expected one mute, got $([FakeUpsBeeper]::Toggles)" }
    } finally { Remove-Item -LiteralPath $fakeDir -Recurse -Force -ErrorAction SilentlyContinue }
}

& (Join-Path $PSScriptRoot 'metrics.ps1')
'Powercom checks passed'
