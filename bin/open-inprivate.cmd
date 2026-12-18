@echo off
rem The browser claude-sign-in.cmd gives Claude Code (BROWSER): it opens the sign-in address, its
rem one argument, in a new Edge InPrivate window. Claude Code passes it quoted, which keeps its &s.
start "" msedge.exe --inprivate %1
