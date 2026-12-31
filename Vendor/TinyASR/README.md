# TinyASR for macOS

Orathor links the Rust static library through its C API. The app bundles two
uncompressed recognition packs and Silero VAD. Only the selected pack loads
into memory. Normal Xcode builds need neither Rust nor a model download.

The library, header and model files come from
[TinyASR revision c2e03f2](https://github.com/dkaraush/tinyasr/tree/c2e03f26442ab2e4b9e14c3919a85eede2f86d84).
See Orathor/Licenses for the Apache 2.0 license, Silero VAD MIT license and
Rust library notices.

## Rebuild from the Orathor repository root

The checked-in archive used rustc 1.100.0-nightly (8925ea358). Install
the aarch64-apple-darwin and x86_64-apple-darwin targets with rustup.

```bash
set -e
root="$PWD"
work=$(mktemp -d)
git clone --filter=blob:none --no-checkout https://github.com/dkaraush/tinyasr "$work/source"
cd "$work/source"
git checkout c2e03f26442ab2e4b9e14c3919a85eede2f86d84 -- Cargo.toml LICENSE src include \
    models/{en-es-it-pt.tzf,fr-de.tzf,silero_vad.onnx}.gz
export RUSTFLAGS="--remap-path-prefix=$HOME/.rustup=/rustup --remap-path-prefix=$PWD=/tinyasr"
cargo build --release --features c-api --target aarch64-apple-darwin --target x86_64-apple-darwin
for arch in aarch64 x86_64; do
    strip -S -o "$work/$arch.a" "target/$arch-apple-darwin/release/libtinyasr.a"
done
lipo -create "$work/aarch64.a" "$work/x86_64.a" -output "$root/Vendor/TinyASR/libtinyasr.a"
cp include/tinyasr.h "$root/Vendor/TinyASR/"
for file in en-es-it-pt.tzf fr-de.tzf silero_vad.onnx; do
    gzip -dc "models/$file.gz" > "$root/Orathor/TinyASR/$file"
done
cp LICENSE "$root/Orathor/Licenses/TinyASR-LICENSE.txt"
cp "$(rustc --print sysroot)/share/doc/rust/COPYRIGHT-library.html" "$root/Orathor/Licenses/Rust-COPYRIGHT-library.html"
cd "$root"
```
