# Makes "Iniciar ATRIO" open when you log in to Windows. To undo it, delete "Iniciar ATRIO" from shell:startup.
$exe = Join-Path $PSScriptRoot 'Iniciar ATRIO.exe'
$lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'Iniciar ATRIO.lnk'
$w = New-Object -ComObject WScript.Shell
$s = $w.CreateShortcut($lnk); $s.TargetPath = $exe; $s.Arguments = '--login'; $s.WorkingDirectory = $PSScriptRoot; $s.IconLocation = "$exe,0"; $s.Description = 'Arranca y vigila lo que necesita ATRIO'; $s.Save()
$c = $w.CreateShortcut($lnk); "startup entry: $(Test-Path $lnk) -> $($c.TargetPath) $($c.Arguments)"
Get-ChildItem ([Environment]::GetFolderPath('Startup')) -Filter *.lnk | ForEach-Object { "in startup: $($_.Name)" }
