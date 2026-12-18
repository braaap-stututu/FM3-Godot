@echo off
rem The Godot front end (MENUS.md): FM3's own environment select, run by Godot. Left / Right browse, Esc quits.
rem Needs once: python tools\fm3_anark.py --export <FM3 Media> out\menus  and  python tools\fm3_frontend_data.py <FM3 Media> out\menus
cd /d "%~dp0"
"..\Godot_v4.7.2-stable_win64.exe" --path godot -s res://menus/frontend_main.gd
