#!/usr/bin/env bash
# Builds coral-hook as fully static Linux binaries (x86_64 and aarch64, musl) for servers Coral links to
# over ssh. Needs the open-source Swift toolchain and its matching Static Linux SDK (Xcode's swift can't
# target Linux). Usage: hook/build-linux.sh [out-dir]   (default: hook/dist)
set -euo pipefail

SWIFT_VERSION=6.3.2
cd "$(dirname "$0")"
OUT="${1:-dist}"
mkdir -p "$OUT"

SWIFTLY=""
if command -v swiftly >/dev/null 2>&1; then
    SWIFTLY="swiftly"
elif [ -x "$HOME/.swiftly/bin/swiftly" ]; then
    SWIFTLY="$HOME/.swiftly/bin/swiftly"
fi

swift_build() {
    if [ -n "$SWIFTLY" ]; then
        "$SWIFTLY" run swift build "+$SWIFT_VERSION" "$@"
    elif ! swift build "$@"; then
        echo "hint: install swiftly, Swift $SWIFT_VERSION and its Static Linux SDK (https://www.swift.org/documentation/articles/static-linux-getting-started.html)" >&2
        return 1
    fi
}

for arch in x86_64 aarch64; do
    swift_build -c release --swift-sdk "$arch-swift-linux-musl" -Xswiftc -Osize -Xlinker -s
    cp ".build/$arch-swift-linux-musl/release/coral-hook" "$OUT/coral-hook-linux-$arch"
    chmod +x "$OUT/coral-hook-linux-$arch"
done

for arch in x86_64 aarch64; do
    file="$OUT/coral-hook-linux-$arch"
    size=$(wc -c <"$file" | tr -d ' ')
    echo "$file  $size bytes  sha256 $(shasum -a 256 "$file" | cut -d' ' -f1)"
done
