#!/bin/sh

desktop=/usr/share/unios/desktop
dbus-update-activation-environment WAYLAND_DISPLAY XDG_RUNTIME_DIR XDG_SESSION_TYPE XDG_CURRENT_DESKTOP GDK_BACKEND GTK_THEME
swaybg -i "$desktop/wallpaper.png" -m fill -c '#050e2a' &
unios-app-menu --desktop-shortcuts &
exec waybar --config "$desktop/waybar.json" --style "$desktop/waybar.css"
