#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
version=0.3.0-261202-b033dc7
output=".runtime/$version"
bun="$(command -v bun || true)"
if [[ -z "$bun" ]]; then bun="$HOME/.bun/bin/bun"; fi
[[ -x "$bun" ]] || { echo "Install Bun to prepare the bundled runtime." >&2; exit 1; }

mkdir -p .runtime
if [[ -s "$output/unkernel.wasm" && -s "$output/data.kwsparse" && -s "$output/web-sdk.mjs" && -f "$output/.ready-v3" ]]; then
    exit 0
fi
stage="$(mktemp -d .runtime/stage.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT

download() {
    curl --fail --silent --show-error --location --retry 2 --connect-timeout 15 --max-time 180 "$1" -o "$2"
}

verify_sha512() {
    local digest
    digest="$(openssl dgst -sha512 -binary "$1" | openssl base64 -A)"
    [[ "$digest" == "$2" ]] || { echo "Checksum mismatch for $1" >&2; exit 1; }
}

download "https://registry.npmjs.org/unkernel/-/unkernel-$version.tgz" "$stage/sdk.tgz"
verify_sha512 "$stage/sdk.tgz" 'j09cYr6iNkv9sNRKbfXKmZx1JFe2E8VY4rOPB8pMw1zOg/vAIl6Mm51CRRfqr+xyhFYkZ8x6CuEvJQmzO9kfaw=='
mkdir "$stage/sdk" "$stage/resources"
tar -xzf "$stage/sdk.tgz" --strip-components=1 -C "$stage/sdk"
cp "$stage/sdk/dist/"{unkernel.wasm,kwvk-naga.wasm} "$stage/resources/"
cp "$stage/sdk/LICENSE" "$stage/resources/Unkernel-GPL.txt"
cp "$stage/sdk/LICENSE-MIT" "$stage/resources/Unkernel-MIT.txt"
cp "$stage/sdk/THIRD-PARTY.md" "$stage/resources/Unkernel-Third-Party.md"
"$bun" build "$stage/sdk/dist/web.mjs" --target=browser --format=esm --outfile="$stage/resources/web-sdk.mjs"
"$bun" -e '
    const [kernel, output] = process.argv.slice(1);
    const module = new WebAssembly.Module(await Bun.file(kernel).arrayBuffer());
    const section = new Uint8Array(WebAssembly.Module.customSections(module, "unkernel.datadisk")[0]);
    await Bun.write(output, section[0] === 31 ? Bun.gunzipSync(section) : section);
' "$stage/resources/unkernel.wasm" "$stage/resources/data.kwsparse"

mkdir -p "$output"
# Keep the swap-kernel cache valid when only the JavaScript bundles changed.
if cmp -s "$stage/resources/unkernel.wasm" "$output/unkernel.wasm"; then
    rm "$stage/resources/unkernel.wasm"
fi
cp -R "$stage/resources/." "$output/"
touch "$output/.ready-v3"
