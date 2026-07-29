Option Explicit

Dim shell
Dim fileSystem
Dim scriptPath
Dim command

Set shell = CreateObject("WScript.Shell")
Set fileSystem = CreateObject("Scripting.FileSystemObject")
scriptPath = fileSystem.BuildPath(fileSystem.GetParentFolderName(WScript.ScriptFullName), "NiagaraSwitch.ps1")

If Not fileSystem.FileExists(scriptPath) Then
  MsgBox "Non trovo " & scriptPath & ".", vbExclamation, "Niagara Switch"
  WScript.Quit 1
End If

command = "powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File " & Chr(34) & scriptPath & Chr(34)
shell.Run command, 0, False
