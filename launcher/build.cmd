@echo off
rem Crea "Iniciar ATRIO.exe" con el compilador que trae Windows.
cd /d "%~dp0"
"%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /codepage:65001 /target:winexe /optimize+ /win32icon:..\app\icon.ico /r:System.Web.Extensions.dll /r:System.ServiceProcess.dll /out:"Iniciar ATRIO.exe" IniciarOrigen.cs
