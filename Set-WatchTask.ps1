[CmdletBinding(SupportsShouldProcess)]
param([switch]$Remove)

$ErrorActionPreference = 'Stop'
$name = 'Powercom UPS beeper watch'
$launcher = Join-Path $PSScriptRoot 'Mute-UpsBeeper.vbs'
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
if ($Remove) {
    $task = Get-ScheduledTask -TaskName $name -TaskPath '\'
    if ($task.Actions.Arguments -ne ('//B //Nologo "{0}" -Watch' -f $launcher)) {
        throw 'The existing task has a different launcher.'
    }
    if ($PSCmdlet.ShouldProcess($name, 'Stop and unregister')) {
        if ($task.State -eq 'Running') { Stop-ScheduledTask -InputObject $task }
        Unregister-ScheduledTask -InputObject $task -Confirm:$false
    }
    return
}
if (-not (Test-Path -LiteralPath $launcher)) { throw 'Missing VBS launcher.' }
$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\wscript.exe" -Argument ('//B //Nologo "{0}" -Watch' -f $launcher)
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
if ($PSCmdlet.ShouldProcess($name, 'Register at next logon')) {
    Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -User $user -Settings $settings
}
