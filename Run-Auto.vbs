' Launch GameMode.ps1 -Auto with no visible window.
' Used by the scheduled task so it does not flash a console window every minute.
' Window style 0 = hidden. wscript.exe is a GUI-subsystem host, so no conhost appears at all.
Option Explicit

Dim shell, fso, baseDir, cmdLine

Set shell = CreateObject("WScript.Shell")
Set fso   = CreateObject("Scripting.FileSystemObject")

baseDir = fso.GetParentFolderName(WScript.ScriptFullName)
cmdLine = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File """ _
          & baseDir & "\GameMode.ps1"" -Auto"

' 0 = hidden window, False = do not wait for it to finish
shell.Run cmdLine, 0, False
