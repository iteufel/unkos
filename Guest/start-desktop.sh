#!/bin/sh
set -eu

export XDG_RUNTIME_DIR=/run/unios
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"

if [ -b /dev/wdc ]; then
    if [ ! -r /proc/swaps ]; then
        echo "[disk] 2 GiB swap disk attached. This Unkernel build lacks Linux swap support."
    elif mkswap --label unios-swap /dev/wdc && swapon /dev/wdc; then
        echo "[disk] Guest swap active on /dev/wdc."
    else
        echo "[disk] Could not activate guest swap on /dev/wdc." >&2
    fi
fi

# Give libinput a device classification for Unkernel’s synthetic input.
cat >/etc/udev/rules.d/99-unios-input.rules <<'RULES'
SUBSYSTEM=="input", KERNEL=="event*", ATTRS{name}=="kwinput keyboard", ENV{ID_INPUT}="1", ENV{ID_INPUT_KEYBOARD}="1", TAG+="seat"
SUBSYSTEM=="input", KERNEL=="event*", ATTRS{name}=="kwinput mouse", ENV{ID_INPUT}="1", ENV{ID_INPUT_MOUSE}="1", TAG+="seat"
SUBSYSTEM=="input", KERNEL=="event*", ATTRS{name}=="kwinput tablet", ENV{ID_INPUT}="1", ENV{ID_INPUT_MOUSE}="1", TAG+="seat"
SUBSYSTEM=="input", KERNEL=="event*", ATTRS{name}=="unkos Gamepad", ENV{ID_INPUT}="1", ENV{ID_INPUT_JOYSTICK}="1", GROUP="input", MODE="0660"
RULES
/usr/lib/systemd/systemd-udevd --daemon
udevadm trigger --action=add --subsystem-match=input
udevadm trigger --action=add --subsystem-match=drm
udevadm settle --timeout=8 || true

export SEATD_VTBOUND=0 LIBSEAT_BACKEND=seatd
export WLR_RENDERER=pixman WLR_DRM_NO_ATOMIC=1 WLR_NO_HARDWARE_CURSORS=1
export WLR_DRM_DEVICES=/dev/dri/card0 WLR_BACKENDS=drm,libinput
export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=labwc
export VK_DRIVER_FILES=/usr/share/vulkan/icd.d/unios_kwvk.json
export LABWC_UPDATE_ACTIVATION_ENV=0

if [ ! -S /run/seatd.sock ]; then
    seatd >/tmp/unios-seatd.log 2>&1 &
fi
for i in 1 2 3 4 5; do
    [ -S /run/seatd.sock ] && break
    sleep 1
done

# Keep the writable session configuration out of the persistent home directory.
config="$XDG_RUNTIME_DIR/labwc"
install -d -o user -m 700 "$config"
install -o user -m 600 /etc/unios/labwc.xml "$config/rc.xml"
install -o user -m 600 /etc/unios/labwc-menu.xml "$config/menu.xml"
install -o user -m 600 /usr/share/unios/desktop/themerc-override "$config/themerc-override"
printf 'XKB_DEFAULT_LAYOUT=%s\n' "${UNIOS_KEYBOARD_LAYOUT:-us}" >"$config/environment"
chown user "$config/environment"
chown user "$XDG_RUNTIME_DIR"
chgrp video /run/seatd.sock
chmod 660 /run/seatd.sock

if [ ! -s /etc/machine-id ]; then
    dbus-uuidgen > /etc/machine-id
fi
if [ ! -S /run/dbus/system_bus_socket ]; then
    install -d /run/dbus
    dbus-daemon --system --fork --nopidfile || echo "[packages] System D-Bus is unavailable." >&2
fi
zoneinfo="/usr/share/zoneinfo/${UNIOS_TIME_ZONE:-Etc/UTC}"
if [ -f "$zoneinfo" ]; then
    ln -sfn "$zoneinfo" /etc/localtime
fi

cd /home/user
echo "[desktop] Starting Labwc"
# Keep Labwc's XWayland bridge disabled even if the persistent overlay supplies a binary.
exec runuser -u user -- env HOME=/home/user USER=user LOGNAME=user XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
    LIBSEAT_BACKEND="$LIBSEAT_BACKEND" WLR_RENDERER="$WLR_RENDERER" \
    WLR_DRM_NO_ATOMIC="$WLR_DRM_NO_ATOMIC" WLR_NO_HARDWARE_CURSORS="$WLR_NO_HARDWARE_CURSORS" \
    WLR_DRM_DEVICES="$WLR_DRM_DEVICES" WLR_BACKENDS="$WLR_BACKENDS" \
    XDG_SESSION_TYPE="$XDG_SESSION_TYPE" XDG_CURRENT_DESKTOP="$XDG_CURRENT_DESKTOP" VK_DRIVER_FILES="$VK_DRIVER_FILES" \
    LANG=C.UTF-8 WLR_XWAYLAND=/dev/null/unios-wayland-only GDK_BACKEND=wayland GTK_THEME=Adwaita:dark \
    dbus-run-session -- sh -c '
        printf "%s\n" "$DBUS_SESSION_BUS_ADDRESS" > "$XDG_RUNTIME_DIR/bus-address"
        echo "$$" > "$1/pid"
        exec labwc --config-dir "$1" --startup "/bin/sh /usr/share/unios/desktop/session.sh"
    ' unios "$config"
