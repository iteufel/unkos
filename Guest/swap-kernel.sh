#!/bin/bash
set -euo pipefail
export LC_ALL=C TZ=UTC
source /project/Guest/arch.lock
cd /work
exec 9>.swap-kernel-lock
flock 9
jobs=$(nproc)
stage=$(mktemp -d "$PWD/.kernel-build.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT

if [[ ! -d upstream ]]; then
    archive="unkernel-$UNKERNEL_COMMIT.tar.gz"
    curl --fail --location --retry 3 "https://codeload.github.com/pithings/unkernel/tar.gz/$UNKERNEL_COMMIT" -o "$stage/$archive"
    echo "$UNKERNEL_SOURCE_SHA256  $stage/$archive" | sha256sum -c
    mkdir "$stage/upstream"
    tar -xzf "$stage/$archive" --strip-components=1 -C "$stage/upstream"
    mv "$stage/upstream" upstream
fi

if [[ ! -x zig/zig ]]; then
    curl --fail --location --retry 3 https://ziglang.org/download/0.16.0/zig-aarch64-linux-0.16.0.tar.xz -o "$stage/zig.tar.xz"
    echo "ea4b09bfb22ec6f6c6ceac57ab63efb6b46e17ab08d21f69f3a48b38e1534f17  $stage/zig.tar.xz" | sha256sum -c
    mkdir "$stage/zig"
    tar -xJf "$stage/zig.tar.xz" --strip-components=1 -C "$stage/zig"
    mv "$stage/zig" zig
fi

if [[ ! -x lld/bin/lld ]]; then
    if [[ ! -d llvm ]]; then
        git -c advice.detachedHead=false clone --depth 1 --branch llvmorg-22.1.8 --filter=blob:none --sparse \
            https://github.com/llvm/llvm-project.git "$stage/llvm"
        test "$(git -C "$stage/llvm" rev-parse HEAD)" = ca7933e47d3a3451d81e72ac174dcb5aa28b59d1
        git -C "$stage/llvm" sparse-checkout set lld cmake third-party libunwind/include llvm/cmake
        git -C "$stage/llvm" -c user.name=unkos -c user.email=build@localhost am "$PWD"/upstream/kernel/patches/llvm/*.patch
        # Standalone LLD uses Debian's compiled LLVM and its imported library targets.
        sed -i '/^add_subdirectory(Common)/i find_package(ZLIB REQUIRED)\nfind_package(zstd REQUIRED)' "$stage/llvm/lld/CMakeLists.txt"
        mv "$stage/llvm" llvm
    fi
    cmake -G Ninja -S llvm/lld -B lld -DCMAKE_BUILD_TYPE=Release \
        -DLLVM_DIR=/usr/lib/llvm-22/lib/cmake/llvm -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
        -DLLVM_INCLUDE_TESTS=OFF
    ninja -C lld -j "$jobs" lld
fi

cd upstream
defconfig=kernel/patches/linux/wasm-add-kw_defconfig.patch
sed -i 's/^+# CONFIG_SWAP is not set$/+CONFIG_SWAP=y/' "$defconfig"
grep -q '^+CONFIG_SWAP=y$' "$defconfig"
# Enable the guest uinput bridge on both a fresh kernel tree and the cached tree.
if ! grep -Fxq '+CONFIG_INPUT_UINPUT=y' "$defconfig"; then
    sed -i 's/^+CONFIG_INPUT_EVDEV=y$/&\n+CONFIG_INPUT_MISC=y\n+CONFIG_INPUT_UINPUT=y/;
        s/^@@ -0,0 +1,270 @@$/@@ -0,0 +1,272 @@/' "$defconfig"
fi
cached_config=vendor/src/linux-wasm-kernel/arch/wasm/configs/kw_defconfig
if [[ -f "$cached_config" ]] && ! grep -Fxq CONFIG_INPUT_UINPUT=y "$cached_config"; then
    printf '\nCONFIG_INPUT_MISC=y\nCONFIG_INPUT_UINPUT=y\n' >> "$cached_config"
fi
mkdir -p vendor/toolchain/bin
for tool in clang llvm-ar llvm-nm llvm-objcopy llvm-objdump llvm-ranlib llvm-readelf llvm-strip; do
    ln -sfn "$(command -v "$tool")" "vendor/toolchain/bin/$tool"
done
ln -sfn /work/lld/bin/lld vendor/toolchain/bin/wasm-ld
export ZIG=/work/zig/zig ZIG_GLOBAL_CACHE_DIR=/work/zig-global
LINUX_REPO=https://github.com/gregkh/linux.git KW_SMP=0 JOBS="$jobs" kernel/build.sh kernel
grep -Fx CONFIG_SWAP=y vendor/build/kernel/.config
grep -Fx CONFIG_INPUT_UINPUT=y vendor/build/kernel/.config
LINUX_REPO=https://github.com/gregkh/linux.git KW_SMP=0 JOBS="$jobs" kernel/build.sh smp
grep -Fx CONFIG_SWAP=y vendor/build/kernel-smp/.config
grep -Fx CONFIG_INPUT_UINPUT=y vendor/build/kernel-smp/.config
