' Arranca el bucle del hub sin ventana (los programas que lanza comparten esa consola oculta).
Set sh = CreateObject("WScript.Shell")
dir = CreateObject("Scripting.FileSystemObject").GetParentFolderName(WScript.ScriptFullName)
sh.Run "cmd /c """ & dir & "\run-hub.cmd"" noopen", 0, False
