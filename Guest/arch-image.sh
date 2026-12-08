#!/bin/bash
set -euo pipefail
export LC_ALL=C TZ=UTC
source /project/Guest/arch.lock
export SOURCE_DATE_EPOCH

if [[ $(uname -m) != aarch64 ]]; then
    echo "The image builder requires an aarch64 Linux environment." >&2
    exit 1
fi

exec 9>/state/.arch-build.lock
flock 9
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
root="$work/root"
cache=/state/inputs
mkdir -p "$cache" /state/packages "$root"/{dev,proc,sys,run,var/lib/pacman/sync}
archive="https://pkgmirror.sametimetomorrow.net/aarch64/repos/$ARCH_SNAPSHOT"

retrieve() {
    local url=$1 file=$2 hash=$3
    if [[ ! -f "$file" ]] || ! echo "$hash  $file" | sha256sum --status -c; then
        curl --fail --silent --show-error --location --retry 5 --retry-delay 3 --max-time 180 "$url" -o "$file.part"
        echo "$hash  $file.part" | sha256sum -c
        mv -f "$file.part" "$file"
    fi
}

retrieve "$archive/core/core.db" "$cache/core.db" "$ARCH_CORE_SHA256"
retrieve "$archive/extra/extra.db" "$cache/extra.db" "$ARCH_EXTRA_SHA256"
cp "$cache/"{core,extra}.db "$root/var/lib/pacman/sync/"

# Bootstrap the keyring from packages committed to the locked core database.
for keyring in archlinuxarm-keyring archlinux-keyring; do
    read -r filename hash < <(python3 - "$cache/core.db" "$keyring" <<'PY'
import sys
import tarfile

with tarfile.open(sys.argv[1]) as archive:
    for member in archive:
        if not member.name.startswith(sys.argv[2] + "-") or not member.name.endswith("/desc"):
            continue
        records = archive.extractfile(member).read().decode().strip().split("\n\n")
        item = dict(record.split("\n", 1) for record in records)
        if item["%NAME%"] == sys.argv[2]:
            print(item["%FILENAME%"], item["%SHA256SUM%"])
            break
    else:
        sys.exit("keyring is missing from locked core.db")
PY
    )
    retrieve "$archive/core/$filename" "$cache/$filename" "$hash"
    mkdir -p "$work/keyrings"
    tar -xf "$cache/$filename" -C "$work/keyrings" usr/share/pacman/keyrings
done
mkdir -p /usr/share/keyrings
cp "$work/keyrings/usr/share/pacman/keyrings/"* /usr/share/keyrings/
pacman-key --gpgdir "$work/gnupg" --init
pacman-key --gpgdir "$work/gnupg" --populate archlinuxarm archlinux

cat > "$work/pacman.conf" <<CONF
[options]
Architecture = aarch64
RootDir = $root
DBPath = $root/var/lib/pacman/
CacheDir = /state/packages
GPGDir = $work/gnupg
LogFile = /dev/null
SigLevel = Required DatabaseOptional
CheckSpace
[core]
Server = $archive/core
[extra]
Server = $archive/extra
CONF

pacman=(pacman --config "$work/pacman.conf" --noconfirm)
packages=(base archlinuxarm-keyring sudo iproute2 labwc wlr-randr waybar swaybg thunar adwaita-icon-theme
    foot discover packagekit-qt6 qt6-wayland qqc2-desktop-style seatd ttf-dejavu
    xkeyboard-config vulkan-icd-loader vulkan-tools alsa-utils bubblewrap sdl3 libdecor gcc binutils pkgconf)
"${pacman[@]}" -Sp --print-format '%r %f' "${packages[@]}" > "$work/package-selection"
python3 /project/Guest/archive-packages.py "$cache" "$work/package-selection" /state/packages > "$work/downloads"
while read -r repo filename hash; do
    retrieve "$archive/$repo/$filename" "/state/packages/$filename" "$hash"
done < "$work/downloads"
"${pacman[@]}" -S --needed "${packages[@]}"

retrieve "https://codeload.github.com/KhronosGroup/Vulkan-Headers/tar.gz/refs/tags/v$VULKAN_HEADERS" \
    "$cache/vulkan-headers.tar.gz" "$VULKAN_HEADERS_SHA256"
