@echo off
rem Starts FM3 and the Godot viewer together, with stage B on (LIVE.md "Stage B", 2026-11-27): the game draws its menus
rem (shown in the Godot window), Godot draws the races. Stage B and the live stream are switched on for this run only
rem (no settings.ini change). Extra arguments go to live.cmd (e.g. --size 2560x1440).
rem Needs the FM3 build beside this folder: ..\..\FM3-ReGPU recomp\build\rel\fm3.exe.
setlocal
set "ROOT=%~dp0"
set "FM3=%ROOT%..\..\FM3-ReGPU recomp"
tasklist /fi "imagename eq fm3.exe" 2>nul | find /i "fm3.exe" >nul
if not errorlevel 1 (
    echo FM3 is already running: close it first.
    pause
    exit /b 1
)
if not exist "%FM3%\play.cmd" (
    echo The FM3 build was not found at "%FM3%".
    pause
    exit /b 1
)
set "FM3_LIVE=1"
set "FM3_STAGE_B=1"
rem (2026-12-05) one window: the game's is hidden, the Godot window takes the keyboard; closing it closes the game
set "FM3_GODOT_WINDOW=1"
rem (2026-12-05) FM3_GODOT_INPROC=1: Godot runs inside the game's process, from Godot built as a library
rem (tools\libhost\build_libgodot.cmd + build.cmd: ..\godot.windows.template_release.x86_64.dll); one program
if "%FM3_GODOT_INPROC%"=="1" (
    if not exist "%ROOT%..\godot.windows.template_release.x86_64.dll" (
        echo The Godot DLL was not found: build it with tools\libhost\build_libgodot.cmd and tools\libhost\build.cmd.
        pause
        exit /b 1
    )
    set "FM3_LIBGODOT=%ROOT%..\godot.windows.template_release.x86_64.dll"
    set "FM3_GODOT_ARGS=--log-file "%ROOT%out\live\viewer.log" --path "%ROOT%godot" -s res://viewer/world_view.gd -- --gltf "%ROOT%out\world\crownjewel.gltf" --out "%ROOT%out\world\live.png" --size 2560x1440 --lit --live 7342 %*"
    call "%FM3%\play.cmd"
    exit /b 0
)
call "%FM3%\play.cmd"
set "FM3_LIVE_DETACH=1"
call "%ROOT%live.cmd" %*
