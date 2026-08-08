' Silent wrapper invoked by the .jnlp file association.
' Its only job is to start Launch-JNLP.ps1 without flashing a console window.
Option Explicit
Dim sh, fso, base, cmd, i
Set sh  = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")

base = fso.GetParentFolderName(WScript.ScriptFullName)
cmd  = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File """ & base & "\Launch-JNLP.ps1"""

For i = 0 To WScript.Arguments.Count - 1
    cmd = cmd & " """ & WScript.Arguments(i) & """"
Next

' 0 = hidden window, False = do not wait for it to finish
sh.Run cmd, 0, False
