#!/usr/bin/env bash
# Build the Rust engine and the SwiftUI frontend, then assemble dist/Pastey.app.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHS="${ARCHS:-$(uname -m)}"
export MACOSX_DEPLOYMENT_TARGET=14.0
if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
  mkdir -p .build
  swift_bins=()
  engine_bins=()
  read -r -a build_arches <<< "$ARCHS"
  for arch in "${build_arches[@]}"; do
    case "$arch" in
      arm64) rust_target=aarch64-apple-darwin ;;
      x86_64) rust_target=x86_64-apple-darwin ;;
      *) echo "Unsupported macOS architecture: $arch" >&2; exit 1 ;;
    esac

    echo "==> Building Rust engine ($arch)"
    cargo build --locked --release --target "$rust_target" --manifest-path engine/Cargo.toml
    engine_bins+=("engine/target/$rust_target/release/pastey-engine")

    echo "==> Compiling SwiftUI frontend ($arch)"
    xcrun swiftc -swift-version 5 -O -target "${arch}-apple-macos${MACOSX_DEPLOYMENT_TARGET}" \
      -framework AppKit -framework SwiftUI -framework Carbon \
      -framework ServiceManagement -framework CoreGraphics -framework ApplicationServices \
      -framework CoreImage -framework CoreText -framework ImageIO \
      ui/Sources/PasteyUI/*.swift -o ".build/Pastey-$arch"
    swift_bins+=(".build/Pastey-$arch")
  done

  xcrun lipo -create "${swift_bins[@]}" -output .build/Pastey
  xcrun lipo -create "${engine_bins[@]}" -output .build/pastey-engine
fi

APP="dist/Pastey.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/Pastey "$APP/Contents/MacOS/Pastey"
cp .build/pastey-engine "$APP/Contents/MacOS/pastey-engine"
chmod +x "$APP/Contents/MacOS/Pastey" "$APP/Contents/MacOS/pastey-engine"
cp scripts/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
if [[ ! -f assets/AppIcon.icns ]]; then
  bash scripts/make_icon.sh
fi
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Sign the embedded engine before sealing the outer bundle. With a Developer ID
# identity, the result is ready for submission to the notarization service.
identity="${PASTEY_SIGN_IDENTITY:--}"
sign_command=(codesign --force --sign "$identity")
if [[ "$identity" != "-" ]]; then
  sign_command+=(--options runtime --timestamp)
fi
"${sign_command[@]}" "$APP/Contents/MacOS/pastey-engine"
"${sign_command[@]}" "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP"
