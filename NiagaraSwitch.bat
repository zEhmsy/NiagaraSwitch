@echo off
setlocal

set "SCRIPT=%~dp0NiagaraSwitch.ps1"
set "LAUNCHER=%~dp0NiagaraSwitch.vbs"

if not exist "%SCRIPT%" (
  goto :MissingScript
)

if exist "%LAUNCHER%" (
  start "" /b "%SystemRoot%\System32\wscript.exe" "%LAUNCHER%"
  exit /b 0
)

:ConsoleFallback
cls
echo.
echo      GGGGGG   TTTTTTT
echo     GG          TTT
echo     GG  GGGG    TTT
echo     GG    GG    TTT
echo      GGGGGG     TTT
echo.
echo     Niagara Switch
echo     Gestore rapido dei daemon Niagara
echo.
echo     Non chiudere questa finestra finche non hai finito di usare il tool.
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%SCRIPT%"
exit /b %errorlevel%

:MissingScript
cls
echo.
echo      GGGGGG   TTTTTTT
echo     GG          TTT
echo     GG  GGGG    TTT
echo     GG    GG    TTT
echo      GGGGGG     TTT
echo.
echo     Niagara Switch
echo     Gestore rapido dei daemon Niagara
echo.
echo     Non trovo "%SCRIPT%".
echo     Non chiudere questa finestra finche non hai verificato il problema.
echo.
pause
exit /b 1
