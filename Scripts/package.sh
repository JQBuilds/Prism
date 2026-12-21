#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

if [ "${1:-}" = "--regenerate-icon" ] || [ "${PRISM_REGENERATE_ICON:-0}" = "1" ]; then
    icon_stage=$(mktemp -d "${TMPDIR:-/tmp}/prism-icon.XXXXXX")
    swift Scripts/GenerateAppIcon.swift "$icon_stage/Prism.iconset"
    iconutil -c icns "$icon_stage/Prism.iconset" -o Resources/AppIcon.icns
    rm -rf "$icon_stage"
fi

./Scripts/build.sh release
products=$(swift build -c release --show-bin-path)
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
build_number=$(plutil -extract CFBundleVersion raw Resources/Info.plist)
case "$version" in
    ''|*[!0-9.]*) printf '%s\n' 'Invalid Prism bundle version' >&2; exit 1 ;;
esac
case "$build_number" in
    ''|*[!0-9]*) printf '%s\n' 'Invalid Prism build number' >&2; exit 1 ;;
esac

binary="$products/Prism"
archs=$(lipo -archs "$binary")
case " $archs " in
    *" arm64 "*) ;;
    *) printf 'Expected arm64 binary, got: %s\n' "$archs" >&2; exit 1 ;;
esac

zip_name="Prism-${version}-macOS-arm64.zip"
dmg_name="Prism-${version}-macOS-arm64.dmg"
sign_identity="${PRISM_SIGN_IDENTITY:--}"
mkdir -p dist
stage=$(mktemp -d "$PWD/dist/.prism-package.XXXXXX")
publishing=0
committed=0
lock_acquired=0
cleanup() {
    status=$?
    trap - EXIT
    trap '' HUP INT TERM
    if [ "$publishing" -eq 1 ] && [ "$committed" -eq 0 ]; then
        for name in Prism.app "$zip_name" "$dmg_name" SHA256SUMS.txt; do
            if [ ! -e "$stage/$name" ]; then
                if ! mv "dist/$name" "$stage/$name"; then
                    status=2
                    continue
                fi
            fi
            if [ -e "$stage/previous/$name" ] || [ -L "$stage/previous/$name" ]; then
                mv "$stage/previous/$name" "dist/$name" || status=2
            fi
        done
    fi
    if [ "$status" -eq 2 ] && [ "$publishing" -eq 1 ] && [ "$committed" -eq 0 ]; then
        printf 'Release rollback needs recovery from %s\n' "$stage" >&2
    else
        rm -rf "$stage"
    fi
    if [ "$lock_acquired" -eq 1 ]; then rmdir dist/.prism-package-lock; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

app="$stage/Prism.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources"
install -m 755 "$binary" "$app/Contents/MacOS/Prism"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
install -m 644 Resources/AppIcon.icns "$resources/AppIcon.icns"
printf 'APPL????' > "$app/Contents/PkgInfo"
for bundle in "$products"/Prism_*.bundle; do
    if [ -d "$bundle" ]; then
        ditto "$bundle" "$resources/$(basename "$bundle")"
    fi
done

plutil -lint "$app/Contents/Info.plist"
# Sign nested resource bundles first, then the app itself. `codesign --deep` is
# deprecated and discouraged; explicit bottom-up signing is the supported path.
# When PRISM_SIGN_IDENTITY is unset, falls back to local ad-hoc signing (`-`).
if [ "$sign_identity" = "-" ]; then
    for bundle in "$resources"/*.bundle; do
        if [ -d "$bundle" ]; then
            codesign --force --sign - "$bundle"
        fi
    done
    codesign --force --sign - "$app"
else
    for bundle in "$resources"/*.bundle; do
        if [ -d "$bundle" ]; then
            codesign --force --timestamp --options runtime --sign "$sign_identity" "$bundle"
        fi
    done
    codesign --force --timestamp --options runtime --sign "$sign_identity" "$app"
fi
codesign --verify --strict "$app"
ditto -c -k --keepParent --norsrc "$app" "$stage/$zip_name"

mkdir "$stage/dmg-root"
ditto "$app" "$stage/dmg-root/Prism.app"
ln -s /Applications "$stage/dmg-root/Applications"
hdiutil create -volname "Prism ${version}" -srcfolder "$stage/dmg-root" \
    -ov -format UDZO -imagekey zlib-level=9 "$stage/$dmg_name"
hdiutil verify "$stage/$dmg_name"
(cd "$stage" && shasum -a 256 "$zip_name" "$dmg_name" > SHA256SUMS.txt && shasum -a 256 -c SHA256SUMS.txt)

mkdir "$stage/previous"
mkdir dist/.prism-package-lock
lock_acquired=1
publishing=1
for name in Prism.app "$zip_name" "$dmg_name" SHA256SUMS.txt; do
    if [ -e "dist/$name" ] || [ -L "dist/$name" ]; then
        mv "dist/$name" "$stage/previous/$name"
    fi
    mv "$stage/$name" "dist/$name"
done
committed=1
for old in dist/Prism-macOS.zip dist/Prism-*-macOS-arm64.zip dist/Prism-*-macOS-arm64.dmg; do
    if [ "$old" != "dist/$zip_name" ] && [ "$old" != "dist/$dmg_name" ] && [ -f "$old" ]; then
        rm "$old"
    fi
done

printf 'Version: %s (build %s, %s, sign: %s)\n' "$version" "$build_number" "$archs" "$sign_identity"
printf '%s\n' 'dist/Prism.app' "dist/$zip_name" "dist/$dmg_name" 'dist/SHA256SUMS.txt'
