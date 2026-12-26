' Abre Atrio: la app de Windows si existe (ella arranca el hub), si no el hub en Chrome como antes.
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
appExe = fso.GetParentFolderName(dir) & "\app\dist\Atrio-win32-x64\Atrio.exe"
If fso.FileExists(appExe) Then
  sh.Run """" & appExe & """", 1, False
  WScript.Quit
End If
Set http = CreateObject("MSXML2.XMLHTTP")
On Error Resume Next
http.Open "GET", "http://localhost:18800/", False
http.Send
running = (Err.Number = 0 And http.Status = 200)
On Error GoTo 0
If running Then
  sh.Run """C:\Program Files\Google\Chrome\Application\chrome.exe"" ""--user-data-dir=" & dir & "\chrome-profile"" --no-first-run --no-default-browser-check --app=http://localhost:18800/ --start-fullscreen", 1, False
Else
  sh.Run "cmd /c """ & dir & "\run-hub.cmd""", 0, False
End If