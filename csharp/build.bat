@echo off
cd /d "%~dp0"
if exist "..\tools\handle64.exe" copy /Y "..\tools\handle64.exe" "handle64.exe" >nul
"C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /codepage:65001 /win32manifest:app.manifest /r:System.dll /r:System.Core.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll /r:System.ServiceProcess.dll /out:ShaderCacheMover.exe ShaderCacheMover.cs
if errorlevel 1 (
    echo BUILD FAILED
) else (
    echo BUILD OK
    dir /b ShaderCacheMover.exe
)
pause
