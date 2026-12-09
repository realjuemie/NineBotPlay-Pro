#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="${1:-iphoneos}"
case "$sdk" in
  iphoneos) target=aarch64-apple-ios ;;
  iphonesimulator)
    case "$(uname -m)" in
      arm64) target=aarch64-apple-ios-sim ;;
      x86_64) target=x86_64-apple-ios ;;
      *) exit 2 ;;
    esac ;;
  *) echo "Unsupported SDK: $sdk" >&2; exit 2 ;;
esac
export SDKROOT="$(xcrun --sdk "$sdk" --show-sdk-path)"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
rustup target add "$target"
cargo build --manifest-path tools/lyrics-helper-native/Cargo.toml --target "$target" --release --locked
mkdir -p "vendor/lyrics-$sdk/lib"
cp "tools/lyrics-helper-native/target/$target/release/libninebotplay_lyrics_native.a" "vendor/lyrics-$sdk/lib/"