retrieve "https://ppa.launchpadcontent.net/fex-emu/fex/ubuntu/pool/main/f/fex-emu-armv8.0/$FEX_PACKAGE" \
    "$cache/fex.deb" "$FEX_SHA256"

mkdir -p "$root/build/"{src,headers} "$root/usr/lib/"{kw,unios/x86-rootfs} \
    "$root/usr/share/vulkan/icd.d" "$root/opt/unios-fex"
retrieve "https://codeload.github.com/pithings/unkernel/tar.gz/$UNKERNEL_COMMIT" \
    "$cache/unkernel-$UNKERNEL_COMMIT.tar.gz" "$UNKERNEL_SOURCE_SHA256"
tar -xzf "$cache/unkernel-$UNKERNEL_COMMIT.tar.gz" --strip-components=1 -C "$root/build/src" \
    "unkernel-$UNKERNEL_COMMIT/vk/icd" "unkernel-$UNKERNEL_COMMIT/LICENSE"
tar -xzf "$cache/vulkan-headers.tar.gz" --strip-components=1 -C "$root/build/headers"
cp /project/Guest/probes/host.c "$root/build/host.c"
chroot "$root" /usr/bin/gcc -O2 -Wall -Wextra -Wno-unused-parameter -D_GNU_SOURCE -fPIC \
    -fvisibility=hidden -I/build/headers/include -shared -Wl,-soname,libvulkan_kw.so -s \
    -o /usr/lib/unios/libvulkan_kw.so \
    /build/src/vk/icd/{icd,link,spirv,wsi}.c -lpthread -ldl -lm
chroot "$root" /usr/bin/gcc -O2 -Wall -Wextra -s -o /usr/lib/unios/host-probe /build/host.c
cp /project/Guest/input.c "$root/build/input.c"
chroot "$root" /usr/bin/gcc -O2 -Wall -Wextra -Werror -s -o /usr/lib/unios/input /build/input.c
cp /project/Guest/desktop/app-menu.c "$root/build/app-menu.c"
chroot "$root" /bin/sh -eu -c '
    flags=$(pkg-config --cflags --libs gtk+-3.0 gtk-layer-shell-0 gio-unix-2.0)
    gcc -O2 -Wall -Wextra -Werror -s /build/app-menu.c -o /usr/bin/unios-app-menu $flags
'
install -Dm644 "$root/build/src/LICENSE" "$root/usr/share/licenses/unios-kwvk/LICENSE"
cat > "$root/usr/share/vulkan/icd.d/unios_kwvk.json" <<'JSON'
{
    "file_format_version": "1.0.0",
    "ICD": {
        "library_path": "/usr/lib/unios/libvulkan_kw.so",
        "api_version": "1.0.314"
    }
}
JSON
x86_64-linux-gnu-as -o "$work/x86-64.o" /project/Guest/probes/x86-64.S
x86_64-linux-gnu-ld -static -o "$root/usr/lib/unios/x86-64-probe" "$work/x86-64.o"
install -m755 /project/Guest/probes/run.sh "$root/usr/lib/unios/runtime-probe"
dpkg-deb -x "$cache/fex.deb" "$work/fex"
install -Dm755 "$work/fex/usr/bin/FEX" "$root/opt/unios-fex/usr/bin/FEX"
install -Dm755 "$work/fex/usr/bin/FEXServer" "$root/opt/unios-fex/usr/bin/FEXServer"
install -Dm755 "$work/fex/usr/lib/aarch64-linux-gnu/fex-emu/HostThunks/libvulkan-host.so" \
    "$root/opt/unios-fex/HostThunks/libvulkan-host.so"
install -Dm755 "$work/fex/usr/share/fex-emu/GuestThunks/libvulkan-guest.so" \
    "$root/opt/unios-fex/GuestThunks/libvulkan-guest.so"
cp -R "$work/fex/usr/share/doc/fex-emu-armv8.0" "$root/usr/share/doc/unios-fex"

# Keep the boot image free of the compiler used to link its ICD.
"${pacman[@]}" -Rns gcc pkgconf
rm -rf "$root/build" "$root/var/cache/pacman/pkg" "$root/etc/pacman.d/gnupg"
install -Dm755 /project/Guest/kw-init "$root/usr/local/sbin/kw-init"
install -d "$root/usr/share/unios/desktop"
install -m644 /project/Guest/desktop/{wallpaper.png,waybar.json,waybar.css,app-menu.css,themerc-override,session.sh} \
    "$root/usr/share/unios/desktop/"
