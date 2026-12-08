#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

runtime=$1
stock="$runtime/unkernel.wasm"
bundle32="$runtime/unkernel-swap.wasm"
bundle64="$runtime/unkernel-swap64.wasm"
bundle_is_current() {
    local bundle=$1
    [[ -s "$bundle" && "$bundle" -nt "$stock" && "$bundle" -nt Guest/arch.lock &&
       "$bundle" -nt Guest/swap-kernel.sh && "$bundle" -nt Guest/SwapKernelBuilder.Dockerfile &&
       "$bundle" -nt Scripts/prepare-swap-kernel.sh ]]
}
if bundle_is_current "$bundle32" && bundle_is_current "$bundle64"; then
    exit 0
fi

work="${UNKOS_KERNEL_BUILD_DIR:-${UNIOS_KERNEL_BUILD_DIR:-$runtime/kernel-build}}"
mkdir -p "$work"
work="$(cd "$work" && pwd)"
builder=$(docker build --platform linux/arm64 --quiet -f Guest/SwapKernelBuilder.Dockerfile Guest)
docker run --rm --platform linux/arm64 \
    --mount "type=bind,src=$PWD,dst=/project,readonly" \
    --mount "type=bind,src=$work,dst=/work" \
    "$builder" /bin/bash /project/Guest/swap-kernel.sh

bun="$(command -v bun || true)"
if [[ -z "$bun" ]]; then bun="$HOME/.bun/bin/bun"; fi
stage="$(mktemp -d "$runtime/swap-bundle.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
"$bun" -e '
    const [kernel, output] = process.argv.slice(1);
    const wasm = new WebAssembly.Module(await Bun.file(kernel).arrayBuffer());
    for (const section of ["initrd", "cmdline", "datadisk"]) {
        const [bytes] = WebAssembly.Module.customSections(wasm, "unkernel." + section);
        await Bun.write(output + "/" + section, bytes);
    }
' "$stock" "$stage"
bundle_kernel() {
    local kernel=$1 output=$2
    "$bun" "$work/upstream/kernel/tools/bundle.mjs" "$work/upstream/vendor/build/kernel/$kernel" \
        "$stage/initrd" -o "$stage/$output" --cmdline "$(cat "$stage/cmdline")" \
        --datadisk "$stage/datadisk" --no-gzip \
        --smp "$work/upstream/vendor/build/kernel-smp/$kernel"
}
bundle_kernel vmlinux32.wasm unkernel32.wasm
bundle_kernel vmlinux unkernel64.wasm
mv "$stage/unkernel32.wasm" "$bundle32"
mv "$stage/unkernel64.wasm" "$bundle64"
