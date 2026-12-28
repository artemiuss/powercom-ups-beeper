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
'Powercom checks passed'
