@echo off
rem Signs a Claude Code login in again, in an Edge InPrivate window, as the "sign-ins due" push
rem says (powershell/sign-in-check.ps1). A private window holds no claude.ai session, so the
rem sign-in reaches the page that asks which account, and does not land on the chat start page.
rem
rem   claude-sign-in                        the login in ~/.claude
rem   claude-sign-in <n|email>              claude-swap's account n (cswap login n --browser)
rem   claude-sign-in --config-dir <folder>  the login in another Claude config folder
rem
rem Claude Code's and claude-swap's native installs in ~\.local\bin come first on PATH, for cswap's
rem own call to claude too: an npm claude earlier on PATH may be an older one.
setlocal
set "USAGE="
set "BROWSER=%~dp0open-inprivate.cmd"
set "PATH=%USERPROFILE%\.local\bin;%PATH%"
if "%~1"=="" (
    claude auth login
) else if /i "%~1"=="--config-dir" (
    if "%~2"=="" (
        echo usage: claude-sign-in [n ^| email ^| --config-dir folder] 1>&2
        set "USAGE=1"
    ) else (
        set "CLAUDE_CONFIG_DIR=%~2"
        claude auth login
    )
) else (
    cswap login %1 --browser
)
if defined USAGE exit /b 2
exit /b %ERRORLEVEL%
