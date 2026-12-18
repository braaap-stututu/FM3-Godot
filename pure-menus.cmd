@echo off
rem The pure-Godot environment select (MENUS.md): Godot's own UI from the game's data. Left / Right browse, Enter picks, Esc quits.
rem Needs once: python tools\fm3_frontend_data.py <FM3 Media> out\menus  (the game's own menus: menus.cmd)
cd /d "%~dp0"
"..\Godot_v4.7.2-stable_win64.exe" --path godot -s res://menus/pure_frontend_main.gd
