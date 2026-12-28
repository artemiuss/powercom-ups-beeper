' Run Mute-UpsBeeper.ps1 with no visible window.
' wscript.exe has no console, and Run(..., 0, True) starts PowerShell hidden and
' waits for it; the exit code is propagated so the task's LastTaskResult is meaningful.
' Arguments are passed through, e.g.: wscript.exe Mute-UpsBeeper.vbs -Watch
Option Explicit
Dim shell, command, rc, i
Dim scriptPath, fso
Set fso = CreateObject("Scripting.FileSystemObject")
scriptPath = fso.BuildPath(fso.GetParentFolderName(WScript.ScriptFullName), "Mute-UpsBeeper.ps1")
Set shell = CreateObject("WScript.Shell")
command = "powershell.exe -NoLogo -NoProfile -NonInteractive " & _
          "-ExecutionPolicy Bypass -File " & _
          Chr(34) & scriptPath & Chr(34)
For i = 0 To WScript.Arguments.Count - 1
  Select Case LCase(WScript.Arguments(i))
    Case "-watch", "-status", "-enable"
      command = command & " " & WScript.Arguments(i)
    Case "-pollseconds", "-maxlogmb"
      If i + 1 >= WScript.Arguments.Count Then WScript.Quit 2
      If Not IsNumeric(WScript.Arguments(i + 1)) Then WScript.Quit 2
      command = command & " " & WScript.Arguments(i) & " " & CStr(CLng(WScript.Arguments(i + 1)))
      i = i + 1
    Case Else
      WScript.Quit 2
  End Select
Next
rc = shell.Run(command, 0, True)
WScript.Quit rc
