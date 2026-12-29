' Run Get-UpsMetrics.ps1 with no visible window, like Mute-UpsBeeper.vbs.
' Only these arguments are passed through, e.g.:
'   wscript.exe Get-UpsMetrics.vbs -HomeAssistant -IntervalSeconds 30 -MaxLogMB 5
Option Explicit
Dim shell, command, rc, i
Dim scriptPath, fso, digits
' One to four digits only. IsNumeric also accepts 1e3, &H10 and 1,5.
Set digits = New RegExp
digits.Pattern = "^[0-9]{1,4}$"
Set fso = CreateObject("Scripting.FileSystemObject")
scriptPath = fso.BuildPath(fso.GetParentFolderName(WScript.ScriptFullName), "Get-UpsMetrics.ps1")
Set shell = CreateObject("WScript.Shell")
command = "powershell.exe -NoLogo -NoProfile -NonInteractive " & _
          "-ExecutionPolicy Bypass -File " & _
          Chr(34) & scriptPath & Chr(34)
For i = 0 To WScript.Arguments.Count - 1
  Select Case LCase(WScript.Arguments(i))
    Case "-homeassistant"
      command = command & " " & WScript.Arguments(i)
    Case "-intervalseconds", "-maxlogmb"
      If i + 1 >= WScript.Arguments.Count Then WScript.Quit 2
      If Not digits.Test(WScript.Arguments(i + 1)) Then WScript.Quit 2
      command = command & " " & WScript.Arguments(i) & " " & CStr(CLng(WScript.Arguments(i + 1)))
      i = i + 1
    Case Else
      WScript.Quit 2
  End Select
Next
rc = shell.Run(command, 0, True)
WScript.Quit rc
