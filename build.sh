#!/bin/zsh
# Local build only. Do not launch the agent or register a login item.
set -euo pipefail
cd "${0:A:h}"
if [[ "$(uname -sm)" != "Darwin arm64" ]]; then
    echo 'This build targets Apple Silicon. Run in a native macOS terminal.' >&2
    exit 1
fi
mkdir -p build
tmp=$(mktemp -d "$PWD/build/.node75.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
dest="$tmp/Node75 Link.app"
mkdir -p "$dest/Contents/MacOS" "$dest/Contents/Resources" "$tmp/Node75.iconset"
plutil -lint Sources/Info.plist
cp Sources/Info.plist "$dest/Contents/"

# Some CLT installations declare SwiftBridging twice. Hide the older map
# for this build only if the definitions differ only by copyright header.
flags=()
map=/Library/Developer/CommandLineTools/usr/include/swift
if [[ -f $map/module.modulemap && -f $map/bridging.modulemap ]] &&
   cmp -s <(grep -v Copyright "$map/module.modulemap") <(grep -v Copyright "$map/bridging.modulemap"); then
    touch "$tmp/empty.map"
    printf '{"version":0,"roots":[{"type":"file","name":"%s/module.modulemap","external-contents":"%s/empty.map"}]}\n' "$map" "$tmp" > "$tmp/overlay.yaml"
    flags=(-vfsoverlay "$tmp/overlay.yaml")
fi
compile() {
    xcrun swiftc -target arm64-apple-macosx13.0 "${flags[@]}" "$@"
}
compile Tools/Icon.swift -o "$tmp/icon"
"$tmp/icon" "$tmp/Node75.iconset"
iconutil -c icns "$tmp/Node75.iconset" -o "$dest/Contents/Resources/Node75.icns"
compile Sources/Node75.swift -o "$dest/Contents/MacOS/Node75Link"
codesign --force --sign - "$dest"
codesign --verify --strict "$dest"
"$dest/Contents/MacOS/Node75Link" --check
if [[ -e 'build/Node75 Link.app' || -L 'build/Node75 Link.app' ]]; then
    mv 'build/Node75 Link.app' "$tmp/previous.app"
fi
mv "$dest" build/
echo 'Built build/Node75 Link.app'
