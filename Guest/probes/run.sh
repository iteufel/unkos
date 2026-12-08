#!/bin/sh
set -u
probes=/usr/lib/unios
fex=/opt/unios-fex/usr/bin/FEX
status=0
"$probes/host-probe" || status=1

echo "[runtime] Unprivileged user, mount, IPC and PID namespaces"
if runuser -u user -- unshare --user --map-root-user --mount --ipc --pid --fork /bin/true; then
    echo "PASS unprivileged namespaces"
else
    echo "FAIL unprivileged namespaces"
    status=1
fi

echo "[runtime] Bubblewrap container"
if runuser -u user -- bwrap --unshare-user --unshare-pid --unshare-ipc --die-with-parent \
    --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib --proc /proc --dev /dev \
    /usr/bin/true; then
    echo "PASS bubblewrap container"
else
    echo "FAIL bubblewrap container"
    status=1
fi

echo "[runtime] Static x86-64 under FEX"
if runuser -u user -- env PATH="/opt/unios-fex/usr/bin:$PATH" \
    FEX_ROOTFS=/usr/lib/unios/x86-rootfs "$fex" "$probes/x86-64-probe"; then
    echo "PASS FEX"
else
    code=$?
    echo "FAIL FEX (exit $code)"
    status=1
fi
exit "$status"
