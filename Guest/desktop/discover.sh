#!/bin/sh
set -eu

if [ ! -f /var/lib/unios/package-keyring-initialized ]; then
    exec foot -T "Preparing Discover" /bin/sh -c '
        echo "Preparing package signing keys. This happens once for this guest."
        if sudo -n /usr/lib/unios/initialize-package-keyring; then
            setsid -f /usr/bin/unios-discover "$@" </dev/null >"$XDG_RUNTIME_DIR/discover.log" 2>&1
        else
            echo "Could not prepare the package signing keys. Press Enter to close."
            read -r answer
        fi
    ' unios "$@"
fi

export QT_QPA_PLATFORM=wayland QT_QUICK_BACKEND=software
exec plasma-discover --backends packagekit-backend "$@"
