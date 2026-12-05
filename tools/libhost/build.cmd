@echo off
rem Builds Godot_libhost.exe (libhost.cpp) into the Godot folder, beside the LibGodot DLL it loads. Needs the VS 2022
rem Build Tools. The DLL: ..\godot-4.7.2-src\bin\godot.windows.template_release.x86_64.dll (built with
rem scons platform=windows target=template_release library_type=shared_library accesskit=no d3d12=no), copied beside.
setlocal
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
set "OUT=%~dp0..\..\.."
cd /d "%~dp0"
cl /nologo /O2 /EHsc /std:c++17 libhost.cpp /Fe:"%OUT%\Godot_libhost.exe" /Fo:"%TEMP%\libhost.obj" || exit /b 1
set "DLL=%OUT%\..\godot-4.7.2-src\bin\godot.windows.template_release.x86_64.dll"
if exist "%DLL%" copy /y "%DLL%" "%OUT%\" >nul
echo built %OUT%\Godot_libhost.exe
