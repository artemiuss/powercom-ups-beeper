[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$Remove,
    [ValidateRange(2,3600)][int]$PollSeconds = 5,
    [ValidateRange(1,256)][int]$MaxLogMB = 5,
    [switch]$Metrics,
    [ValidateRange(10,3600)][int]$IntervalSeconds = 30
)

$ErrorActionPreference = 'Stop'
if ($Metrics) {
    if ($PSBoundParameters.ContainsKey('PollSeconds')) { throw 'Use -IntervalSeconds with -Metrics.' }
    $name = 'Powercom UPS metrics'
    $launcher = Join-Path $PSScriptRoot 'Get-UpsMetrics.vbs'
    $base = '//B //Nologo "{0}" -HomeAssistant' -f $launcher
    $options = " -IntervalSeconds $IntervalSeconds -MaxLogMB $MaxLogMB"
    $optionPattern = '( -IntervalSeconds [0-9]+ -MaxLogMB [0-9]+)?'
} else {
    if ($PSBoundParameters.ContainsKey('IntervalSeconds')) { throw 'Use -IntervalSeconds with -Metrics.' }
    $name = 'Powercom UPS beeper watch'
    $launcher = Join-Path $PSScriptRoot 'Mute-UpsBeeper.vbs'
    $base = '//B //Nologo "{0}" -Watch' -f $launcher
    $options = " -PollSeconds $PollSeconds -MaxLogMB $MaxLogMB"
    $optionPattern = '( -PollSeconds [0-9]+ -MaxLogMB [0-9]+)?'
}
$hostExe = "$env:SystemRoot\System32\wscript.exe"
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
if ($Remove) {
    $task = Get-ScheduledTask -TaskName $name -TaskPath '\'
    if (@($task.Actions).Count -ne 1 -or $task.Actions.Execute -ne $hostExe -or $task.Actions.Arguments -notmatch ('^' + [regex]::Escape($base) + $optionPattern + '$')) {
        throw 'The existing task has a different launcher.'
    }
    if ($PSCmdlet.ShouldProcess($name, 'Stop and unregister')) {
        if ($task.State -eq 'Running') { Stop-ScheduledTask -InputObject $task }
        Unregister-ScheduledTask -InputObject $task -Confirm:$false
    }
    return
}
if (-not (Test-Path -LiteralPath $launcher)) { throw 'Missing VBS launcher.' }
if ($Metrics -and -not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Get-UpsMetrics.local.json'))) {
    Write-Warning 'Create Get-UpsMetrics.local.json beside the scripts and run .\Get-UpsMetrics.ps1 -SaveToken before the task starts.'
}
$action = New-ScheduledTaskAction -Execute $hostExe -Argument "$base$options"
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
if ($PSCmdlet.ShouldProcess($name, 'Register at next logon')) {
    Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -User $user -Settings $settings
}
