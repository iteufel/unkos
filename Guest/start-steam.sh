#!/bin/sh
set -eu

if [ "${XDG_SESSION_TYPE:-}" != wayland ] || [ -z "${WAYLAND_DISPLAY:-}" ]; then
    echo "Start Steam from the Labwc Wayland session." >&2
    exit 1
fi
if ! mountpoint -q /data; then
    echo "Steam needs the persistent guest disk mounted at /data." >&2
    exit 1
fi

export XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
steam="$XDG_DATA_HOME/Steam"
client="$steam/steamrtarm64/steam"
mkdir -p "$steam" "$XDG_CACHE_HOME"
exec 9>"$steam/.unios-bootstrap.lock"
flock 9

download() {
    curl --fail --location --retry 2 --connect-timeout 15 --max-time 1200 "$1" -o "$3"
    echo "$2  $3" | sha256sum -c
}

if [ ! -x "$client" ]; then
    if [ -e "$steam/steamrtarm64" ]; then
        echo "Steam's ARM64 client directory exists but its executable is missing." >&2
        exit 1
    fi
    stage="$(mktemp -d "$steam/.unios-bootstrap.XXXXXXXX")"
    trap 'rm -rf "$stage"' EXIT HUP INT TERM
    url='https://client-update.steamstatic.com/bins_linuxarm64_linuxarm64.zip.5448e08ec5f3a4f30d900208b18598c736b3d730'
    hash='8407347dc4765ecf91922dc1c6121f3356233aedc4461e463e08e9b7ab3fae10'
    echo "Downloading Valve's Linux ARM64 Steam client."
    download "$url" "$hash" "$stage/client.zip"
    bsdtar -xf "$stage/client.zip" -C "$stage" steamrtarm64
    test -f "$stage/steamrtarm64/steam"
    chmod -R go-w "$stage/steamrtarm64"
    chmod 755 "$stage/steamrtarm64/steam"
    mv "$stage/steamrtarm64" "$steam/"
    rm -rf "$stage"
    trap - EXIT HUP INT TERM
fi

# Valve ships these separately. Without them the updater selects its X11 UI.
if [ ! -f "$steam/steamrtarm64/libSDL3.so.0" ] || [ ! -f "$steam/steamrtarm64/libSDL3_ttf.so.0" ] ||
   [ ! -f "$steam/steamrtarm64/libSDL3_image.so.0" ]; then
    stage="$(mktemp -d "$steam/.unios-sdl.XXXXXXXX")"
    trap 'rm -rf "$stage"' EXIT HUP INT TERM
    url='https://client-update.steamstatic.com/sdl3_linuxarm64_linuxarm64.zip.25348ca0f0c65c157a4c0e824544a3eebfaa6b10'
    hash='3acd7f3c33e8edc27dc90b80e9853951305aee3db5db7d211e42831d854a1836'
    echo "Downloading Valve's ARM64 SDL updater libraries."
    download "$url" "$hash" "$stage/sdl.zip"
    bsdtar -xf "$stage/sdl.zip" -C "$stage" steamrtarm64
    for lib in libSDL3.so.0 libSDL3_image.so.0 libSDL3_ttf.so.0; do
        [ -f "$steam/steamrtarm64/$lib" ] || install -m755 "$stage/steamrtarm64/$lib" "$steam/steamrtarm64/$lib"
    done
    rm -rf "$stage"
    trap - EXIT HUP INT TERM
fi

if [ ! -f "$steam/clientui/fonts/GoNotoKurrent-Regular.ttf" ] || [ ! -f "$steam/clientui/fonts/GoNotoKurrent-Bold.ttf" ]; then
    stage="$(mktemp -d "$steam/.unios-fonts.XXXXXXXX")"
    trap 'rm -rf "$stage"' EXIT HUP INT TERM
    url='https://client-update.steamstatic.com/public_all.zip.d42bb278ed29446f3636f529f7f779a9bfa83a97'
    hash='0a2e5641b37e30084a457bd4e0d740f1e6c477ca779190fd6365b8f97041cb00'
    download "$url" "$hash" "$stage/public.zip"
    for font in GoNotoKurrent-Regular.ttf GoNotoKurrent-Bold.ttf; do
        path="clientui/fonts/$font"
        [ -f "$steam/$path" ] && continue
        bsdtar -xf "$stage/public.zip" -C "$stage" "$path"
        install -Dm644 "$stage/$path" "$steam/$path"
    done
    rm -rf "$stage"
    trap - EXIT HUP INT TERM
fi

# The pinned updater resolves SDL from its own directory. Use Arch's
# Wayland-enabled SDL until the first successful Steam installation.
installed=false
for manifest in "$steam"/package/*.installed; do
    if [ -f "$manifest" ]; then installed=true; break; fi
done
if ! "$installed"; then
    stage="$(mktemp -d "$steam/.unios-wayland.XXXXXXXX")"
    trap 'rm -rf "$stage"' EXIT HUP INT TERM
    echo "Starting Steam's first updater with Arch's Wayland SDL3."
    install -m755 /usr/lib/libSDL3.so.0 "$stage/libSDL3.so.0"
    mv -f "$stage/libSDL3.so.0" "$steam/steamrtarm64/libSDL3.so.0"
    rm -rf "$stage"
    trap - EXIT HUP INT TERM
fi

# Leave Valve's update and compatibility-tool selection enabled.
for entry in root steam; do
    mkdir -p "$HOME/.steam"
    [ -e "$HOME/.steam/$entry" ] || [ -L "$HOME/.steam/$entry" ] || ln -s "$steam" "$HOME/.steam/$entry"
done

flock -u 9
exec 9>&-
cd "$steam/steamrtarm64"
export LD_LIBRARY_PATH="$PWD${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export VK_DRIVER_FILES=/usr/share/vulkan/icd.d/unios_kwvk.json
export SDL_VIDEODRIVER=wayland
unset DISPLAY
echo "Launching Valve's ARM64 Steam client in Big Picture on Wayland."
set +e
./steam -deckard -steamos3 -gamepadui "$@"
status=$?
# A successful self-update can request one restart.
if [ "$status" -eq 42 ]; then
    exec ./steam -deckard -steamos3 -gamepadui "$@"
fi
exit "$status"
