Option Explicit
' start-nginx.vbs - autostart nginx at logon (hidden window, no console)
' Generated from start-nginx.template.vbs by setup.ps1 (Windows)
'
' Why -p matters:
'   nginx for Windows resolves conf/nginx.conf and logs/ against the
'   CURRENT WORKING DIRECTORY. A Startup-folder script runs with CWD =
'   the Startup folder, so pass "-p <prefix>" explicitly.

Dim fso, sh, exePath, prefix, logPath, i, ok

exePath = "{{NGINX_EXE}}"
prefix  = "{{NGINX_PREFIX}}"
logPath = "{{LOG_PATH}}"

Set fso = CreateObject("Scripting.FileSystemObject")
Set sh  = CreateObject("WScript.Shell")

ok = False
For i = 1 To 30
    If fso.FileExists(exePath) Then
        ok = True
        Exit For
    End If
    WScript.Sleep 1000
Next

If Not ok Then
    Log "FAIL: nginx.exe not found after 30s -> " & exePath
    WScript.Quit 1
End If

On Error Resume Next
sh.CurrentDirectory = "{{NGINX_DIR}}"
If Err.Number <> 0 Then
    Log "WARN: CurrentDirectory not set: " & Err.Description
    Err.Clear
End If

sh.Run """" & exePath & """ -p """ & prefix & """ -c ""conf/preview.nginx.conf""", 0, False
If Err.Number <> 0 Then
    Log "FAIL: spawn error: " & Err.Description
    WScript.Quit 1
End If

Log "launched: " & exePath & " -p " & prefix
WScript.Quit 0

Sub Log(msg)
    Dim ts
    On Error Resume Next
    Set ts = fso.OpenTextFile(logPath, 8, True)
    If Err.Number = 0 Then
        ts.WriteLine FormatDateTime(Now, 0) & "  " & msg
        ts.Close
    End If
End Sub
