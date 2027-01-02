#!/bin/bash
# Builds Vendor/TinyASR.xcframework from Telegram's own source (github.com/dkaraush/tinyasr, Apache-2.0). Needs Rust with
# the aarch64-apple-ios target. Usage: Vendor/build-tinyasr.sh [a clone to use instead of a fresh one]
set -euo pipefail
COMMIT=82df8aaa266baacd80f54f80459028dd24e55b31
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
src="${1:-}"
if [ -z "$src" ]; then
  src="$tmp/src"
  GIT_LFS_SKIP_SMUDGE=1 git clone --filter=blob:none --no-checkout https://github.com/dkaraush/tinyasr "$src"
  git -C "$src" sparse-checkout set --no-cone '/*' '!/models/'
  git -C "$src" checkout "$COMMIT"
fi
[ "$(git -C "$src" rev-parse HEAD)" = "$COMMIT" ] || { echo "not at $COMMIT"; exit 1; }
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$tmp/target}"
(cd "$src" && IPHONEOS_DEPLOYMENT_TARGET=17.0 cargo build --locked --release --features c-api --target aarch64-apple-ios)
mkdir -p "$tmp/headers/TinyASR"
cp "$src/include/tinyasr.h" "$tmp/headers/TinyASR/"
printf 'module TinyASR {\n  header "tinyasr.h"\n  export *\n}\n' > "$tmp/headers/TinyASR/module.modulemap"
cp "$CARGO_TARGET_DIR/aarch64-apple-ios/release/libtinyasr.a" "$tmp/libtinyasr.a"
strip -S -x "$tmp/libtinyasr.a" 2>/dev/null
rm -rf "$here/TinyASR.xcframework"
xcodebuild -create-xcframework -library "$tmp/libtinyasr.a" -headers "$tmp/headers" -output "$here/TinyASR.xcframework"
cp "$src/LICENSE" "$here/TinyASR-LICENSE.txt"