install -Dm644 /project/Guest/desktop/unios-steam.desktop "$root/usr/share/applications/unios-steam.desktop"
install -Dm755 /project/Guest/desktop/discover.sh "$root/usr/bin/unios-discover"
install -Dm755 /project/Guest/desktop/initialize-package-keyring.sh "$root/usr/lib/unios/initialize-package-keyring"
install -Dm644 /project/Guest/desktop/50-unios-packagekit.rules "$root/etc/polkit-1/rules.d/50-unios-packagekit.rules"
sed -i 's/^#DefaultBackend=auto$/DefaultBackend=alpm/' "$root/etc/PackageKit/PackageKit.conf"
sed -i -e 's/^Exec=plasma-discover %F$/Exec=unios-discover %U/' \
    -e 's/^Exec=plasma-discover /Exec=unios-discover /' \
    -e 's|^MimeType=.*|MimeType=x-scheme-handler/appstream;|' \
    "$root/usr/share/applications/org.kde.discover.desktop"
printf '[Default Applications]\nx-scheme-handler/appstream=org.kde.discover.desktop;\n' \
    > "$root/etc/xdg/labwc-mimeapps.list"
chroot "$root" update-desktop-database -q /usr/share/applications
cat > "$root/usr/local/sbin/unios-poweroff" <<'SH'
#!/bin/sh
kill -USR1 1
SH
chmod 755 "$root/usr/local/sbin/unios-poweroff"
printf '%s\n' archlinuxarm > "$root/usr/lib/kw-distro"
printf 'archlinuxarm-%s-%s\n' "${ARCH_SNAPSHOT//\//}" "${UNKERNEL_COMMIT:0:12}" > "$root/usr/lib/kw-image"
chroot "$root" /usr/bin/useradd --create-home --uid 1000 --groups video,input,audio --shell /bin/bash user
chroot "$root" /usr/bin/chage -d "$((SOURCE_DATE_EPOCH / 86400))" user
install -d -m750 "$root/etc/sudoers.d"
printf '%s\n' 'user ALL=(ALL) NOPASSWD: ALL' > "$root/etc/sudoers.d/unkernel"
chmod 440 "$root/etc/sudoers.d/unkernel"
printf '%s\n' unkernel > "$root/etc/hostname"
rm -f "$root/etc/resolv.conf" "$root/var/lib/dbus/machine-id"
touch "$root/etc/resolv.conf"
: > "$root/etc/machine-id"
printf 'Server = %s/$repo\n' "$archive" > "$root/etc/pacman.d/mirrorlist"
cat > "$root/etc/pacman.conf" <<'CONF'
[options]
Architecture = aarch64
HoldPkg = pacman glibc
SigLevel = Required DatabaseOptional
LocalFileSigLevel = Optional
CheckSpace

[core]
Include = /etc/pacman.d/mirrorlist

[extra]
Include = /etc/pacman.d/mirrorlist
CONF
"${pacman[@]}" -Q > /state/archlinuxarm.packages

# libalpm records the wall clock in each package's local database entry.
find "$root/var/lib/pacman/local" -name desc -exec \
    sed -i '/^%INSTALLDATE%$/{n;s/.*/'"$SOURCE_DATE_EPOCH"'/;}' {} +
# The optional glibc cache records inode numbers from the build filesystem.
rm -f "$root/var/cache/ldconfig/aux-cache"
rm -f /state/archlinuxarm.erofs.new
# The pinned Wasm kernel rejects some noncontiguous LZ4 decompression
# buffers. Match Unkernel's released distro images and use Zstandard.
mkfs.erofs --quiet -b4096 -z zstd,level=15 -C131072 -L kwroot \
    -U e8a5b422-e590-4d3d-91d2-51afdec0c4c0 -T "$SOURCE_DATE_EPOCH" \
    /state/archlinuxarm.erofs.new "$root"
fsck.erofs /state/archlinuxarm.erofs.new
mv /state/archlinuxarm.erofs.new /state/archlinuxarm.erofs
sha256sum /state/archlinuxarm.erofs
