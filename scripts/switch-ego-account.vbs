Option Explicit
Dim fso, shell, scriptDir, psScript, accountArg, cmd
Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
psScript = scriptDir & "\switch-ego-account.ps1"
accountArg = "toggle"
If WScript.Arguments.Count >= 1 Then
    accountArg = WScript.Arguments(0)
End If
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & psScript & """ -Account " & accountArg & " -NotifyOnBlock"
shell.Run cmd, 0, False
