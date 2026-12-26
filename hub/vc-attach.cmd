@echo off
rem Termius key lands here: opens VisionClaude's tmux screen (nothing else). Logs to data\ssh-vc.log
set LOG=%~dp0data\ssh-vc.log
echo %date% %time% start user=%USERNAME% >> "%LOG%"
wsl.exe -e bash -lc "tmux attach -t visionclaude" 2>> "%LOG%"
echo %date% %time% exit %errorlevel% >> "%LOG%"
echo.
echo No se pudo abrir VisionClaude (mira hub\data\ssh-vc.log en el PC).
ping -n 8 127.0.0.1 >nul
