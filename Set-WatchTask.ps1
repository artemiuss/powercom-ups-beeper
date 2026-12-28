[CmdletBinding(SupportsShouldProcess)]
param([switch]$Remove, [ValidateRange(2,3600)][int]$PollSeconds = 5, [ValidateRange(1,256)][int]$MaxLogMB = 5)

$ErrorActionPreference = 'Stop'
$name = 'Powercom UPS beeper watch'
$launcher = Join-Path $PSScriptRoot 'Mute-UpsBeeper.vbs'
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$base = '//B //Nologo "{0}" -Watch' -f $launcher
if ($Remove) {
    $task = Get-ScheduledTask -TaskName $name -TaskPath '\'
    if (@($task.Actions).Count -ne 1 -or $task.Actions.Arguments -notmatch ('^' + [regex]::Escape($base) + '( -PollSeconds [0-9]+ -MaxLogMB [0-9]+)?$')) {
        throw 'The existing task has a different launcher.'
    }
    if ($PSCmdlet.ShouldProcess($name, 'Stop and unregister')) {
        if ($task.State -eq 'Running') { Stop-ScheduledTask -InputObject $task }
        Unregister-ScheduledTask -InputObject $task -Confirm:$false
    }
    return
}
if (-not (Test-Path -LiteralPath $launcher)) { throw 'Missing VBS launcher.' }
$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\wscript.exe" -Argument "$base -PollSeconds $PollSeconds -MaxLogMB $MaxLogMB"
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
if ($PSCmdlet.ShouldProcess($name, 'Register at next logon')) {
    Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -User $user -Settings $settings
}
