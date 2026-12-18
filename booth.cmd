@echo off
rem The paint and vinyl booth (BOOTH.md): booth.cmd [car], e.g. booth.cmd HON_CRXDelSol_95
setlocal
set CAR=%1
if "%CAR%"=="" set CAR=HON_CRXDelSol_95
cd /d "%~dp0"
"..\Godot_v4.7.2-stable_win64.exe" --path godot -s res://booth/booth_main.gd -- --car %CAR%
