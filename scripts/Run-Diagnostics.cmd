@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Collect-PCManagerDiagnostics.ps1" -OutputDirectory "%~dp0Reports\Run-%RANDOM%-%RANDOM%"
if errorlevel 1 (
    echo Diagnostic collection failed. Keep the error above for troubleshooting.
) else (
    echo Collection finished. Review report.json and report.txt before sharing.
)
pause
endlocal
