@echo off
rem Builds Godot_libhost.exe (libhost.cpp) into the Godot folder, beside the LibGodot DLL it loads. Needs the VS 2022
rem Build Tools. The DLL: ..\godot-4.7.2-src\bin\godot.windows.template_release.x86_64.dll (built with
rem scons platform=windows target=template_release library_type=shared_library accesskit=no d3d12=no), copied beside with "build.cmd dll".
setlocal
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
set "OUT=%~dp0..\..\.."
cd /d "%~dp0"
rem (the stack as Godot's own exe: with the linker's 1 MB Le Mans overflowed it in its first frame, 2026-12-12)
cl /nologo /O2 /EHsc /std:c++17 libhost.cpp /Fe:"%OUT%\Godot_libhost.exe" /Fo:"%TEMP%\libhost.obj" /link /STACK:8388608 || exit /b 1
set "DLL=%OUT%\..\godot-4.7.2-src\bin\godot.windows.template_release.x86_64.dll"
rem (only with the argument dll: the installed one may be a newer or a PGO build)
if "%1"=="dll" if exist "%DLL%" copy /y "%DLL%" "%OUT%\" >nul
echo built %OUT%\Godot_libhost.exe
