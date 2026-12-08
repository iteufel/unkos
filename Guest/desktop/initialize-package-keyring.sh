#!/bin/sh
set -eu

# Bootstrap a signing keyring specific to this guest.
marker=/var/lib/unios/package-keyring-initialized
if [ ! -f "$marker" ]; then
    exec 9>/run/unios-packagekit-keyring.lock
    flock 9
    if [ ! -f "$marker" ]; then
        pacman-key --init
        pacman-key --populate archlinuxarm archlinux
        install -d /var/lib/unios
        touch "$marker"
    fi
    exec 9>&-
fi
