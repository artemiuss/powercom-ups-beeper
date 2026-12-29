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

& (Join-Path $PSScriptRoot 'metrics.ps1')
'Powercom checks passed'
