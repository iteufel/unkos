#!/bin/bash
set -euo pipefail

cd "$SRCROOT"
runtime=.runtime/0.3.0-261202-b033dc7
guest=.runtime/archlinuxarm/archlinuxarm.erofs
if [[ "${UNKOS_USE_PREBUILT_RUNTIME:-0}" != 1 ]]; then
    Scripts/prepare-runtime.sh
    bash Scripts/prepare-swap-kernel.sh "$runtime"
    for guest_input in Guest/arch.lock Guest/ArchBuilder.Dockerfile Guest/arch-image.sh Guest/archive-packages.py Guest/kw-init Guest/input.c Guest/probes/* Guest/desktop/*; do
        if [[ ! -s "$guest" || "$guest_input" -nt "$guest" ]]; then
            Scripts/build-arch-guest.sh
            break
        fi
    done
fi
target="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/LinuxRuntime"
mkdir -p "$target"
rm -f "$target"/{alpine.erofs,sdk.js,vk-sdk.js,platform.js,vk-renderer.js,vk-renderer.html,unkernel-webkit.wasm,webkit-probe.js,webkit-probe.html,webkit-guest.js,Web-Streams-MIT.txt,sway.conf}
cp "$runtime"/{web-sdk.mjs,kwvk-naga.wasm,data.kwsparse,Unkernel-GPL.txt,Unkernel-MIT.txt,Unkernel-Third-Party.md} "$target/"
cp "$runtime/unkernel-swap.wasm" "$target/unkernel.wasm"
cp "$runtime/unkernel-swap64.wasm" "$target/unkernel64.wasm"
cp "$guest" "$target/"
cp Runtime/desktop{.js,-page.js,.html,.css} Runtime/guest-network.mjs Guest/start-desktop.sh Guest/start-steam.sh Guest/labwc*.xml "$target/"
