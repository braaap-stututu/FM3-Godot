@echo off
rem Builds Godot 4.7.2 as a library (LibGodot, 2026-12-05) from a clone beside the Godot folder:
rem   git clone --depth 1 --branch 4.7.2-stable https://github.com/godotengine/godot.git "..\godot-4.7.2-src"
rem   py -m pip install --user scons
rem Options: release template as a DLL; no screen reader / D3D12 (they need extra SDKs; the viewer uses Vulkan);
rem --path allowed (release builds refuse it: needed while the viewer runs from the project folder, not a .pck);
rem the GPU block compressor (betsy) included: release builds lack the CPU one, and the viewer compresses every texture
rem it loads (without it 427 "_image_compress_bc_func is null" errors and ~900 MB more video memory).
rem Our engine module (frame-ir engine\modules\fm3live: the viewer's per-frame hot paths in C++) via custom_modules.
rem ~5 minutes on 8 threads. Then tools\libhost\build.cmd (the host, and the DLL copied beside it).
setlocal
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
cd /d "%~dp0..\..\..\..\godot-4.7.2-src" || exit /b 1
py -m SCons platform=windows target=template_release library_type=shared_library accesskit=no d3d12=no disable_path_overrides=no betsy_export_templates=yes "custom_modules=%~dp0..\..\engine\modules" -j8 > build_lib.log 2>&1
echo exit %errorlevel% >> build_lib.log
type build_lib.log | findstr /c:"Time elapsed" /c:"exit "
