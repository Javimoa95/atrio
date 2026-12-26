@echo off
rem ATRIO HUB: se reinicia solo si se cierra por un error. "Apagar" en el hub crea .stop y lo para del todo.
rem Si el hub ya esta en marcha (otro bucle lo controla), este bucle se va sin hacer nada.
cd /d "%~dp0"
netstat -ano -p tcp | findstr /r /c:"127\.0\.0\.1:18800 .*LISTENING" >nul && exit /b 0
if exist .stop del .stop
set "BUN=%APPDATA%\npm\node_modules\bun\bin\bun.exe"
if /i "%~1"=="noopen" ("%BUN%" hub-server.ts) else ("%BUN%" hub-server.ts --open)
:loop
if exist .stop goto end
ping -n 6 127.0.0.1 >nul
if exist .stop goto end
netstat -ano -p tcp | findstr /r /c:"127\.0\.0\.1:18800 .*LISTENING" >nul && exit /b 0
"%BUN%" hub-server.ts
goto loop
:end
del .stop 2>nul
