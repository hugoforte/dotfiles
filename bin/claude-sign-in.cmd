@echo off
rem Signs a Claude Code login in again, in an Edge InPrivate window, as the "sign-ins due" push
rem says (powershell/sign-in-check.ps1). A private window holds no claude.ai session, so the
rem sign-in reaches the page that asks which account, and does not land on the chat start page.
rem
rem   claude-sign-in                        the login in ~/.claude
rem   claude-sign-in <n|email>              claude-swap's account n (cswap login n --browser)
rem   claude-sign-in --config-dir <folder>  the login in another Claude config folder
rem
rem claude is the one a shell finds first on PATH (Claude Code is installed through npm here);
rem ~\.local\bin, where uv puts cswap, comes last, for a PATH that lacks it. Every InPrivate window
rem shares one session until the last one closes, so close them between two sign-ins. A
rem CLAUDE_CONFIG_DIR the shell has set is cleared for ~/.claude and cswap, as the check reads them.
rem Delayed expansion is off whatever the caller's shell has, so a ! in a path survives.
setlocal DisableDelayedExpansion
set "USAGE="
set "BROWSER=%~dp0open-inprivate.cmd"
set "PATH=%PATH%;%USERPROFILE%\.local\bin"
if "%~1"=="" (
    set "CLAUDE_CONFIG_DIR="
    call claude auth login
) else if /i "%~1"=="--config-dir" (
    if "%~2"=="" (
        echo usage: claude-sign-in [n ^| email ^| --config-dir folder] 1>&2
        set "USAGE=1"
    ) else (
        set "CLAUDE_CONFIG_DIR=%~2"
        call claude auth login
    )
) else (
    set "CLAUDE_CONFIG_DIR="
    call cswap login %1 --browser
)
if defined USAGE exit /b 2
exit /b %ERRORLEVEL%
